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
  static let restoreKey = "pins.restoreOnLaunch.v1"

  struct SavedPin: Codable, Sendable {
    let id: UUID
    let frame: CGRect
    let alpha: CGFloat
    let pinned: Bool
    let clickThrough: Bool
  }

  private final class Record {
    let id: UUID
    let item: PinImage
    var alpha: CGFloat = 1
    var pinned = true
    var clickThrough = false
    init(id: UUID = UUID(), item: PinImage) {
      self.id = id
      self.item = item
    }
  }

  private let defaults: UserDefaults
  private let storageDirectory: URL
  private var records: [NSPanel: Record] = [:]
  private var restoring = false
  private var shuttingDown = false
  var count: Int { records.count }
  private(set) var hiddenAll = false
  var clickThroughCount: Int { records.values.count(where: { $0.clickThrough }) }

  var restoreOnLaunch: Bool {
    didSet {
      guard restoreOnLaunch != oldValue else { return }
      defaults.set(restoreOnLaunch, forKey: Self.restoreKey)
      if restoreOnLaunch {
        persistIfEnabled()
      } else {
        clearSavedPins()
      }
    }
  }

  init(defaults: UserDefaults = .standard, storageDirectory: URL? = nil) {
    self.defaults = defaults
    if let storageDirectory {
      self.storageDirectory = storageDirectory
    } else {
      let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory
      self.storageDirectory = base
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.qiqiao.preview", isDirectory: true)
        .appendingPathComponent("PinnedImages", isDirectory: true)
    }
    restoreOnLaunch = defaults.bool(forKey: Self.restoreKey)
    super.init()
  }

  @discardableResult
  func show(_ item: PinImage, id: UUID = UUID(), savedFrame: CGRect? = nil,
            alpha: CGFloat = 1, pinned: Bool = true, clickThrough: Bool = false) -> Bool {
    guard records.values.reduce(0, { $0 + $1.item.cost }) + item.cost <= 256 * 1024 * 1024, count < 12 else {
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
    panel.level = pinned ? .floating : .normal
    panel.isFloatingPanel = pinned
    panel.becomesKeyOnlyIfNeeded = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isMovableByWindowBackground = true
    panel.isReleasedWhenClosed = false
    panel.alphaValue = alpha
    panel.ignoresMouseEvents = clickThrough
    panel.delegate = self

    let record = Record(id: id, item: item)
    record.alpha = alpha
    record.pinned = pinned
    record.clickThrough = clickThrough

    let view = NSHostingView(
      rootView: PinContent(
        item: item,
        initialAlpha: alpha,
        initialPinned: pinned,
        initialClickThrough: clickThrough,
        opacity: { [weak self, weak panel] value in
          guard let panel else { return }
          panel.alphaValue = value
          self?.records[panel]?.alpha = value
          self?.persistIfEnabled()
        },
        setPinned: { [weak self, weak panel] value in
          guard let panel else { return }
          panel.isFloatingPanel = value
          panel.level = value ? .floating : .normal
          self?.records[panel]?.pinned = value
          self?.persistIfEnabled()
        },
        setClickThrough: { [weak self, weak panel] value in
          guard let panel else { return }
          self?.setClickThrough(value, for: panel)
        },
        close: { [weak panel] in panel?.close() }))
    view.sizingOptions = [.minSize]
    panel.contentView = view
    panel.contentMinSize = CGSize(width: 420, height: 145)
    if let savedFrame, !savedFrame.isEmpty {
      panel.setFrame(panel.constrainFrameRect(savedFrame, to: screen), display: false)
    } else {
      panel.setContentSize(size)
      let offset = CGFloat(count % 5) * 20
      panel.setFrameOrigin(
        CGPoint(x: frame.midX - size.width / 2 + offset, y: frame.midY - size.height / 2 - offset))
      panel.setFrame(panel.constrainFrameRect(panel.frame, to: screen), display: false)
    }
    records[panel] = record
    if !hiddenAll {
      panel.orderFrontRegardless()
    }
    persistIfEnabled()
    return true
  }

  func setClickThrough(_ enabled: Bool, for panel: NSPanel) {
    guard let record = records[panel] else { return }
    record.clickThrough = enabled
    panel.ignoresMouseEvents = enabled
    if enabled && panel.alphaValue > 0.85 {
      panel.alphaValue = 0.72
      record.alpha = 0.72
    }
    persistIfEnabled()
  }

  func restoreClickThroughAll() {
    for (panel, record) in records where record.clickThrough {
      record.clickThrough = false
      panel.ignoresMouseEvents = false
    }
    persistIfEnabled()
  }

  func hideAll() {
    guard !records.isEmpty else { return }
    hiddenAll = true
    for panel in records.keys {
      panel.orderOut(nil)
    }
  }

  func showAll() {
    hiddenAll = false
    for panel in records.keys {
      panel.orderFrontRegardless()
    }
  }

  func toggleHideAll() {
    if hiddenAll { showAll() } else { hideAll() }
  }

  func windowDidMove(_ notification: Notification) { persistIfEnabled() }
  func windowDidResize(_ notification: Notification) { persistIfEnabled() }

  func windowWillClose(_ notification: Notification) {
    guard let panel = notification.object as? NSPanel else { return }
    records[panel] = nil
    panel.contentView = nil
    if records.isEmpty { hiddenAll = false }
    persistIfEnabled()
  }

  func shutdown() {
    // Closing panels during termination must not overwrite the saved session.
    shuttingDown = true
    for window in Array(records.keys) { window.close() }
  }

  func closeAll() {
    let shouldPersist = restoreOnLaunch
    for window in Array(records.keys) { window.close() }
    if !shouldPersist { clearSavedPins() }
  }

  func persistIfEnabled() {
    guard restoreOnLaunch, !restoring, !shuttingDown else { return }
    let fm = FileManager.default
    do {
      try fm.createDirectory(at: storageDirectory, withIntermediateDirectories: true,
                             attributes: [.posixPermissions: 0o700])
      var manifest: [SavedPin] = []
      var keepFiles = Set<String>(["manifest.json"])
      for (panel, record) in records {
        let pngName = "\(record.id.uuidString).png"
        keepFiles.insert(pngName)
        let pngURL = storageDirectory.appendingPathComponent(pngName)
        if !fm.fileExists(atPath: pngURL.path) {
          try record.item.png.write(to: pngURL, options: .atomic)
        }
        manifest.append(SavedPin(
          id: record.id, frame: panel.frame, alpha: record.alpha,
          pinned: record.pinned, clickThrough: record.clickThrough))
      }
      let data = try JSONEncoder().encode(manifest)
      try data.write(to: storageDirectory.appendingPathComponent("manifest.json"), options: .atomic)
      if let existing = try? fm.contentsOfDirectory(atPath: storageDirectory.path) {
        for name in existing where !keepFiles.contains(name) {
          try? fm.removeItem(at: storageDirectory.appendingPathComponent(name))
        }
      }
    } catch {}
  }

  func clearSavedPins() {
    try? FileManager.default.removeItem(at: storageDirectory)
  }

  func restoreSavedPins() async {
    guard restoreOnLaunch else {
      clearSavedPins()
      return
    }
    let manifestURL = storageDirectory.appendingPathComponent("manifest.json")
    guard let data = try? Data(contentsOf: manifestURL),
      let saved = try? JSONDecoder().decode([SavedPin].self, from: data)
    else { return }
    restoring = true
    defer {
      restoring = false
      persistIfEnabled()
    }
    for entry in saved.prefix(12) {
      let pngURL = storageDirectory.appendingPathComponent("\(entry.id.uuidString).png")
      guard let png = try? Data(contentsOf: pngURL),
        let image = try? await PinImage.make(png)
      else { continue }
      guard restoreOnLaunch, !shuttingDown else { return }
      _ = show(image, id: entry.id, savedFrame: entry.frame,
               alpha: entry.alpha, pinned: entry.pinned, clickThrough: entry.clickThrough)
    }
  }
}
private final class PinPanel: NSPanel {
  override var canBecomeKey: Bool { !ignoresMouseEvents }
  override var canBecomeMain: Bool { false }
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
  let setClickThrough: (Bool) -> Void
  let close: () -> Void
  @State private var pinned: Bool
  @State private var clickThrough: Bool
  @State private var zoom = PinZoom()
  @GestureState private var magnification: CGFloat = 1
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var current: PinZoom {
    var result = zoom
    result.set(zoom.scale * magnification)
    return result
  }
  private var percent: String { "\(Int((current.scale * 100).rounded()))%" }

  @State private var alpha: CGFloat
  @State private var message = ""
  @State private var failure = false

  init(
    item: PinImage,
    initialAlpha: CGFloat = 1,
    initialPinned: Bool = true,
    initialClickThrough: Bool = false,
    opacity: @escaping (CGFloat) -> Void,
    setPinned: @escaping (Bool) -> Void,
    setClickThrough: @escaping (Bool) -> Void = { _ in },
    close: @escaping () -> Void
  ) {
    self.item = item
    self.opacity = opacity
    self.setPinned = setPinned
    self.setClickThrough = setClickThrough
    self.close = close
    _alpha = State(initialValue: initialAlpha)
    _pinned = State(initialValue: initialPinned)
    _clickThrough = State(initialValue: initialClickThrough)
  }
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
        Button {
          clickThrough.toggle()
          setClickThrough(clickThrough)
        } label: {
          Image(systemName: clickThrough ? "cursorarrow.click.badge.clock" : "cursorarrow")
        }
        .buttonStyle(ClayButton(primary: clickThrough))
        .accessibilityLabel("鼠标穿透")
        .panelHint("开启穿透后不挡下层点击，可在七巧菜单栏右键找回")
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
