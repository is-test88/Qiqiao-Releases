import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct PinImage: Sendable {
  let png: Data
  let preview: CGImage
  var cost: Int { png.count + preview.bytesPerRow * preview.height }
  @concurrent static func make(_ png: Data) async throws -> Self {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2048,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let src = CGImageSourceCreateWithData(png as CFData, nil),
      let small = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    return Self(png: png, preview: small)
  }
  func fit(_ available: CGSize) -> CGSize {
    let w = CGFloat(preview.width)
    let h = CGFloat(preview.height)
    let scale = min(1, available.width * 0.55 / w, available.height * 0.6 / h)
    return CGSize(width: max(420, w * scale), height: max(145, h * scale + 44))
  }
}

@MainActor @Observable final class PinBoard: NSObject, NSWindowDelegate {
  private var windows: [NSPanel: Int] = [:]
  var count: Int { windows.count }
  func show(_ item: PinImage) -> Bool {
    guard windows.values.reduce(0, +) + item.cost <= 256 * 1024 * 1024, count < 12 else {
      return false
    }
    let screen =
      NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
    let frame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 900, height: 600)
    let size = item.fit(frame.size)
    let panel = PinPanel(
      contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.title = "七巧 · 贴图"
    panel.level = .floating
    panel.isFloatingPanel = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isMovableByWindowBackground = true
    panel.isReleasedWhenClosed = false
    panel.delegate = self
    let view = NSHostingView(
      rootView: PinContent(
        item: item, opacity: { [weak panel] value in panel?.alphaValue = value },
        setPinned: { [weak panel] pinned in
          panel?.isFloatingPanel = pinned
          panel?.level = pinned ? .floating : .normal
        },
        close: { [weak panel] in panel?.close() }))
    view.sizingOptions = [.minSize]
    panel.contentView = view
    panel.contentMinSize = CGSize(width: 420, height: 145)
    panel.setContentSize(size)
    let offset = CGFloat(count % 5) * 20
    panel.setFrameOrigin(
      CGPoint(x: frame.midX - size.width / 2 + offset, y: frame.midY - size.height / 2 - offset))
    panel.setFrame(panel.constrainFrameRect(panel.frame, to: screen), display: false)
    windows[panel] = item.cost
    panel.orderFrontRegardless()
    return true
  }
  func windowWillClose(_ notification: Notification) {
    guard let panel = notification.object as? NSPanel else { return }
    windows[panel] = nil
    panel.contentView = nil
  }
  func closeAll() { for window in Array(windows.keys) { window.close() } }
}
private final class PinPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { close() }
}

struct PinZoom: Equatable {
  private(set) var scale: CGFloat = 1
  static let range: ClosedRange<CGFloat> = 0.25...8
  mutating func set(_ value: CGFloat) {
    guard value.isFinite else { return }
    scale = min(Self.range.upperBound, max(Self.range.lowerBound, value))
  }
  func size(image: CGSize, viewport: CGSize) -> CGSize {
    guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else {
      return .zero
    }
    let fit = min(viewport.width / image.width, viewport.height / image.height)
    return CGSize(width: image.width * fit * scale, height: image.height * fit * scale)
  }
}

struct PinContent: View {
  let item: PinImage
  let opacity: (CGFloat) -> Void
  let setPinned: (Bool) -> Void
  let close: () -> Void
  @State private var pinned = true
  @State private var zoom = PinZoom()
  @GestureState private var magnification: CGFloat = 1
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var current: PinZoom {
    var result = zoom
    result.set(zoom.scale * magnification)
    return result
  }
  private var percent: String { "\(Int((current.scale * 100).rounded()))%" }

