import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class EditorActivity {
  var progress: String?
  var collectionFailed = false
  let redactions = EditorRedactions()
  #if PREVIEW_FIXTURES
    @ObservationIgnored var appliedMasks = 0
  #endif
  @ObservationIgnored var copiedPNG: Data?
  @ObservationIgnored weak var scrollSource: CGImage?
  @ObservationIgnored var scrollPreview: CGImage?

  // A crop has a different provider. Bind the export policy to its original
  // source now, before a file dialog or asynchronous handoff can intervene.
  func exportSource(_ frame: EditorCrop) -> (image: CGImage, isScroll: Bool)? {
    guard let source = frame.visible else { return nil }
    return (source, scrollSource === frame.image)
  }
}

@MainActor final class EditorWindow: NSPanel {
  override var canBecomeKey: Bool { true }
  let activity = EditorActivity()

  // performClose and programmatic close must both respect a pending commit.
  override func close() {
    guard activity.progress == nil else { return }
    super.close()
  }

  func finish() { super.close() }
}

struct Editor: View {
  @State var image: CGImage
  let pins: PinBoard
  let reading: EditorReading
  let quick: QuickDestination
  var activity = EditorActivity()
  var optionHeld: () -> Bool = { NSEvent.modifierFlags.contains(.option) }
  var filenameDefaults = UserDefaults.standard
  var writePNG: (Data, Data, String) async throws -> URL = { data, bookmark, stem in
    try await QuickFolder.save(data, bookmark: bookmark, stem: stem, suffix: "png")
  }
  @State private var showQuick = false
  @State private var quickMessage = ""
  @State private var quickWriting = false
  #if PREVIEW_FIXTURES
    var colorPreview: (CGPoint, NSPasteboard)? = nil
  #endif
  var copyBoard: () -> NSPasteboard = { .general }
  var selection: EditorSelection? = nil
  @State private var currentArea: ShotArea?
  @State private var currentShadow = false
  @State private var revised = false
  @State private var backup: EditorFrame?
  @State private var pending: EditorFrame?
  @State private var incompatible: EditorFrame?
  @State private var choosing = false
  @State private var requestID: UUID?
  @State private var moveTask: Task<Void, Never>?
  private var reviewing: Bool {
    choosing || pending != nil || incompatible != nil || redactions.active || partial != nil
  }
  private var frame: EditorFrame {
    EditorFrame(image: image, area: revised ? currentArea : selection?.area,
                shadow: revised ? currentShadow : selection?.shadow ?? false,
                history: history, caption: caption, selected: selected)
  }

  private func applyFrame(_ value: EditorFrame, restoring: Bool = false) {
    backup = restoring ? nil : frame
    releaseEditingInput()
    line.cancel()
    ruler = nil
    stopPicking()
    typing = false
    reading.clear()
    image = value.image
    history = value.history
    currentArea = value.area
    currentShadow = value.shadow
    revised = true
    selected = value.selected
    caption = value.caption
    error = ""
    pending = nil
    selection?.accepted(value.area)
  }

  private func reselect() {
    guard let selection, !reviewing, commands.acceptsTools, !showQuick else { return }
    let originalFrame = frame
    let token = UUID()
    requestID = token
    choosing = true
    selection.request(originalFrame.area) { result in
      guard requestID == token else { return }
      switch result {
      case .failure(let failure):
        choosing = false
        requestID = nil
        if failure is CancellationError { error = "" }
        else if let shot = failure as? ShotError { error = shot.rawValue }
        else { error = "未能重选，请检查录屏权限。原稿已保留。" }
      case .success(let (next, area)):
        moveTask = Task {
          defer { if requestID == token { choosing = false; requestID = nil; moveTask = nil } }
          do {
            let candidate = try await originalFrame.replacing(with: next, on: area, shadow: selection.shadow)
            guard requestID == token, !Task.isCancelled else { return }
            pending = candidate
          } catch {
            guard requestID == token, !Task.isCancelled else { return }
            incompatible = EditorFrame(image: next, area: area, shadow: selection.shadow,
              history: MarkHistory(), caption: "", selected: nil)
          }
        }
      }
    }
  }

  private func dismissReview() {
    redactions.cancel()
    moveTask?.cancel()
    moveTask = nil
    requestID = nil
    pending = nil
    incompatible = nil
    choosing = false
  }

  @State var history = MarkHistory()
  var saveOnOpen = false
  var pickColorOnOpen = false
  var copyAndSave = false
  var copyGuard: ShotClipboard?
  var collect: (@MainActor (Data) async throws -> Void)?
  @State var tool = Ink.redact
  @State private var initialized = false
  let done: (ShotCompletion?, String) -> Void
  private var marks: [Mark] { history.marks }
  @State private var selecting = false
  @State private var selected: Int?
  @State private var canvasStyle = EditorCanvasStyle()
  @State private var showBeautify = false
  @State private var measuring = false
  @State private var ruler: EditorRulerMeasurement?
  private var redactions: EditorRedactions { activity.redactions }
  private var crop: EditorCrop { EditorCrop(image, rect: history.crop) }
  private var original: CGSize { crop.rect.size }
  private var exportDimensions: CGSize { canvasStyle.outputSize(for: cropPreview?.size ?? original) }
  private func modify(_ edit: (inout Mark) -> Void) {
    guard let selected, marks.indices.contains(selected) else { return }
    history.change { edit(&$0[selected]) }
  }
  @ViewBuilder private var inspector: some View {
    if let selected, marks.indices.contains(selected) {
      let mark = marks[selected]
      if selecting || mark.ink != tool { Text(mark.ink.toolTitle) }
      if history.captionCovered(live ?? mark, size: original) {
        Text("文字与遮挡重叠，已隐藏内容")
      } else if mark.ink == .mosaic {
        Text("导出后无法还原。在编辑器中" + AnnotationHints.reveal)
      } else {
        MarkStyleControls(
          ink: mark.ink,
          style: Binding(get: { marks.indices.contains(selected) ? marks[selected].style : mark.style },
                         set: { value in modify { $0.style = value } }),
          commands: commands, editing: true)
        if mark.ink == .label {
          TextField("修改文字", text: $caption).focused($typing).onSubmit { applyCaption() }
          Button("更新文字") { applyCaption() }
        }
        if mark.ink == .redact { Text(AnnotationHints.reveal) }
      }
      Button("删除", role: .destructive) {
        guard !drawing, marks.indices.contains(selected) else { return }
        self.selected = nil
        typing = false
        caption = ""
        history.change { $0.remove(at: selected) }
      }.keyboardShortcut(commands.shortcut(.delete))
        .accessibilityLabel("删除" + mark.ink.toolTitle)
        .panelHint("按 Delete 删除选中的标注")
    }
  }
  private func applyCaption() {
    let value = caption.trimmingCharacters(in: .whitespacesAndNewlines)
    if !value.isEmpty { modify { $0.caption = value } }
    typing = false
  }
  @AppStorage("capture.styles.v1") private var savedStyles = Data()
  #if PREVIEW_FIXTURES
    @State private var sampleStyles = Data()
  #endif
  private var styles: Binding<Data> {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") { return $sampleStyles }
    #endif
    return $savedStyles
  }
  private var defaultStyle: Binding<MarkStyle> {
    let ink = tool
    return Binding(
      get: { MarkStyle.load(ink, from: styles.wrappedValue) },
      set: { styles.wrappedValue = $0.saving(ink, in: styles.wrappedValue) })
  }
  @FocusState private var typing: Bool
  @State private var caption = ""
  @State private var stroke: MarkStroke?
  @State private var line = PolylineDraft()
  @State private var linePointer: CGPoint?
  @State private var constrained = false
  @State private var cropPreview: CGRect?
  @State private var toolbarHidden = false
  @State private var partial: ShotDualDelivery?
  @State private var retryGuard: ShotClipboard?
  @State private var dualWriting = false
  private var live: Mark? {
    if let linePointer, line.active {
      return line.preview(to: linePointer, size: original, constrained: constrained)
    }
    if let stroke, stroke.duplicate && stroke.clicked { return nil }
    return stroke?.live ?? line.mark
  }
  private var drawing: Bool { stroke != nil || line.active || cropPreview != nil }
  @State private var exportTask: Task<Void, Never>?
  private var saving: Bool { activity.progress != nil }
  @State private var pinning = false
  @State private var preparingPreview = false
  @State private var submittingPreview = false

  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var error = ""
  @State private var pointer = EditorPointer()
  @State private var picking = false
  @State private var format = EditorColor.Format.hex
  @State private var copiedColor: EditorColor?

