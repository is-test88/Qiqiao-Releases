import AppKit
import Carbon
@preconcurrency import ScreenCaptureKit

// AppKit defers Carbon hot keys until its menu tracking loop returns.
// Read only our registered area command, never raw keyboard events.
@MainActor final class MenuShot: NSObject {
  private weak var menu: NSMenu?
  private var timer: Timer?
  private var request: Task<Void, Never>?
  private var deliver: ((MenuStill?) -> Void)?
  private var ready: ((Bool) -> Bool)?
  private weak var statusMenu: NSMenu?

  // A status item tracks its popup even when another app owns the key window.
  func trackStatusMenu(_ root: NSMenu, present: () -> Void) {
    statusMenu = root
    defer { statusMenu = nil }
    present()
  }

  func start(ready: @escaping (Bool) -> Bool, deliver: @escaping (MenuStill?) -> Void) {
    self.ready = ready
    self.deliver = deliver
    NotificationCenter.default.addObserver(self, selector: #selector(begin),
      name: NSMenu.didBeginTrackingNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(end),
      name: NSMenu.didEndTrackingNotification, object: nil)
  }

  @objc private func begin(_ note: Notification) {
    guard menu == nil, let root = note.object as? NSMenu, ready?(root === statusMenu) == true else { return }
    menu = root
    let poll = Timer(timeInterval: 1.0 / 30, target: self, selector: #selector(checkQueue),
                     userInfo: nil, repeats: true)
    timer = poll
    RunLoop.main.add(poll, forMode: .eventTracking)
  }

  @objc private func end(_ note: Notification) {
    guard note.object as? NSMenu === menu else { return }
    timer?.invalidate()
    timer = nil
    request?.cancel()
    request = nil
    menu = nil
  }

  @objc private func checkQueue() {
    guard let menu, ready?(menu === statusMenu) == true else { return }
    let queue = GetMainEventQueue()
    guard let event = FindSpecificEventInQueue(queue, { event, _ in
      guard let event, GetEventClass(event) == OSType(kEventClassKeyboard),
            GetEventKind(event) == UInt32(kEventHotKeyPressed) else { return false }
      var key = EventHotKeyID()
      guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
        nil, &key) == noErr else { return false }
      return DarwinBoolean(key.signature == 0x5149_514F && key.id == UInt32(QuickAction.area.rawValue))
    }, nil), RemoveEventFromQueue(queue, event) == noErr else { return }
    timer?.invalidate()
    timer = nil
    request = Task { [weak self, weak menu] in
      let still = CGPreflightScreenCaptureAccess() ? try? await MenuStill.read() : nil
      guard !Task.isCancelled, let self, let menu, self.menu === menu else { return }
      let fromStatus = menu === self.statusMenu
      menu.cancelTracking()
      // Wait for the actual tracking loop to unwind before presenting a panel.
      RunLoop.main.perform(inModes: [.default]) { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.ready?(fromStatus) == true else { return }
          self.deliver?(still)
        }
      }
    }
  }
}

struct MenuStill {
  let display: ShotDisplay
  let frame: CGRect
  let image: CGImage

  @MainActor static func read() async throws -> Self? {
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
          let display = ShotDisplay.read(screen) else { return nil }
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let menus = content.windows.filter {
      $0.owningApplication?.processID == getpid() && $0.windowLayer == NSWindow.Level.popUpMenu.rawValue
        && $0.frame.intersects(display.quartz)
    }
    guard !menus.isEmpty, let monitor = content.displays.first(where: { $0.displayID == display.id })
    else { return nil }
    let box = menus.reduce(CGRect.null) { $0.union($1.frame) }.insetBy(dx: -24, dy: -24).integral.intersection(display.quartz)
    let frame = CGRect(x: box.minX - display.quartz.minX, y: display.quartz.maxY - box.maxY,
                       width: box.width, height: box.height)
    let geometry = try ShotArea(frame, on: display).geometry
    let config = SCStreamConfiguration()
    config.sourceRect = geometry.source
    config.width = geometry.width
    config.height = geometry.height
    config.showsCursor = false
    // A translucent menu needs its real backdrop, including areas beyond
    // the parent window. Capture just this crop before ending menu tracking.
    let overlays = ShotBatchWindows.overlayIDs
    let filter = SCContentFilter(display: monitor, excludingWindows: content.windows.filter {
      $0.owningApplication?.processID == getpid() && overlays.contains($0.windowID)
    })
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    return Self(display: display, frame: frame.offsetBy(dx: display.frame.minX, dy: display.frame.minY),
                image: image)
  }

  @MainActor func show() -> NSPanel? {
    guard display.current else { return nil }
    let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.ignoresMouseEvents = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .popUpMenu
    panel.hidesOnDeactivate = false
    let view = NSImageView(frame: CGRect(origin: .zero, size: frame.size))
    view.image = NSImage(cgImage: image, size: frame.size)
    panel.contentView = view
    panel.orderFrontRegardless()
    return panel
  }
}
