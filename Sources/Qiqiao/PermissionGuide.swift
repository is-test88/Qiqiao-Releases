import SwiftUI

enum PermissionPane: String {
  case accessibility = "Accessibility"
  case screen = "ScreenCapture"

  var title: String { self == .screen ? "屏幕录制" : "辅助功能" }

  @MainActor func open() {
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + rawValue),
      NSWorkspace.shared.open(url)
    else {
      let alert = NSAlert()
      alert.messageText = "请在系统设置中打开「隐私与安全性」"
      alert.informativeText = "选择「\(title)」，点「＋」添加七巧。"
      alert.runModal()
      return
    }
    PermissionGuide.shared.show(self)
  }
}

@MainActor private final class PermissionGuide {
  static let shared = PermissionGuide()
  private var tracking: Task<Void, Never>?
  private var panel: NSPanel?

  private func dismiss() {
    tracking?.cancel()
    tracking = nil
    panel?.orderOut(nil)
    panel = nil
  }

  func show(_ pane: PermissionPane) {
    dismiss()
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    // Only follow the frontmost Settings window. Never activate Qiqiao over the drop target.
    tracking = Task { [self] in
      defer { if !Task.isCancelled { dismiss() } }
      for _ in 0..<40 {
        if Task.isCancelled { return }
        if let settings = NSWorkspace.shared.frontmostApplication,
          settings.bundleIdentifier == "com.apple.systempreferences",
          let frame = Self.settingsFrame(settings.processIdentifier)
        {
          if panel == nil {
            let p = NSPanel(contentRect: .init(x: 0, y: 0, width: 380, height: 116),
              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
            p.contentView = NSHostingView(rootView: PermissionCard(pane: pane) { [weak self] in
              self?.dismiss()
            })
            panel = p
          }
          guard let panel else { return }
          Self.position(panel, near: frame)
          if !panel.isVisible { panel.orderFrontRegardless() }
          while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard settings.isActive, let rect = Self.settingsFrame(settings.processIdentifier) else { return }
            Self.position(panel, near: rect)
          }
          return
        }
        try? await Task.sleep(for: .milliseconds(150))
      }
    }
  }

  private static func settingsFrame(_ pid: pid_t) -> CGRect? {
    guard let top = NSScreen.screens.first?.frame.maxY,
      let rect = WindowSurface.visible(owners: [pid]).first(where: {
        $0.bounds.width >= 440 && $0.bounds.height >= 320
      })?.bounds else { return nil }
    return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
  }

  private static func position(_ panel: NSPanel, near rect: CGRect) {
    guard let visible = NSScreen.screens.max(by: {
      $0.frame.intersection(rect).width * $0.frame.intersection(rect).height <
        $1.frame.intersection(rect).width * $1.frame.intersection(rect).height
    })?.visibleFrame else { return }
    let size = panel.frame.size
    let origin = CGPoint(
      x: max(visible.minX, min(rect.maxX - size.width - 18, visible.maxX - size.width)),
      y: max(visible.minY + 6, min(rect.minY - size.height - 6, visible.maxY - size.height)))
    if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
  }
}

@MainActor private enum PermissionArtwork {
  static func icon() -> NSImage {
    let app = Bundle.main
    if let name = app.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
      let url = app.url(forResource: name, withExtension: nil),
      let image = NSImage(contentsOf: url), image.isValid {
      return image
    }
    return NSWorkspace.shared.icon(forFile: app.bundlePath)
  }
}

private struct PermissionCard: View {
  private let icon = PermissionArtwork.icon()
  let pane: PermissionPane
  let close: () -> Void
  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    VStack(spacing: 8) {
      HStack {
        Image(systemName: "arrow.up").font(.title2.bold()).foregroundStyle(Color.studioAccent)
        Text("拖入上方「\(pane.title)」列表").font(.headline)
        Spacer()
        Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3) }
          .buttonStyle(.plain).accessibilityLabel("关闭授权提示").panelHint("关闭授权提示")
      }
      HStack {
        Image(nsImage: icon).resizable().frame(width: 34, height: 34)
        Text("七巧.app").font(.body.weight(.medium))
        Spacer()
        Image(systemName: "hand.draw").foregroundStyle(.secondary)
      }.padding(.horizontal, 10).frame(height: 44)
        .background(.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 9))
        .overlay(PermissionDrag(icon: icon))
        .panelHint("拖动七巧到系统设置，或点列表下的「＋」添加")
      Text("已有七巧？直接打开开关。也可点「＋」添加。").font(.caption).foregroundStyle(.secondary)
    }.padding(.horizontal, 16).frame(width: 380, height: 116)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17))
  }
}

private struct PermissionDrag: NSViewRepresentable {
  let icon: NSImage
  func makeNSView(context: Context) -> Handle {
    let handle = Handle()
    handle.icon = icon
    return handle
  }
  func updateNSView(_ view: Handle, context: Context) {}

  final class Handle: NSView, NSDraggingSource {
    var icon: NSImage?
    private var start: CGPoint?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { start = nil }
    override func mouseDragged(with event: NSEvent) {
      let point = event.locationInWindow
      guard let start, hypot(start.x - point.x, start.y - point.y) >= 3 else { return }
      self.start = nil
      let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
      let center = convert(point, from: nil)
      item.setDraggingFrame(CGRect(x: center.x - 20, y: center.y - 20, width: 40, height: 40),
        contents: icon)
      beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession,
      sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
      context == .outsideApplication ? .copy : []
    }
  }
}