  private var masks: [Mark] { marks.filter { $0.ink.isCover } }
  private func copyColor(_ point: CGPoint, in size: CGSize) {
    guard collect == nil, !reading.active, !saving, !drawing, !typing else { return }
    picking = false
    copiedColor = nil
    guard
      let source = crop.visible,
      let color = EditorColor.sample(source, at: point, in: size, marks: marks)
    else {
      error = "取色未完成，请在预览更新后重试"
      return
    }
    let value = color.text(format)
    #if PREVIEW_FIXTURES
      let board = colorPreview?.1 ?? NSPasteboard.general
    #else
      let board = NSPasteboard.general
    #endif
    guard ReadingSession.write(value, to: board) != nil else {
      error = "复制颜色失败"
      return
    }
    copiedColor = color
    error = "已复制 " + value
  }

  private func stopPicking() {
    picking = false
    if copiedColor != nil {
      copiedColor = nil
      error = ""
    }
  }

  private var commands: EditorCommands {
    EditorCommands(
      typing: typing, dragging: drawing, picking: picking, busy: saving || reading.active || reviewing || showQuick)
  }

  private func chooseTool(_ ink: Ink?) {
    guard !drawing else { return }
    if selecting || selected != nil || (tool == .label && ink != .label) { caption = "" }
    selected = nil
    typing = false
    stopPicking()
    measuring = false
    ruler = nil
    error = ""
    selecting = ink == nil
    if let ink {
      tool = ink
      if ink == .label { typing = true }
    }
  }

  private func navigateHistory(redo: Bool) {
    if line.active, !redo {
      line.undoVertex()
      linePointer = nil
      return
    }
    guard commands.acceptsTools else { return }
    selected = nil
    caption = ""
    stopPicking()
    ruler = nil
    let previous = masks
    if redo { history.redo() } else { history.undo() }
    let next = masks
    error = previous != next && !previous.isEmpty ? "遮挡已变化，请检查敏感内容" : ""
  }

  private func finishLine() {
    linePointer = nil
    guard let mark = line.finish() else { return }
    place(mark)
  }

  private func place(_ mark: Mark) {
    history.change { $0.append(mark) }
    // Keep drawing with the same tool. Its width control now edits the
    // finished mark, so undoing a wheel step won't delete the stroke.
    if !mark.ink.isCover && mark.ink != .highlight { selected = marks.indices.last }
  }

  private func releaseEditingInput() {
    toolbarHidden = false
    stroke = nil
    cropPreview = nil
    linePointer = nil
    constrained = false
  }

  private func resize(_ target: CGRect, finished: Bool) {
    guard !saving, !reviewing, !reading.active, !showQuick, !picking, !line.active,
          !target.isEmpty, crop.bounds.contains(target) else { return }
    if !finished {
      if cropPreview == nil {
        typing = false
        selected = nil
        ruler = nil
        stopPicking()
      }
      cropPreview = target
      return
    }
    cropPreview = nil
    guard target != crop.rect else { return }
    if selecting || selected != nil { caption = "" }
    selected = nil
    ruler = nil
    stopPicking()
    let previous = crop.rect
    history.reframe(from: previous, to: target)
    error = ""
  }

  private func inputKey(_ event: NSEvent) -> Bool {
    if event.type == .keyUp, event.keyCode == 49, toolbarHidden {
      toolbarHidden = false
      return true
    }
    guard !typing, !reviewing, !reading.active, !saving, !showQuick, !showBeautify else { return false }
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if event.type == .flagsChanged {
      guard stroke != nil || line.active else { return false }
      constrained = flags.contains(.shift)
      if let point = stroke?.point { stroke?.update(point, size: original, constrained: constrained) }
      return false
    }
    guard event.type == .keyDown else { return false }
    if event.isARepeat, event.keyCode == 36 || event.keyCode == 76 {
      // Holding Return to finish a polyline must not immediately export it.
      return flags.isEmpty || flags == .option || flags == .command
    }
    if event.keyCode == 49, flags.isEmpty, !picking {
      // Focus loss already ended the gesture. Holding the same key when
      // the editor becomes key again must not start a new one.
      if !event.isARepeat { toolbarHidden = true }
      return true
    }
    if line.active {
      switch (event.keyCode, flags) {
      case (36, []), (76, []): if !event.isARepeat { finishLine() }
      case (53, []): line.cancel(); linePointer = nil
      case (51, []), (117, []), (6, .command): navigateHistory(redo: false)
      default: return false
      }
      return true
    }
    guard commands.acceptsTools, let edge = CropEdge(rawValue: event.keyCode) else { return false }
    if flags == .command || flags == [.command, .shift] {
      let next = edge.adjusted(crop.rect, within: crop.bounds, shrinking: flags.contains(.shift))
      resize(next, finished: true)
      return true
    }
    guard flags.isEmpty || flags == .shift, selected != nil || history.crop != nil else { return false }
    let step: CGFloat = flags.contains(.shift) ? 10 : 1
    let delta = CGSize(width: edge == .left ? -step : edge == .right ? step : 0,
                       height: edge == .up ? -step : edge == .down ? step : 0)
    if selected != nil {
      modify { $0 = $0.shifted(delta, size: original) }
    } else {
      let grid = RegionGrid(bounds: crop.bounds, scale: 1)
      resize(grid.move(crop.rect, x: delta.width, y: delta.height), finished: true)
    }
    return true
  }

