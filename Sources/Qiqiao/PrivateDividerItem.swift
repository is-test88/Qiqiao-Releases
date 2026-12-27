import AppKit

@MainActor final class PrivateDividerItem: NSObject {
  private(set) var item: NSStatusItem?
  var changed: (() -> Void)?
  var reveal: (() -> Void)?

  private weak var originalButton: NSStatusBarButton?
  private weak var originalWindow: NSWindow?
  private var attachment: DividerAttachment?
  private var observations: [NSKeyValueObservation] = []
  private var pending: Task<Void, Never>?
  private var changing = false
  private var revealing = false
  private var concealed = false
  private var oldFrameNotifications = false
  private var oldBoundsNotifications = false

  var connected: Bool {
    guard let item, item.isVisible, item.menu == nil,
      let button = originalButton, item.button === button,
      let window = originalWindow, button.window === window,
      attachment?.superview === button, button.isEnabled, !button.isHidden
    else { return false }
    return button.target === self && button.action == #selector(pressed(_:))
  }

  func install() {
    guard item == nil, !changing else { return }
    changing = true
    defer { changing = false }
    let divider = NSStatusBar.system.statusItem(withLength: 24)
    item = divider
    divider.autosaveName = "Qiqiao.PrivateDivider.v1"
    if !divider.isVisible { divider.isVisible = true }
    guard let button = divider.button else { scheduleChange(); return }
    originalButton = button
    originalWindow = button.window
    button.target = self
    button.action = #selector(pressed(_:))
    button.isEnabled = true
    button.sendAction(on: [.leftMouseUp])
    configure(button, hidden: false)

    let view = DividerAttachment(frame: .zero)
    view.setAccessibilityElement(false)
    button.addSubview(view)
    attachment = view
    view.changed = { [weak self] in self?.scheduleChange() }

    let center = NotificationCenter.default
    if let window = originalWindow {
      for name in [
        NSWindow.didMoveNotification, NSWindow.didResizeNotification,
        NSWindow.didChangeScreenNotification, NSWindow.willCloseNotification,
        NSWindow.didChangeOcclusionStateNotification,
      ] {
        center.addObserver(self, selector: #selector(moved(_:)), name: name, object: window)
      }
    } else {
      scheduleChange()
    }
    oldFrameNotifications = button.postsFrameChangedNotifications
    oldBoundsNotifications = button.postsBoundsChangedNotifications
    button.postsFrameChangedNotifications = true
    button.postsBoundsChangedNotifications = true
    for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
      center.addObserver(self, selector: #selector(moved(_:)), name: name, object: button)
    }
    observations = [
      divider.observe(\.isVisible) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.scheduleChange() }
      },
      button.observe(\.isEnabled) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.scheduleChange() }
      },
      button.observe(\.isHidden) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.scheduleChange() }
      },
    ]
  }

  func setHidden(_ hidden: Bool, screenWidth: CGFloat) {
    guard let item, !changing else { return }
    let hide = hidden && connected && screenWidth.isFinite && screenWidth > 0
      && screenWidth < CGFloat(Int32.max) - 128
    let length: CGFloat = hide ? screenWidth + 128 : 24
    guard concealed != hide || item.length != length else { return }
    changing = true
    defer { changing = false }
    concealed = hide
    item.length = length
    if let button = item.button { configure(button, hidden: hide) }
  }

  private func configure(_ button: NSStatusBarButton, hidden: Bool) {
    let label = "显示始终隐藏区并保持展开"
    button.image = NSImage(systemSymbolName: hidden ? "lock.fill" : "lock.open", accessibilityDescription: label)
    button.imagePosition = hidden ? .imageTrailing : .imageOnly
    button.alignment = hidden ? .right : .center
    button.toolTip = label + "，按住 ⌘ 拖动可调整位置"
    button.setAccessibilityLabel(label)
    button.setAccessibilityHelp(button.toolTip)
  }

  @objc private func pressed(_ sender: NSStatusBarButton) {
    guard !changing, !revealing, sender === item?.button else { return }
    if let event = NSApp.currentEvent, event.type == .leftMouseUp {
      let point = sender.convert(event.locationInWindow, from: nil)
      guard !event.modifierFlags.contains(.command), event.window === sender.window,
        sender.bounds.contains(point), point.x >= sender.bounds.maxX - 24 else { return }
    }
    revealing = true
    defer { revealing = false }
    reveal?()
  }

  @objc private func moved(_ notification: Notification) { scheduleChange() }

  private func scheduleChange() {
    guard item != nil, pending == nil else { return }
    pending = Task { @MainActor [weak self] in
      guard let self, !Task.isCancelled, item != nil else { return }
      pending = nil
      changed?()
    }
  }

  func remove() {
    guard let divider = item, !changing else { return }
    changing = true
    defer { changing = false }
    item = nil
    pending?.cancel()
    pending = nil
    NotificationCenter.default.removeObserver(self)
    for observation in observations { observation.invalidate() }
    observations.removeAll()
    attachment?.changed = nil
    attachment?.removeFromSuperview()
    attachment = nil
    if let button = originalButton {
      button.postsFrameChangedNotifications = oldFrameNotifications
      button.postsBoundsChangedNotifications = oldBoundsNotifications
      if button.target === self {
        button.action = nil
        button.target = nil
      }
    }
    originalButton = nil
    originalWindow = nil
    concealed = false
    divider.length = 24
    NSStatusBar.system.removeStatusItem(divider)
  }

  isolated deinit { remove() }
}