  @State private var alpha: CGFloat = 1
  @State private var message = ""
  @State private var failure = false
  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    VStack(spacing: 0) {
      GeometryReader { geo in
        let size = current.size(
          image: CGSize(width: item.preview.width, height: item.preview.height), viewport: geo.size)
        ClayScroll([.horizontal, .vertical]) {
          Image(decorative: item.preview, scale: 1).resizable()
            .frame(width: size.width, height: size.height)
        }.defaultScrollAnchor(.center)
          .simultaneousGesture(
            MagnifyGesture().updating($magnification) { value, state, _ in
              state = value.magnification
            }.onEnded { zoom.set(zoom.scale * $0.magnification) }
          )
          .help("捏合缩放，放大后滚动查看。按 ⌘0 适应窗口")
      }
      HStack(spacing: 5) {
        Button {
          zoom.set(zoom.scale / 1.25)
        } label: {
          Image(systemName: "minus")
        }
        .disabled(zoom.scale <= PinZoom.range.lowerBound)
        .keyboardShortcut("-").accessibilityLabel("缩小").panelHint("缩小 · ⌘−")
        Button(percent) { zoom.set(1) }.monospacedDigit().keyboardShortcut("0")
          .accessibilityLabel("适应窗口").accessibilityValue(percent).panelHint("适应窗口 · ⌘0")
        Button {
          zoom.set(zoom.scale * 1.25)
        } label: {
          Image(systemName: "plus")
        }
        .disabled(zoom.scale >= PinZoom.range.upperBound)
        .keyboardShortcut("=").accessibilityLabel("放大").panelHint("放大 · ⌘=")
        Button {
          pinned.toggle()
          setPinned(pinned)
        } label: {
          Image(systemName: pinned ? "pin.fill" : "pin.slash")
        }
        .buttonStyle(ClayButton(primary: pinned))
        .accessibilityLabel(pinned ? "取消置顶" : "置顶贴图")
        .panelHint(pinned ? "取消置顶" : "置顶贴图")
        Spacer(minLength: 0)
        PinOpacity(value: $alpha).frame(minWidth: 48, maxWidth: 156).accessibilityLabel("不透明度")
          .accessibilityValue("\(Int((alpha * 100).rounded()))%").panelHint("调整贴图透明度").onChange(
            of: alpha
          ) { _, value in opacity(value) }
        Button(message.isEmpty ? "复制" : message) {
          let board = NSPasteboard.general
          board.clearContents()
          message = board.setData(item.png, forType: .png) ? "已复制" : "失败"
        }.task(id: message) {
          if !message.isEmpty {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { message = "" }
          }
        }
        Button("保存…") {
          let panel = NSSavePanel()
          panel.allowedContentTypes = [.png]
          panel.nameFieldStringValue = "七巧贴图.png"
          panel.level = .floating
          if panel.runModal() == .OK, let url = panel.url {
            Task { do { try await Editor.write(item.png, url) } catch { failure = true } }
          }
        }
        Button(action: close) { Image(systemName: "xmark") }
          .keyboardShortcut(.cancelAction).accessibilityLabel("关闭贴图").panelHint("关闭贴图 · Esc")
      }.controlSize(.small).padding(8)
    }.frame(minWidth: 420, minHeight: 145).background(Color.cream).foregroundStyle(Color.ink).tint(
      .honey
    )
    .environment(\.clayQuiet, reduce)
    .buttonStyle(ClayButton())
    .alert("保存失败，请检查目标文件夹", isPresented: $failure) { Button("知道了") {} }
  }
}

private struct PinOpacity: View {
  @Binding var value: CGFloat
  @FocusState private var focused: Bool
  private func adjust(_ delta: CGFloat) { value = min(1, max(0.25, value + delta)) }

  var body: some View {
    GeometryReader { geo in
      let travel = max(1, geo.size.width - 16)
      let offset = travel * (value - 0.25) / 0.75
      ZStack(alignment: .leading) {
        Capsule().fill(Color.shadowClay.opacity(0.18)).frame(height: 6)
        Capsule().fill(Color.honey.gradient).frame(width: offset + 8, height: 6)
        Circle().fill(Color.cream).overlay(Circle().strokeBorder(Color.honey, lineWidth: 2))
          .shadow(color: .shadowClay.opacity(0.35), radius: 2, y: 2)
          .frame(width: 16, height: 16)
          .background(Circle().fill(Color.honey.opacity(focused ? 0.18 : 0)).padding(-4))
          .offset(x: offset)
      }.frame(height: 28).contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { gesture in
            focused = true
            value = 0.25 + 0.75 * min(1, max(0, (gesture.location.x - 8) / travel))
          })
    }.frame(height: 28).focusable().focused($focused).focusEffectDisabled()
      .onKeyPress(.leftArrow) {
        adjust(-0.05)
        return .handled
      }
      .onKeyPress(.rightArrow) {
        adjust(0.05)
        return .handled
      }
      .accessibilityElement().accessibilityAdjustableAction { direction in
        adjust(direction == .increment ? 0.05 : -0.05)
      }
  }
}
