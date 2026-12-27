import AppKit

enum Capture {
  // A cropped still intentionally keeps the original screen buffer alive
  // during immediate delivery. A recovery editor can outlive that delivery
  // by hours. Give it only the selected pixels, with marks still editable.
  @concurrent static func recoveredCrop(_ image: CGImage) async throws -> CGImage {
    try Task.checkCancellation()
    let detached = Flatten.image(image, marks: []) ?? image
    try Task.checkCancellation()
    return detached
  }

  @concurrent static func readable(_ image: CGImage, marks: [Mark]) async throws -> CGImage? {
    try Task.checkCancellation()
    return marks.isEmpty ? image : Flatten.image(image, marks: marks)
  }
  enum Mode { case area, window, windows, screen, text, qr }
  @concurrent static func recognize(_ image: CGImage) async throws -> Data {
    try await ReadingWorker.run { Data(try ClipImageReader.Inspection.text.perform(image).reading.text.utf8) }
  }
  enum ReadingResult: Equatable {
    case copied
    case pending(String, issue: String)
    case retry(String)
  }

  @MainActor static func copyText(_ image: CGImage, board: NSPasteboard, original: Int? = nil)
    async throws -> ReadingResult
  {
    let original = original ?? board.changeCount
    let data = try await recognize(image)
    try Task.checkCancellation()
    guard !data.isEmpty else { return .retry("未识别到文字，请框选清晰的文字区域") }
    guard original == board.changeCount else {
      return .pending(String(decoding: data, as: UTF8.self), issue: "剪贴板已有新内容，未覆盖")
    }
    let version = board.clearContents()
    guard board.setData(data, forType: .string), board.changeCount == version else {
      return .pending(String(decoding: data, as: UTF8.self), issue: "已识别文字，未能复制")
    }
    return .copied
  }
  static func hex(_ color: NSColor) -> String? {
    guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
    return "#"
      + [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
        String(format: "%02X", Int((max(0, min(1, $0)) * 255).rounded()))
      }.joined()
  }
}
extension Model {
  func sample(keepWorkspace: Bool = false) {
    guard !busy, !revealEditor() else { return }
    busy = true
    reclaimAfterCapture = true
    shotResult.close()
    hideForShot(keepWorkspace)
    let original = NSPasteboard.general.changeCount
    NSColorSampler().show { color in
      let sampled = color.flatMap(Capture.hex)
      Task { @MainActor in
        self.busy = false
        guard let hex = sampled, let color = ClipColor.parse(hex) else { return }
        self.shotResult.sampled(color, original: original, board: .general)
      }
    }
  }
  func requestShotAccess() -> Bool {
    if CGPreflightScreenCaptureAccess() { return true }
    let alert = NSAlert()
    alert.messageText = "允许七巧截取屏幕内容？"
    alert.informativeText = "自由框选需要直接读取屏幕。系统可能提示“绕过窗口选择器”或提到音频。七巧只截取画面，不录制声音。若只想共享单个窗口，可取消后选择「窗口截图」。"
    alert.addButton(withTitle: "继续")
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "打开录屏设置…")
    let response = alert.runModal()
    if response == .alertThirdButtonReturn { PermissionPane.screen.open() }
    guard response == .alertFirstButtonReturn else { return false }
    if CGRequestScreenCaptureAccess() { return true }
    shotNotice("请在系统设置允许录屏后重试")
    return false
  }

  func capture(_ mode: Capture.Mode, keepWorkspace: Bool = false, menuStill: MenuStill? = nil) {
    guard !busy, !revealEditor() else { return }
    if mode == .area, let batch = shotBatch, batch.phase == .ready {
      captureNext(batch, menuStill: menuStill)
      return
    }
    guard mode == .window || requestShotAccess() else { return }
    var clipboard = mode == .area || mode == .text ? ShotClipboard(.general) : nil
    let options = mode == .text || mode == .qr ? ShotOptions() : shotOptions
    let previous = lastShot
    busy = true
    shotResult.close()
    hideForShot(keepWorkspace)
    shotTask = Task {
      defer {
        shotTask = nil
        if scrolling == nil { busy = false }
      }
      do {
        if mode == .screen { try await Task.sleep(for: .milliseconds(100)) }
        let output = try await Capture.take(mode, previous: previous, options: options, menuStill: menuStill) {
          clipboard = ShotClipboard(.general, original: $0)
        }
        try Task.checkCancellation()
        toolNotice.finishCapture()
        switch output {
        case .scroll(let area):
          guard let screen = NSScreen.screens.first(where: { ShotDisplay.read($0) == area.display })
          else { throw ShotError.changed }
          lastShot = area
          let session = LongCapture(model: self, screen: screen)
          scrolling = session
          session.start(area.rect)
        case .image(let image, let area, let action, let history, let tool):
          let marks = history.marks
          if let area { lastShot = area }
          if mode == .qr || mode == .text || action == .qr || action == .text {
            guard let composed = try await Capture.readable(image, marks: marks) else { throw ShotError.size }
            try Task.checkCancellation()
            shotResult.scan(composed, qr: mode == .qr || action == .qr, model: self, original: clipboard?.original)
          } else if action == .pin {
            let item = try? await PinImage.render(image, marks: marks)
            try Task.checkCancellation()
            if let item, pins.show(item) {
              if pins.hiddenAll { shotNotice(pins.pinMessage) }
              await shotFeedback.completed(pins.pinCompletion)
            } else {
              let recovery = try await Capture.recoveredCrop(image)
              edit(recovery, area: area, options: options, history: history, tool: tool)
              shotNotice("无法置顶贴图，截图已保留在标注窗口")
            }
          } else if action == .copy, let clipboard {
            let data = try await Flatten.png(image, marks: marks, storage: .delivery)
            try Task.checkCancellation()
            switch clipboard.commit(data) {
            case .copied:
              shotResult.copied("已复制截图", png: data, model: self)
              await shotFeedback.completed(.copied)
            case .changed, .failed:
              let recovery = try await Capture.recoveredCrop(image)
              edit(recovery, area: area, options: options, history: history, tool: tool)
              shotNotice("未能复制，截图已保留在标注窗口")
            }
          } else {
            var editorOptions = options
            if mode != .area || area == nil { editorOptions.shadow = false }
            edit(image, area: area, options: editorOptions, history: history, tool: tool,
                 save: action == .save, pickColor: action == .eyedropper,
                 copyAndSave: action == .copyAndSave, copyGuard: action == .copyAndSave ? clipboard : nil)
          }
        }
      } catch is CancellationError {
        return
      } catch {
        if !Task.isCancelled { shotNotice((error as? ShotError)?.rawValue ?? "处理失败，请检查录屏权限") }
      }
    }
  }
}