  private func beginStroke(_ event: EditorCanvasInput.Pointer) {
    let scale = event.pixelsPerPoint
    typing = false
    stopPicking()
    error = ""
    let duplicate = event.modifiers.contains(.option)
    if selecting || duplicate || selected != nil || !tool.isCover && !marks.isEmpty {
      let handle = selected.flatMap { i in
        marks.indices.contains(i) ? marks[i].handle(at: event.point, size: original, radius: 8 * scale) : nil
      }
      let hit = handle == nil
        ? history.selection(at: event.point, size: original, tolerance: 5 * scale) : selected
      if let hit, marks.indices.contains(hit), handle != nil || selecting || duplicate || !tool.isCover {
        selected = hit
        var seed = marks[hit]
        if duplicate, seed.ink == .number { seed.caption = Mark.nextNumber(marks) }
        caption = seed.ink == .label ? seed.caption : ""
        stroke = MarkStroke(seed, at: event.point, pixelsPerPoint: scale,
                            moving: true, duplicate: duplicate, handle: handle)
        return
      }
      // The text tool can place the same caption again on empty canvas.
      if selected != nil, selecting || tool != .label { caption = "" }
      selected = nil
      if selecting { return }
    }
    let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
    if tool == .label && text.isEmpty { error = "请先输入文字，再点击图片"; return }
    var mark = Mark(ink: tool, points: [Mark.unitPoint(event.point, in: original)],
      caption: tool == .number ? Mark.nextNumber(marks) : (tool == .label ? text : ""))
    mark.style = defaultStyle.wrappedValue
    mark.strokeReference = max(Mark.baseThickness(original), min(7, 3 * scale))
    stroke = MarkStroke(mark, at: event.point, pixelsPerPoint: scale)
  }

  private func handlePointer(_ event: EditorCanvasInput.Pointer) {
    guard !reviewing, !saving, !reading.active, !showQuick else { return }
    if picking {
      if event.phase == .up { copyColor(event.point, in: original) }
      return
    }
    let unit = Mark.unitPoint(event.point, in: original)
    if measuring {
      let start = event.phase == .down ? unit : ruler?.startUnit ?? unit
      ruler = EditorRulerMeasurement(startUnit: start, endUnit: unit, imageSize: original)
      return
    }
    constrained = event.modifiers.contains(.shift)
    if line.active {
      linePointer = unit
      guard event.phase == .up else { return }
      if event.clicks > 1 { finishLine(); return }
      if let vertex = line.preview(to: unit, size: original, constrained: constrained)?.points.last {
        line.add(Mark(ink: .line, points: [vertex]))
        linePointer = nil
      }
      return
    }
    if event.phase == .down { beginStroke(event); return }
    guard event.phase != .hover, stroke != nil else { return }
    stroke?.update(event.point, size: original, constrained: constrained)
    guard event.phase == .up, let final = stroke else { return }
    stroke = nil
    let mark = final.live
    if final.moving {
      if final.duplicate {
        guard !final.clicked, final.source.points != mark.points else { return }
        history.change { $0.append(mark) }
        selected = marks.indices.last
      } else {
        modify { $0 = mark }
      }
    } else if mark.ink == .line && final.clicked {
      line.add(final.source)
    } else if mark.ink == .label || mark.ink == .number || mark.points.count > 1 {
      place(mark)
    }
  }

  private var canvas: some View {
    let frame = EditorCrop(image, rect: cropPreview ?? history.crop)
    let shown = cropPreview == nil ? marks : marks.map { $0.reframed(from: crop.rect, to: frame.rect) }
    return Color.clear.aspectRatio(frame.bounds.width / frame.bounds.height, contentMode: .fit)
      .overlay {
        GeometryReader { geo in
          let area = frame.frame(in: geo.size)
          if let source = frame.visible {
            EditorBackdrop(image: source, scrollPreview: activity.scrollSource === image ? activity.scrollPreview : nil,
                           original: frame)
              .overlay {
                EditorPointerSurface(pointer: pointer, original: frame.rect.size, marks: shown,
                  live: live, selected: selected, source: source, duplicating: stroke?.duplicate == true,
                  showHandles: !toolbarHidden)
                if let vertices = line.mark, !toolbarHidden { EditorLineVertices(mark: vertices) }
                if let ruler { rulerOverlay(ruler, in: area.size) }
              }
              .frame(width: area.width, height: area.height).clipped()
              .position(x: area.midX, y: area.midY).allowsHitTesting(false)
          }
          EditorCanvasInput(crop: frame,
            enabled: !saving && !reviewing && !reading.active && !showQuick,
            edges: !picking && !line.active && !measuring && !toolbarHidden && stroke == nil,
            tracksLine: line.active, pointer: handlePointer, resize: resize,
            keyboard: inputKey, resign: releaseEditingInput)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity).bed(15)
  }

  private var editingHint: String {
    if picking { return "点按图片复制色值，Esc 退出取色" }
    if measuring { return ruler == nil ? "拖动测量距离" : "拖动重新测量" }
    if !error.isEmpty { return error }
    if line.active { return AnnotationHints.polyline }
    if cropPreview != nil { return AnnotationHints.edges }
    if typing { return selected == nil ? "输入文字后点按图片放置" : "回车更新文字" }
    if selected != nil { return AnnotationHints.moving }
    if selecting { return marks.isEmpty ? "拖动边缘裁切图片" : "点按标注可修改" }
    if tool == .number { return tool.drawingHint + " " + Mark.nextNumber(marks) }
    return tool.drawingHint
  }

  private var editorStatus: some View {
    let dimensions = "\(Int(exportDimensions.width)) × \(Int(exportDimensions.height))"
    let detail = picking || measuring || !error.isEmpty || line.active || typing
      ? editingHint : "拖动边缘裁切图片。\(AnnotationHints.edges)。\(AnnotationHints.hide)"
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        Text(dimensions).foregroundStyle(.secondary).accessibilityLabel("导出尺寸 " + dimensions)
        Text(editingHint)
      }.fixedSize()
      Text(editingHint).lineLimit(2)
    }.font(.caption).help("导出尺寸 \(dimensions) 像素。\n" + detail)
  }

  private var cancelButton: some View {
    let title = line.active ? "取消折线" : collect == nil ? "取消" : "取消本张"
    let help: String
    if typing || drawing && !line.active { help = "" }
    else if picking { help = "按 Esc 退出取色" }
    else if line.active { help = "按 Esc 取消折线" }
    else { help = collect == nil ? "按 Esc 取消编辑" : "按 Esc 取消本张，已收下的截图会保留" }
    return Button(title) {
      guard !reviewing, !showQuick, !saving else { return }
      if picking { stopPicking() } else if line.active { line.cancel(); linePointer = nil }
      else if !drawing { done(nil, "") }
    }.keyboardShortcut(typing || drawing ? nil : .cancelAction)
      .panelHint(help)
  }

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    VStack(spacing: 14) {
      HStack {
        EditorToolStrip(commands: commands, active: selecting ? nil : tool, choose: chooseTool)
        Button("撤销", systemImage: "arrow.uturn.backward") { navigateHistory(redo: false) }
          .disabled(!line.active && (!history.canUndo || !commands.acceptsTools))
          .accessibilityLabel(line.active ? "撤回上一个节点" : "撤销")
          .keyboardShortcut(commands.shortcut("z", modifiers: .command))
          .panelHint(line.active ? "按退格键或 ⌘Z 撤回上一个节点" : "撤销（⌘Z）")
        Button("重做", systemImage: "arrow.uturn.forward") { navigateHistory(redo: true) }
          .disabled(!history.canRedo || !commands.acceptsTools)
          .accessibilityLabel("重做")
          .keyboardShortcut(commands.shortcut("z", modifiers: [.command, .shift]))
          .panelHint("重做（⇧⌘Z）")
        Divider().frame(height: 18)
        Button("查找遮挡", systemImage: "eye.slash.circle") {
          findRedactionAreas()
        }
        .disabled(!commands.acceptsTools)
        .accessibilityLabel("查找遮挡")
        .panelHint("查找手机号、邮箱、密钥等敏感信息，确认后遮挡")
        Button("美化", systemImage: "photo.artframe") {
          showBeautify.toggle()
        }
        .accessibilityLabel("美化").accessibilityAddTraits(canvasStyle.enabled ? .isSelected : [])
        .foregroundStyle(canvasStyle.enabled ? Color.studioAction : Color.primary)
        .disabled(!commands.acceptsTools)
        .panelHint("设置留白、渐变背景、圆角、阴影与比例预设")
        .popover(isPresented: $showBeautify) {
          beautifyPopover
        }
        Button("标尺", systemImage: "ruler") {
          measuring.toggle()
          if measuring {
            selecting = false
            stopPicking()
          } else {
            ruler = nil
          }
        }
        .accessibilityLabel("标尺").accessibilityAddTraits(measuring ? .isSelected : [])
        .foregroundStyle(measuring ? Color.studioAction : Color.primary)
        .disabled(!commands.acceptsTools)
        .panelHint("按原图像素测距，导出时不包含标尺线")
      }.labelStyle(EditorActionLabel()).editorChrome(hidden: toolbarHidden)
      HStack {
        if selection != nil {
          Button("重选区域", systemImage: "crop", action: reselect)
            .keyboardShortcut(commands.shortcut("r", modifiers: [.command, .shift]))
            .disabled(!commands.acceptsTools)
            .panelHint("按 ⇧⌘R 重新框选，确认后替换图片。\(AnnotationHints.edges)")
          if let backup {
            Button("返回上一稿", systemImage: "clock.arrow.circlepath") { applyFrame(backup, restoring: true) }
              .disabled(!commands.acceptsTools)
              .panelHint("恢复上次重选前的图片和标注，放弃本稿修改")
          }
        }
        if line.active {
          Button("完成折线", action: finishLine)
            .disabled((line.mark?.points.count ?? 0) < 2)
            .panelHint("双击或按回车完成折线")
        } else if selecting || selected != nil {
          inspector
        } else if tool.allowsStyle {
          MarkStyleControls(ink: tool, style: defaultStyle, commands: commands, editing: false)
          if tool == .label {
            TextField("输入文字", text: $caption).focused($typing).onSubmit { typing = false }
              .accessibilityLabel("标注文字")
          }
        }
        Spacer()
      }.frame(height: 26).editorChrome(hidden: toolbarHidden).onChange(of: tool) { _, tool in
        typing = tool == .label
        error = ""
      }
      canvas
      HStack {
        if collect == nil { colorControls }
        editorStatus
        Spacer()
        cancelButton
        if collect == nil { extractButton }
        Button("置顶贴图", systemImage: "pin") { export(.pin) }
          .keyboardShortcut(commands.shortcut("t"))
          .disabled(drawing)
          .accessibilityLabel("置顶贴图").panelHint("置顶贴图（T 或 ⌘P）")
          .background {
            // Keep the original command shortcut available alongside the single-key action.
            Button(action: { export(.pin) }) { Color.clear }
              .buttonStyle(.plain).keyboardShortcut(commands.shortcut("p", modifiers: .command)).accessibilityHidden(true)
              .allowsHitTesting(false)
          }
        Button("预览", systemImage: "eye") { openPreview() }
          .keyboardShortcut(commands.shortcut("p", modifiers: [.command, .shift]))
          .disabled(drawing || typing || picking)
          .accessibilityLabel("预览图片")
          .panelHint("用“预览”打开只读副本（⇧⌘P）。10 分钟后或退出七巧时清理，需要保留请另存。")
        saveButton
        Button {
          openQuick(direct: !optionHeld())
        } label: {
          Image(systemName: "folder.badge.plus")
        }.background {
          // The shortcut has already matched. Only a click should sample the live Option key.
          Button(action: { openQuick(direct: true) }) { Color.clear }
            .buttonStyle(.plain).keyboardShortcut(commands.shortcut("s", modifiers: [.command, .shift]))
            .accessibilityHidden(true).allowsHitTesting(false)
        }
          .disabled(!commands.acceptsTools || quick.busy)
          .accessibilityLabel("快速保存 PNG").panelHint("快速保存 PNG（⇧⌘S）。按住 ⌥ 点按可更改文件夹")
          .accessibilityAction(named: "快速保存设置") { openQuick(direct: false) }
          .contextMenu { Button("快速保存设置…") { openQuick(direct: false) } }
        if collect != nil && activity.collectionFailed {
          Button("仅复制本张", systemImage: "doc.on.doc") {
            copyOutput(keepOpen: true)
          }
          .disabled(drawing)
          .accessibilityLabel("仅复制本张")
          .panelHint("复制当前图片后仍可重试收下本张")
        }
        Button(collect == nil ? "复制图片" : "收下本张", systemImage: collect == nil ? "doc.on.doc" : "tray.and.arrow.down") {
          if let collect { export(.collect(collect)) }
          else { copyOutput(keepOpen: optionHeld()) }
        }.buttonStyle(ClayButton(primary: true))
          .disabled(drawing)
          .keyboardShortcut(commands.acceptsTools ? .defaultAction : nil)
          .accessibilityLabel(collect == nil ? "复制图片" : "收下本张")
          .panelHint(collect == nil ? "回车复制图片。按住 ⌥ 点按或按 ⌥↩ 复制后继续编辑" : "回车收下本张，不更改剪贴板")
          .background {
            if collect == nil {
              Button(action: { copyOutput(keepOpen: true) }) { Color.clear }
                .buttonStyle(.plain).keyboardShortcut(commands.shortcut(.return, modifiers: .option))
                .accessibilityHidden(true).allowsHitTesting(false)
            }
          }
      }.labelStyle(EditorActionLabel()).editorChrome(hidden: toolbarHidden)
    }.padding().disabled(saving || reading.active || showQuick || reviewing)
      .accessibilityHidden(reading.active || showQuick || reviewing)
      .frame(minWidth: 740, minHeight: 360)
      .background(Color.cream)
      .overlay {
        if redactions.active {
          EditorRedactionReview(session: redactions) {
            let chosen = redactions.takeSelection()
            guard !chosen.isEmpty else { return }
            history.change { $0.append(contentsOf: chosen) }
            error = "已添加 \(chosen.count) 处实色遮挡，可按 ⌘Z 撤销"
          }
        } else if let pending {
          SelectionReview(frame: pending, cancel: dismissReview, accept: { applyFrame(pending) })
        } else if let incompatible {
          VStack(spacing: 14) {
            Text("裁切或标注无法完整移到新选区").font(.headline)
            Text("屏幕、选区或遮挡范围已改变。新稿将不含原标注和遮挡。")
            HStack {
              Button("返回原稿", action: dismissReview).keyboardShortcut(.cancelAction)
              Button("查看无标注新稿") {
                self.incompatible = nil
                pending = incompatible
              }
            }
          }.padding().background(Color.cream, in: RoundedRectangle(cornerRadius: 16))
        } else if choosing {
          ProgressView("正在重选…").padding().background(Color.cream, in: RoundedRectangle(cornerRadius: 16))
        } else if quickWriting {
          HStack {
            ProgressView().controlSize(.small)
            Text("正在保存 PNG…")
            Button("取消保存") { exportTask?.cancel() }.keyboardShortcut(.cancelAction)
          }.padding().background(Color.cream, in: RoundedRectangle(cornerRadius: 16))
        } else if let progress = activity.progress, !preparingPreview, !pinning {
          HStack {
            ProgressView().controlSize(.small)
            Text(progress)
            if dualWriting {
              Button("取消") { exportTask?.cancel() }.keyboardShortcut(.cancelAction)
            }
          }.padding().background(Color.cream, in: RoundedRectangle(cornerRadius: 16))
        } else if let partial {
          ZStack {
            Color.ink.opacity(0.23)
            ShotDeliveryReview(delivery: partial,
              save: { retry(partial, save: true) }, copy: { retry(partial, save: false) },
              close: {
                if partial.complete { finishDelivery(partial, savedOnly: true) }
                else { self.partial = nil; retryGuard = nil }
              })
          }
        } else if showQuick {
          ZStack {
            Color.ink.opacity(0.23).contentShape(Rectangle()).onTapGesture {
              if !saving && !quick.busy { showQuick = false }
            }
            QuickSaveCard(
              name: quick.needsReview ? nil : quick.folder?.name, remembered: quick.remembered, message: quickMessage,
              choose: chooseQuickFolder, forget: { configure(nil, remember: false) },
              close: { showQuick = false }, save: quickSave
            ).disabled(quick.busy || saving)
          }
        } else if preparingPreview {
          HStack {
            ProgressView().controlSize(.small)
            if submittingPreview {
              Text("正在交给“预览”…")
            } else {
              Text("正在生成合成副本…")
              Button("取消打开") { exportTask?.cancel() }.keyboardShortcut(.cancelAction)
            }
          }.padding().background(Color.cream, in: RoundedRectangle(cornerRadius: 16))
        } else if pinning {
          HStack {
            ProgressView().controlSize(.small)
            Button("取消贴图") { exportTask?.cancel() }.keyboardShortcut(.cancelAction)
          }.padding().background(Color.cream, in: RoundedRectangle(cornerRadius: 16))
        } else if reading.active {
          ZStack {
            Color.ink.opacity(0.23).contentShape(Rectangle()).onTapGesture { reading.clear() }
            EditorReadingView(session: reading)
          }
        }
      }
      .foregroundStyle(Color.ink).tint(.accentColor).buttonStyle(ClayButton())
      .environment(\.clayQuiet, reduce)
      #if PREVIEW_FIXTURES
        .onAppear {
          if CommandLine.arguments.contains("--editor-quick") { showQuick = true }
          if CommandLine.arguments.contains("--editor-redactions") { findRedactionAreas() }
          if let (point, _) = colorPreview { copyColor(point, in: CGSize(width: 1, height: 1)) }
        }
      #endif
      .task {
        guard !initialized else { return }
        initialized = true
        if pickColorOnOpen, collect == nil { picking = true }
        if saveOnOpen || copyAndSave {
          await Task.yield()
          guard !Task.isCancelled else { return }
          if copyAndSave { saveAndCopy(guarding: copyGuard) } else { saveAs() }
        }
      }
      .onChange(of: marks) { _, _ in
        #if PREVIEW_FIXTURES
          activity.appliedMasks = masks.count
        #endif
        redactions.cancel()
        if let selected, marks.indices.contains(selected),
          history.captionCovered(marks[selected], size: original)
        {
          self.selected = nil
          caption = ""
          typing = false
        }
        stopPicking()
        reading.clear()
      }
      .onChange(of: typing) { _, active in if active { stopPicking(); toolbarHidden = false } }
      .onReceive(
        NSWorkspace.shared.notificationCenter.publisher(
          for: NSWorkspace.screensDidSleepNotification)
      ) { _ in
        dismissReview()
        if preparingPreview && !submittingPreview { exportTask?.cancel() }
        stopPicking()
        reading.clear()
      }
      .onReceive(
        NSWorkspace.shared.notificationCenter.publisher(
          for: NSWorkspace.sessionDidResignActiveNotification)
      ) { _ in
        dismissReview()
        if preparingPreview && !submittingPreview { exportTask?.cancel() }
        stopPicking()
        reading.clear()
      }
      .onDisappear {
        dismissReview()
        exportTask?.cancel()
        reading.clear()
      }
  }
  private var extractButton: some View {
    Button("提取文字", systemImage: "text.viewfinder") {
      guard !reviewing, !showQuick, !drawing, !saving, let visible = crop.visible else { return }
      typing = false
      stopPicking()
      reading.begin(visible, marks: marks)
    }.keyboardShortcut(commands.shortcut("o"))
      .disabled(drawing).accessibilityLabel("提取文字").panelHint("提取图片中的文字（O）")
  }

  @ViewBuilder private var colorControls: some View {
    Button(picking ? "退出取色" : "取色") {
      guard !typing, !reading.active, !saving, !drawing,
        let (point, size) = pointer.location
      else { return }
      if point.x >= 0, point.y >= 0, point.x <= size.width, point.y <= size.height {
        copyColor(point, in: size)
      } else {
        picking.toggle()
        error = ""
        copiedColor = nil
      }
    }.keyboardShortcut(typing || reading.active ? nil : KeyboardShortcut("c", modifiers: []))
      .disabled(typing || drawing)
      .panelHint(picking ? "按 Esc 退出取色" : "指向图片按 C 复制色值。使用 sRGB，透明像素包含透明度")
    Menu {
      Picker("取色格式", selection: $format) {
        ForEach(EditorColor.Format.allCases, id: \.self) { Text($0.rawValue) }
      }.pickerStyle(.inline)
    } label: {
      Text(format.rawValue)
    }.clayMenu().fixedSize().accessibilityLabel("取色格式 " + format.rawValue)
    if let color = copiedColor {
      Circle().fill(
        Color(
          .sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255,
          blue: Double(color.blue) / 255, opacity: Double(color.alpha) / 255)
      )
      .frame(width: 15, height: 15).overlay(Circle().stroke(Color.ink.opacity(0.25)))
    }
  }

  @ViewBuilder private var saveButton: some View {
    let save = Button("保存…", systemImage: "square.and.arrow.down") {
      if collect == nil, NSEvent.modifierFlags.contains(.shift) { saveAndCopy() } else { saveAs() }
    }
    .keyboardShortcut(commands.shortcut("s", modifiers: .command))
    .accessibilityLabel("保存图片")
    .disabled(drawing)
    if collect != nil {
      save.panelHint("按 ⌘S 另存图片并继续编辑")
    } else {
      save.panelHint("保存图片（⌘S）。按住 ⇧ 点按或按 ⌘↩ 复制并保存 PNG")
        .contextMenu { Button("复制并保存 PNG") { saveAndCopy() } }
        .accessibilityAction(named: "复制并保存 PNG") { saveAndCopy() }
        .background {
          Button(action: { saveAndCopy() }) { Color.clear }
            .buttonStyle(.plain).keyboardShortcut(commands.shortcut(.return, modifiers: .command))
            .accessibilityHidden(true).allowsHitTesting(false)
        }
    }
  }

  private func openQuick(direct: Bool) {
    guard commands.acceptsTools, !quick.busy else { return }
    quickMessage = ""
    activity.progress = "正在读取保存位置…"
    exportTask = Task {
      do {
        try await quick.load()
        activity.progress = nil
        guard !Task.isCancelled else { return }
        if quick.needsReview {
          quickMessage = "上次未能更新位置，请重新选择文件夹后再保存。"
          showQuick = true
        } else if direct && quick.folder != nil { quickSave() } else { showQuick = true }
      } catch {
        activity.progress = nil
        quickMessage = "无法读取原保存位置。可重新选择文件夹，或返回编辑后点“保存…”"
        showQuick = true
      }
    }
  }

  private func chooseQuickFolder() {
    guard let (url, remember) = quick.pickDirectory() else { return }
    configure(url, remember: remember)
  }

  private func configure(_ url: URL?, remember: Bool) {
    guard !saving, !quick.busy else { return }
    activity.progress = "正在更新保存位置…"
    exportTask = Task {
      defer { activity.progress = nil }
      do {
        let choice = try await QuickDestination.makeChoice(url)
        try Task.checkCancellation()
        try await quick.set(choice, remember: remember)
        quickMessage = ""
      } catch {
        quickMessage = "未更改位置。请检查文件夹权限和可用空间，或返回编辑后另存。"
      }
    }
  }

  private func quickSave() {
    guard !quick.needsReview, !saving, !reading.active, !drawing, let location = quick.folder,
      let (source, isScroll) = activity.exportSource(crop),
      let stem = EditorFilename(pattern: filenameDefaults.string(forKey: EditorFilename.preferenceKey)
        ?? EditorFilename.standard).stem else { return }
    showQuick = false
    activity.progress = "正在保存 PNG…"
    quickWriting = true
    exportTask = Task {
      defer { activity.progress = nil; quickWriting = false }
      do {
        let style = canvasStyle
        let data = try await EditorExport.encode(source, marks: marks, style: style, options: ShelfImages(),
                                                 isScroll: isScroll, storage: .delivery)
        let file = try await writePNG(data, location.bookmark, stem)
        // Publication succeeded even if cancellation arrived on the way back.
        finishOutput(.saved, "已保存 " + file.lastPathComponent)
      } catch let failure as ScrollDelivery.Unreadable {
        if !Task.isCancelled { self.error = failure.localizedDescription }
      } catch {
        if ShotSaveDestination.offerRecovery(error) {
          self.error = error.localizedDescription
        } else if Task.isCancelled { self.error = "已取消快速保存" }
        else {
          quickMessage = "保存失败，请检查空间或重新选择文件夹。也可返回编辑后点“保存…”"
          showQuick = true
        }
      }
    }
  }

  private func saveAs() {
    guard !reviewing, !showQuick, !saving, !reading.active, !drawing else { return }
    let panel = EditorExportPanel()
    do {
      guard let destination = try panel.choose() else { return }
      export(.save(destination, panel.options))
    } catch {
      self.error = (error as? ShotSaveDestination.Failure)?.errorDescription ?? "请重新选择保存位置。"
    }
  }

  private func choosePNG() -> ShotDualDelivery.Save? {
    let panel = NSSavePanel()
    panel.level = .modalPanel
    panel.allowedContentTypes = [.png]
    panel.isExtensionHidden = false
    panel.message = "保存的 PNG 与复制的图片完全相同。"
    let pattern = filenameDefaults.string(forKey: EditorFilename.preferenceKey) ?? EditorFilename.standard
    panel.nameFieldStringValue = (EditorFilename(pattern: pattern).stem ?? "七巧截图") + ".png"
    guard panel.runModal() == .OK, let url = panel.url, EditorExport.accepts(url, format: .png) else { return nil }
    return ShotDualDelivery.saveToConfirmedURL(url)
  }

  private func saveAndCopy(guarding initial: ShotClipboard? = nil) {
    guard collect == nil, commands.acceptsTools, !quick.busy, let (source, isScroll) = activity.exportSource(crop)
    else { return }
    // Take the revision before any asynchronous work or file picker.
    let clipboard = initial ?? ShotClipboard(copyBoard())
    stopPicking()
    activity.progress = "正在复制并保存 PNG…"
    dualWriting = true
    exportTask = Task {
      defer { activity.progress = nil; dualWriting = false }
      try? await quick.load()
      guard !Task.isCancelled else { error = "已取消，未复制或保存"; return }
      let save: ShotDualDelivery.Save
      let pattern = filenameDefaults.string(forKey: EditorFilename.preferenceKey) ?? EditorFilename.standard
      if let location = quick.folder, !quick.needsReview, let stem = EditorFilename(pattern: pattern).stem {
        save = { data in try await writePNG(data, location.bookmark, stem) }
      } else if let selected = choosePNG() {
        save = selected
      } else {
        error = "已取消，未复制或保存"
        return
      }
      do {
        let png = try await EditorExport.encode(source, marks: marks, style: canvasStyle, options: ShelfImages(),
                                                isScroll: isScroll, storage: .delivery)
        let delivery = ShotDualDelivery(png: png)
        await delivery.deliver(save: save, clipboard: clipboard)
        if Task.isCancelled && delivery.file == nil && delivery.copy == nil && delivery.recoveryURL == nil {
          error = "已取消，未复制或保存"
        } else {
          review(delivery)
        }
      } catch let failure as ScrollDelivery.Unreadable {
        if !Task.isCancelled { self.error = failure.localizedDescription }
      } catch {
        self.error = Task.isCancelled ? "已取消，未复制或保存" : "图片合成失败，未复制或保存"
      }
    }
  }

  private func retry(_ delivery: ShotDualDelivery, save: Bool) {
    guard partial === delivery, !saving, !delivery.running else { return }
    activity.progress = save ? "正在保存 PNG…" : "正在复制图片…"
    dualWriting = save
    exportTask = Task {
      defer { activity.progress = nil; dualWriting = false }
      if save {
        guard delivery.file == nil, let writer = choosePNG() else { return }
        await delivery.deliver(save: writer, clipboard: nil)
      } else {
        // A second clipboard change since the review requires a fresh decision.
        await delivery.deliver(save: nil, clipboard: retryGuard)
      }
      review(delivery, savedOnly: save)
    }
  }

  private func review(_ delivery: ShotDualDelivery, savedOnly: Bool = false) {
    guard delivery.complete && delivery.recoveryURLs.isEmpty else {
      // Offer the retained file immediately. Keep the recovery controls
      // available through retries, until the user dismisses the review.
      if (savedOnly || partial == nil), let failure = delivery.saveFailure, failure.recoveryURL != nil {
        ShotSaveDestination.offerRecovery(failure)
      }
      if delivery.copy != .copied && (!savedOnly || partial == nil) {
        retryGuard = ShotClipboard(copyBoard())
      }
      partial = delivery
      return
    }
    finishDelivery(delivery, savedOnly: savedOnly)
  }

  private func finishDelivery(_ delivery: ShotDualDelivery, savedOnly: Bool) {
    partial = nil
    retryGuard = nil
    if !delivery.recoveryURLs.isEmpty {
      finishOutput(.saved, "复制和保存均已完成")
      return
    }
    // The user may have copied something else while resolving a save failure.
    // A file-only retry must never advertise the old PNG as ready to paste.
    if savedOnly {
      finishOutput(.saved, "已补存 PNG，剪贴板未再次写入")
      return
    }
    activity.copiedPNG = delivery.png
    defer { activity.copiedPNG = nil }
    finishOutput(.copied, "已复制并保存 " + (delivery.file?.lastPathComponent ?? "PNG"))
  }

  private func finishOutput(_ result: ShotCompletion, _ message: String) {
    if collect != nil { error = message + "，可继续收下本张" }
    else { done(result, message) }
  }

  private func openPreview() {
    guard commands.acceptsTools, let (source, isScroll) = activity.exportSource(crop) else { return }
    stopPicking()
    error = ""
    activity.progress = "正在生成预览…"
    preparingPreview = true
    exportTask = Task {
      defer {
        activity.progress = nil
        preparingPreview = false
        submittingPreview = false
      }
      do {
        try await EditorPreview.shared.show(source, marks: marks, style: canvasStyle, isScroll: isScroll) {
          submittingPreview = true
        }
        if !Task.isCancelled { error = "已交给预览，保留副本请另存" }
      } catch let failure as ScrollDelivery.Unreadable {
        if !Task.isCancelled { self.error = failure.localizedDescription }
      } catch {
        if !Task.isCancelled { self.error = "预览打开失败，可另存图片" }
      }
    }
  }

  // Each action has exactly one recipient. A pin cannot request a file
  // format, and a batch handoff has no authority to write the pasteboard.
  private enum Output {
    case pin
    case save(ShotSaveDestination, ShelfImages)
    case collect(@MainActor (Data) async throws -> Void)
    case copy(ShotClipboard, keepOpen: Bool)
  }

  private func copyOutput(keepOpen: Bool) {
    // Only the explicit fallback after a failed handoff may copy in a batch.
    guard collect == nil || (keepOpen && activity.collectionFailed) else { return }
    export(.copy(ShotClipboard(copyBoard()), keepOpen: keepOpen))
  }

  private func export(_ prepare: @autoclosure () -> Output) {
    // SwiftUI may still dispatch the previous default button before the overlay renders.
    guard !reviewing, !showQuick, !saving, !reading.active, !drawing else { return }
    guard let (source, isScroll) = activity.exportSource(crop)
    else { error = "选区无效，请调整边界后重试"; return }
    // A rejected shortcut must not even consult the pasteboard. Bind its
    // revision only after admission, still synchronously before encoding.
    let output = prepare()
    switch output {
    case .pin:
      pinning = true
      activity.progress = "正在贴图…"
    case .save(let destination, let options):
      guard EditorExport.accepts(destination.url, format: options.format) else {
        error = "后缀与格式不符，请使用 ." + options.format.suffix
        return
      }
      activity.progress = "正在保存图片…"
    case .collect: activity.progress = "正在收下本张…"
    case .copy: activity.progress = "正在复制图片…"
    }
    stopPicking()
    exportTask = Task {
      defer {
        activity.progress = nil
        pinning = false
      }
      do {
        let style = canvasStyle
        func delivery(_ options: ShelfImages = ShelfImages()) async throws -> Data {
          let data = try await EditorExport.encode(source, marks: marks, style: style, options: options,
                                                   isScroll: isScroll, storage: .delivery)
          try Task.checkCancellation()
          return data
        }
        switch output {
        case .pin:
          let item = try await PinImage.render(source, marks: marks, style: style, isScroll: isScroll)
          guard !Task.isCancelled else { return }
          guard pins.show(item) else {
            error = isScroll ? "贴图容量已满，请先关闭部分贴图或另存 PNG" : "贴图容量已满，请先关闭部分贴图"
            return
          }
          finishOutput(pins.pinCompletion, pins.pinMessage)
        case .save(let destination, let options):
          let data = try await delivery(options)
          try await destination.write(data)
          finishOutput(.saved, "已保存 " + options.format.rawValue)
        case .collect(let receive):
          let data = try await delivery()
          do {
            try await receive(data)
            activity.collectionFailed = false
            activity.progress = nil
            done(nil, "")
          } catch {
            activity.collectionFailed = true
            self.error = (error as? LocalizedError)?.errorDescription ?? "本张未收下，标注已保留，可重试或另存"
          }
        case .copy(let clipboard, let keepOpen):
          let data = try await delivery()
          switch clipboard.commit(data) {
          case .changed: error = "剪贴板已有新内容，未覆盖。可再次点复制图片"
          case .failed: error = "复制失败"
          case .copied:
            if keepOpen {
              error = collect == nil ? "已复制，继续编辑" : "已复制本张，尚未加入本批"
              return
            }
            activity.copiedPNG = data
            defer { activity.copiedPNG = nil }
            done(.copied, "已复制标注截图")
          }
        }
      } catch let failure as ScrollDelivery.Unreadable {
        if !Task.isCancelled { self.error = failure.localizedDescription }
      } catch where pinning && isScroll {
        if !Task.isCancelled { self.error = "长图未能贴图，已保留编辑内容，可裁切或另存 PNG" }
      } catch {
        ShotSaveDestination.offerRecovery(error)
        if !Task.isCancelled {
          self.error = (error as? ShotSaveDestination.Failure)?.errorDescription
            ?? "导出失败，请检查图片大小和存储空间"
        }
      }
    }
  }
  @concurrent static func write(_ data: Data, _ url: URL) async throws {
    // Callers with a path alone never have permission to replace existing data.
    try await ShotSaveDestination(url, replacingConfirmedFile: false).write(data)
  }

  private func findRedactionAreas() {
    guard commands.acceptsTools, let source = crop.visible else { return }
    error = ""
    redactions.begin(source, marks: marks) { error = $0 }
  }

  private var beautifyPopover: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Toggle("启用背景美化", isOn: $canvasStyle.enabled).font(.headline)
        Spacer()
        Button("还原原图") { canvasStyle = EditorCanvasStyle() }
          .disabled(!canvasStyle.enabled)
      }
      if canvasStyle.enabled {
        HStack {
          Text("渐变").frame(width: 40, alignment: .leading)
          Picker("渐变", selection: $canvasStyle.gradient) {
            ForEach(EditorCanvasStyle.GradientPreset.allCases, id: \.self) {
              Text($0.rawValue).tag($0)
            }
          }.labelsHidden()
        }
        HStack {
          Text("比例").frame(width: 40, alignment: .leading)
          Picker("比例", selection: $canvasStyle.aspect) {
            ForEach(EditorCanvasStyle.AspectPreset.allCases, id: \.self) {
              Text($0.rawValue).tag($0)
            }
          }.labelsHidden()
        }
        HStack {
          Text("留白").frame(width: 40, alignment: .leading)
          Picker("留白", selection: $canvasStyle.padding) {
            ForEach(EditorCanvasStyle.paddingOptions, id: \.self) {
              Text("\($0) px").tag($0)
            }
          }.labelsHidden()
        }
        HStack {
          Text("圆角").frame(width: 40, alignment: .leading)
          Picker("圆角", selection: $canvasStyle.cornerRadius) {
            ForEach(EditorCanvasStyle.radiusOptions, id: \.self) {
              Text("\(Int($0)) px").tag($0)
            }
          }.labelsHidden()
        }
        HStack {
          Text("阴影").frame(width: 40, alignment: .leading)
          Picker("阴影", selection: $canvasStyle.shadowRadius) {
            ForEach(EditorCanvasStyle.shadowOptions, id: \.self) {
              Text("\(Int($0))").tag($0)
            }
          }.labelsHidden()
        }
        Text("导出尺寸：\(Int(exportDimensions.width)) × \(Int(exportDimensions.height)) px")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .padding(14)
    .frame(width: 280)
  }

  private func rulerOverlay(_ m: EditorRulerMeasurement, in size: CGSize) -> some View {
    let start = CGPoint(x: m.startUnit.x * size.width, y: m.startUnit.y * size.height)
    let end = CGPoint(x: m.endUnit.x * size.width, y: m.endUnit.y * size.height)
    let mid = CGPoint(x: (start.x + end.x) / 2, y: max(18, (start.y + end.y) / 2 - 14))
    return ZStack {
      Path { p in
        p.move(to: start)
        p.addLine(to: end)
      }
      .stroke(Color.studioAccent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
      Text(m.label)
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Color.black.opacity(0.78), in: Capsule())
        .foregroundStyle(.white)
        .position(mid)
    }
  }
}
extension Model {
  /// A reselect deliberately hides its editor until the picker finishes.
  @discardableResult
  func revealEditor() -> Bool {
    guard let window = editing else { return false }
    guard !busy else { return true }
    let target = NSApp.modalWindow ?? window.attachedSheet ?? window
    if target.isMiniaturized { target.deminiaturize(nil) }
    if target === window, !window.styleMask.contains(.fullScreen),
       let frame = WorkspaceWindow.recoveredFrame(window.frame, visibleFrames: NSScreen.screens.map(\.visibleFrame)) {
      window.setFrame(frame, display: true)
    }
    target.orderFrontRegardless()
    target.makeKeyAndOrderFront(nil)
    return true
  }

  func edit(_ image: CGImage, area: ShotArea? = nil, options: ShotOptions = ShotOptions(),
            history initialHistory: MarkHistory = MarkHistory(), tool: Ink? = nil, save: Bool = false, pickColor: Bool = false,
            copyAndSave: Bool = false, copyGuard: ShotClipboard? = nil,
            collect: (@MainActor (Data) async throws -> Void)? = nil, isScroll: Bool = false,
            scrollPreview: CGImage? = nil) {
    guard !revealEditor() else { return }
    let window = EditorWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
      styleMask: [.titled, .resizable, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
    window.level = .floating
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    window.hidesOnDeactivate = false
    window.becomesKeyOnlyIfNeeded = false
    window.title = collect == nil ? "截图标注" : "连续截图"
    window.isReleasedWhenClosed = false
    let reading = EditorReading()
    if isScroll {
      window.activity.scrollSource = image
      window.activity.scrollPreview = scrollPreview
    }
    let selection = EditorSelection(
      area: area, shadow: options.shadow,
      request: { [weak self, weak window] previous, reply in
        guard let self, let window else { reply(.failure(CancellationError())); return }
        self.recapture(window: window, area: previous, options: options, completion: reply)
      },
      accepted: { [weak self] in self?.lastShot = $0 })
    window.contentView = NSHostingView(
      rootView: Editor(image: image, pins: pins, reading: reading, quick: quickDestination,
        activity: window.activity, selection: selection, history: initialHistory,
        saveOnOpen: save, pickColorOnOpen: pickColor, copyAndSave: copyAndSave, copyGuard: copyGuard,
        collect: collect, tool: tool ?? .redact) {
        [weak self, weak window] result, note in
        guard let self, let window, self.editing === window else { return }
        if result == nil { window.close() } else { window.finish() }
        if result == .copied, let png = window.activity.copiedPNG {
          self.shotResult.copied(note, png: png, model: self, isScroll: isScroll)
        } else if !note.isEmpty { self.shotNotice(note) }
        if let result { Task { await self.shotFeedback.completed(result) } }
      })
    let screen = area.flatMap { selection in
      NSScreen.screens.first { ShotDisplay.read($0)?.id == selection.display.id }
    } ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    if let bounds = screen?.visibleFrame {
      let size = window.frameRect(forContentRect: CGRect(x: 0, y: 0, width: 900, height: 620)).size
      let width = min(size.width, bounds.width), height = min(size.height, bounds.height)
      window.setFrame(CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                             width: width, height: height), display: false)
    }
    window.delegate = editorDelegate
    editorDelegate.onClose = { [weak self, weak window] in
      if let window { self?.cancelRecapture(window: window) }
      reading.clear()
      self?.editing = nil
    }
    editing = window
    // Like the selection overlay, take keyboard focus without requiring the
    // menu bar app to win an activation request against the foreground app.
    window.orderFrontRegardless()
    window.makeKeyAndOrderFront(nil)
    // A Space transition can swallow the first presentation. Never revive
    // a closed draft or pull the editor over a picker or save dialog.
    Task { @MainActor [weak self, weak window] in
      try? await Task.sleep(for: .milliseconds(160))
      guard let self, let window, self.editing === window, !self.busy,
            !window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
            NSApp.modalWindow == nil, !PreviewDisplays.pausedNow else { return }
      self.revealEditor()
    }
  }
}
@MainActor final class EditorDelegate: NSObject, NSWindowDelegate {
  var onClose: (() -> Void)?
  func windowWillClose(_ notification: Notification) {
    let completion = onClose
    onClose = nil
    completion?()
    // A closed NSPanel can outlive the edit. Drop its image and undo history.
    (notification.object as? EditorWindow)?.contentView = nil
  }
}

private struct EditorActionLabel: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 4) { configuration.icon; configuration.title }.fixedSize()
      configuration.icon
    }
  }
}

private extension View {
  // Keep the canvas geometry unchanged while the user is holding Space.
  func editorChrome(hidden: Bool) -> some View {
    opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden).disabled(hidden)
  }
}
