import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class EditorActivity {
  var progress: String?
  @ObservationIgnored var copiedPNG: Data?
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
  private var reviewing: Bool { choosing || pending != nil || incompatible != nil }
  private var frame: EditorFrame {
    EditorFrame(image: image, area: revised ? currentArea : selection?.area,
                shadow: revised ? currentShadow : selection?.shadow ?? false,
                history: history, caption: caption, selected: selected)
  }

  private func applyFrame(_ value: EditorFrame, restoring: Bool = false) {
    backup = restoring ? nil : frame
    stopPicking()
    typing = false
    reading.clear()
    mosaic = nil
    previewMasks = []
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
  @State var tool = Ink.redact
  @State private var initialized = false
  let done: (ShotCompletion?, String) -> Void
  private var marks: [Mark] { history.marks }
  @State private var selecting = false
  @State private var resizeHandle: Int?
  @State private var selected: Int?
  @State private var canvasStyle = EditorCanvasStyle()
  @State private var showBeautify = false
  @State private var measuring = false
  @State private var ruler: EditorRulerMeasurement?
  @State private var redactionSuggestions: [RedactionSuggestion] = []
  @State private var findingRedactions = false
  @State private var showSuggestions = false
  private var original: CGSize { CGSize(width: image.width, height: image.height) }
  private var exportDimensions: CGSize { canvasStyle.outputSize(for: original) }
  private func modify(_ edit: (inout Mark) -> Void) {
    guard let selected, marks.indices.contains(selected) else { return }
    history.change { edit(&$0[selected]) }
  }
  @ViewBuilder private var inspector: some View {
    if let selected, marks.indices.contains(selected) {
      let mark = marks[selected]
      Text(mark.ink.rawValue).bold()
      if history.captionCovered(live ?? mark, size: original) {
        Text("文字与遮挡重叠，已隐藏内容")
      } else if mark.ink == .mosaic {
        Text("马赛克不适合隐藏敏感信息")
      } else {
        MarkStyleControls(
          ink: mark.ink,
          style: Binding(get: { mark.style }, set: { value in modify { $0.style = value } }),
          commands: commands, editing: true)
        if mark.ink == .label {
          TextField("修改文字", text: $caption).focused($typing).onSubmit { applyCaption() }
          Button("更新") { applyCaption() }
        }
        if mark.ink == .redact { Text("移动或删除遮挡后，原文将重新可见") }
      }
      Button("删除", role: .destructive) {
        guard live == nil, marks.indices.contains(selected) else { return }
        self.selected = nil
        typing = false
        caption = ""
        history.change { $0.remove(at: selected) }
      }.keyboardShortcut(commands.shortcut(.delete)).panelHint("删除选中的标注 · Delete")
    } else {
      Text("点击标注选中，拖动调整位置。空心图形请点边线。")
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
  @State private var live: Mark?
  @State private var exportTask: Task<Void, Never>?
  private var saving: Bool { activity.progress != nil }
  @State private var pinning = false
  @State private var preparingPreview = false
  @State private var submittingPreview = false

  @State private var mosaic: CGImage?
  @State private var previewMasks: [Mark] = []
  private var masks: [Mark] { marks.filter { $0.ink == .redact } }
  private struct MosaicKey: Equatable { let image: ObjectIdentifier; let masks: [Mark]? }
  private var previewKey: [Mark]? {
    tool == .mosaic || marks.contains { $0.ink == .mosaic } ? masks : nil
  }
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var error = ""
  @State private var pointer = EditorPointer()
  @State private var picking = false
  @State private var format = EditorColor.Format.hex
  @State private var copiedColor: EditorColor?

  private func copyColor(_ point: CGPoint, in size: CGSize) {
    guard !reading.active, !saving, live == nil, !typing else { return }
    picking = false
    copiedColor = nil
    guard
      let color = EditorColor.sample(
        image, at: point, in: size, marks: marks, mosaic: mosaic, previewMasks: previewMasks)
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
      typing: typing, dragging: live != nil, picking: picking, busy: saving || reading.active || reviewing || showQuick)
  }

  private func chooseTool(_ ink: Ink?) {
    guard live == nil else { return }
    if selecting || (tool == .label && ink != .label) { caption = "" }
    selected = nil
    typing = false
    stopPicking()
    error = ""
    selecting = ink == nil
    if let ink {
      tool = ink
      if ink == .label { typing = true }
    }
  }

  private func navigateHistory(redo: Bool) {
    guard commands.acceptsTools else { return }
    selected = nil
    caption = ""
    stopPicking()
    let previous = masks
    if redo { history.redo() } else { history.undo() }
    let next = masks
    error = previous != next && !previous.isEmpty ? "遮挡已变化，请检查敏感内容" : ""
  }

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    VStack(spacing: 14) {
      HStack {
        EditorToolStrip(commands: commands, active: selecting ? nil : tool, choose: chooseTool)
        Button("撤销", systemImage: "arrow.uturn.backward") { navigateHistory(redo: false) }
          .disabled(!history.canUndo || !commands.acceptsTools)
          .keyboardShortcut(commands.shortcut("z", modifiers: .command))
          .panelHint("撤销上一步标注 · ⌘Z")
        Button("重做", systemImage: "arrow.uturn.forward") { navigateHistory(redo: true) }
          .disabled(!history.canRedo || !commands.acceptsTools)
          .keyboardShortcut(commands.shortcut("z", modifiers: [.command, .shift]))
          .panelHint("重做上一步标注 · ⇧⌘Z")
        Divider().frame(height: 18)
        Button(findingRedactions ? "查找中…" : "查找遮挡", systemImage: "eye.slash.circle") {
          findRedactionAreas()
        }
        .disabled(findingRedactions || !commands.acceptsTools)
        .panelHint("主动识别图中手机号、邮箱、密钥等可遮挡区域，确认后再应用")
        .popover(isPresented: $showSuggestions) {
          redactionSuggestionPopover
        }
        Button("美化", systemImage: "sparkles.rectangle.stack") {
          showBeautify.toggle()
        }
        .buttonStyle(ClayButton(primary: canvasStyle.enabled))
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
        .buttonStyle(ClayButton(primary: measuring))
        .disabled(!commands.acceptsTools)
        .panelHint("按原图像素测距，导出时不包含标尺线")
      }
      HStack {
        if selection != nil {
          Button("重选区域", systemImage: "crop", action: reselect)
            .keyboardShortcut(commands.shortcut("r", modifiers: [.command, .shift]))
            .disabled(!commands.acceptsTools)
            .panelHint("重新框选屏幕区域，确认后替换 · ⇧⌘R")
          if let backup {
            Button("返回上一稿", systemImage: "clock.arrow.circlepath") { applyFrame(backup, restoring: true) }
              .disabled(!commands.acceptsTools)
              .panelHint("恢复上次重选前的图片和标注，放弃本稿修改")
          }
        }
        if selecting {
          inspector
        } else if tool == .mosaic {
          Label("拖动添加马赛克。保护敏感信息请用实色遮挡", systemImage: "square.grid.3x3.fill")
        } else {
          MarkStyleControls(ink: tool, style: defaultStyle, commands: commands, editing: false)
          if tool == .label {
            TextField("输入文字后，点击图片放置", text: $caption).focused($typing).onSubmit { typing = false }
              .frame(maxWidth: 300)
          } else if tool == .number {
            Text("点击放置编号 " + Mark.nextNumber(marks))
          } else if marks.isEmpty && tool != .highlight {
            Text("在图上拖动绘制" + tool.rawValue).foregroundStyle(.secondary)
          } else if tool == .highlight {
            Text("隐藏敏感信息请用实色遮挡")
          }
        }
        Spacer()
      }.frame(height: 26).onChange(of: tool) { _, tool in
        typing = tool == .label
        error = ""
      }
      Color.clear.aspectRatio(original.width / original.height, contentMode: .fit)
        .background { EditorBackdrop(image: image).allowsHitTesting(false) }
        .task(id: MosaicKey(image: ObjectIdentifier(image), masks: previewKey)) {
        guard let key = previewKey else {
          mosaic = nil
          return
        }
        let next = await Flatten.preview(image, masks: key)
        guard !Task.isCancelled else { return }
        previewMasks = key
        mosaic = next
      }.overlay {
        GeometryReader { geo in
          Color.clear.overlay {
            EditorPointerSurface(pointer: pointer, original: original, marks: marks,
              live: live, selected: selected, mosaic: mosaic, previewMasks: previewMasks)
              .allowsHitTesting(false)
            if let ruler {
              rulerOverlay(ruler, in: geo.size)
                .allowsHitTesting(false)
            }
          }.contentShape(Rectangle()).gesture(
            DragGesture(minimumDistance: 0).onChanged { v in
              guard !picking else { return }
              if measuring {
                let start = Mark.unitPoint(v.startLocation, in: geo.size)
                let end = Mark.unitPoint(v.location, in: geo.size)
                ruler = EditorRulerMeasurement(startUnit: start, endUnit: end, imageSize: original)
                return
              }
              if copiedColor != nil { stopPicking() }
              if selecting {
                let scale = original.width / geo.size.width
                if live == nil {
                  let point = CGPoint(x: v.startLocation.x * scale, y: v.startLocation.y * scale)
                  resizeHandle = selected.flatMap { marks[$0].handle(at: point, size: original, radius: 8 * scale) }
                  if resizeHandle == nil {
                    selected = history.selection(at: point, size: original, tolerance: 5 * scale)
                  }
                  caption = selected.map { marks[$0].caption } ?? ""
                  typing = false
                }
                if let selected {
                  live = marks[selected].adjusted(
                    CGSize(
                      width: v.translation.width * scale, height: v.translation.height * scale),
                    size: original, handle: resizeHandle)
                }
                return
              }
              if live == nil {
                let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
                if tool == .label && text.isEmpty {
                  error = "请先输入文字，再点击图片"
                  return
                }
                typing = false
                error = ""
                var mark = Mark(
                  ink: tool, points: [Mark.unitPoint(v.startLocation, in: geo.size)],
                  caption: tool == .number ? Mark.nextNumber(marks) : (tool == .label ? text : ""))
                mark.style = defaultStyle.wrappedValue
                mark.strokeReference = max(Mark.baseThickness(original), min(7, 3 * original.width / geo.size.width))
                live = mark
              }
              live?.extendStroke(to: v.location, in: geo.size)
            }.onEnded { gesture in
              if picking {
                copyColor(gesture.location, in: geo.size)
                return
              }
              if measuring {
                let start = Mark.unitPoint(gesture.startLocation, in: geo.size)
                let end = Mark.unitPoint(gesture.location, in: geo.size)
                ruler = EditorRulerMeasurement(startUnit: start, endUnit: end, imageSize: original)
                return
              }
              if var stroke = live {
                if selecting, let selected, marks.indices.contains(selected) {
                  let scale = original.width / geo.size.width
                  let delta = gesture.translation
                  stroke = marks[selected].adjusted(CGSize(width: delta.width * scale, height: delta.height * scale), size: original, handle: resizeHandle)
                  modify { $0 = stroke }
                } else if !selecting {
                  stroke.extendStroke(to: gesture.location, in: geo.size)
                  if stroke.ink == .label || stroke.ink == .number || stroke.points.count > 1 {
                    history.change { $0.append(stroke) }
                  }
                }
              }
              live = nil
            })
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity).bed(15)
      HStack {
        Button(picking ? "退出取色" : "C 取色") {
          guard !typing, !reading.active, !saving, live == nil,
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
          .disabled(typing || live != nil)
          .panelHint("指向图片按 C，或点此后点击图片。按 sRGB 复制，透明像素包含透明度")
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
        Text(
          picking ? "点击图片复制颜色，Esc 退出"
            : measuring ? (ruler?.label ?? "拖动两点按原图像素测距")
            : (error.isEmpty ? "\(Int(exportDimensions.width)) × \(Int(exportDimensions.height))" : error)
        )
        .font(.caption).lineLimit(2).help(error)
        Spacer()
        Button("取消") {
          guard !reviewing, !showQuick, !saving else { return }
          if picking { stopPicking() } else { done(nil, "") }
        }.keyboardShortcut(
          typing || live != nil ? nil : .cancelAction)
        Button("提取文字", systemImage: "text.viewfinder") {
          guard !reviewing, !showQuick, live == nil, !saving else { return }
          typing = false
          stopPicking()
          reading.begin(image, marks: marks)
        }.keyboardShortcut(commands.shortcut("o"))
          .disabled(live != nil).panelHint("识别当前画面上的文字 · O")
        Button("置顶贴图", systemImage: "pin") { export(nil, pin: true) }
          .keyboardShortcut(commands.shortcut("t"))
          .disabled(live != nil)
          .panelHint("将合成图片置顶 · T 或 ⌘P")
          .background {
            // Keep the original command shortcut available alongside the single-key action.
            Button(action: { export(nil, pin: true) }) { Color.clear }
              .buttonStyle(.plain).keyboardShortcut("p").accessibilityHidden(true)
              .allowsHitTesting(false)
          }
        Button("预览", systemImage: "eye") { openPreview() }
          .keyboardShortcut(commands.shortcut("p", modifiers: [.command, .shift]))
          .disabled(live != nil || typing || picking)
          .panelHint("用“预览”打开只读合成 PNG · ⇧⌘P。临时副本将在 10 分钟后或应用退出时清理，需要保留请另存。")
        Button("保存…", systemImage: "square.and.arrow.down") { saveAs() }.keyboardShortcut("s").disabled(live != nil).panelHint("另存 PNG、JPEG 或 HEIC · ⌘S")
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
          .accessibilityLabel("快速保存 PNG").panelHint("快速保存 PNG · ⇧⌘S · ⌥ 点击更改文件夹")
          .accessibilityAction(named: "快速保存设置") { openQuick(direct: false) }
          .contextMenu { Button("快速保存设置…") { openQuick(direct: false) } }
        Button("复制图片", systemImage: "doc.on.doc") { export(nil) }.buttonStyle(ClayButton(primary: true)).keyboardShortcut(
          commands.acceptsTools ? .defaultAction : nil)
      }.labelStyle(EditorActionLabel())
    }.padding().disabled(saving || reading.active || showQuick || reviewing)
      .accessibilityHidden(reading.active || showQuick || reviewing)
      .frame(minWidth: 740, minHeight: 360)
      .background(Color.cream)
      .overlay {
        if let pending {
          SelectionReview(frame: pending, cancel: dismissReview, accept: { applyFrame(pending) })
        } else if let incompatible {
          VStack(spacing: 14) {
            Text("标注无法完整移到新选区").font(.headline)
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
          }.padding().background(Color.cream, in: RoundedRectangle(cornerRadius: 16))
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
          if let (point, _) = colorPreview { copyColor(point, in: CGSize(width: 1, height: 1)) }
        }
      #endif
      .task {
        guard !initialized else { return }
        initialized = true
        if pickColorOnOpen { picking = true }
        if saveOnOpen {
          await Task.yield()
          if !Task.isCancelled { saveAs() }
        }
      }
      .onChange(of: marks) { _, _ in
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
      .onChange(of: typing) { _, active in if active { stopPicking() } }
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
        if moveTask != nil { dismissReview() }
        exportTask?.cancel()
        reading.clear()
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
    guard !quick.needsReview, !saving, !reading.active, live == nil, let location = quick.folder,
      let stem = EditorFilename(pattern: filenameDefaults.string(forKey: EditorFilename.preferenceKey)
        ?? EditorFilename.standard).stem else { return }
    showQuick = false
    activity.progress = "正在保存 PNG…"
    quickWriting = true
    exportTask = Task {
      defer { activity.progress = nil; quickWriting = false }
      do {
        let style = canvasStyle
        let data = try await EditorExport.encode(image, marks: marks, style: style, options: ShelfImages())
        let file = try await writePNG(data, location.bookmark, stem)
        // Publication succeeded even if cancellation arrived on the way back.
        done(.saved, "已保存 " + file.lastPathComponent)
      } catch {
        if Task.isCancelled { self.error = "已取消快速保存" }
        else {
          quickMessage = "保存失败，请检查空间或重新选择文件夹。也可返回编辑后点“保存…”"
          showQuick = true
        }
      }
    }
  }

  private func saveAs() {
    guard !reviewing, !showQuick, !saving, !reading.active, live == nil else { return }
    let panel = EditorExportPanel()
    guard let url = panel.choose() else { return }
    export(url, options: panel.options)
  }

  private func openPreview() {
    guard commands.acceptsTools else { return }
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
        try await EditorPreview.shared.show(image, marks: marks) { submittingPreview = true }
        if !Task.isCancelled { error = "已交给预览，保留副本请另存" }
      } catch {
        if !Task.isCancelled { self.error = "预览打开失败，可另存图片" }
      }
    }
  }

  func export(_ url: URL?, pin: Bool = false, options: ShelfImages = ShelfImages()) {
    // SwiftUI may still dispatch the previous default button before the overlay renders.
    guard !reviewing, !showQuick, !saving, !reading.active, live == nil else { return }
    if let url, !EditorExport.accepts(url, format: options.format) {
      error = "后缀与格式不符，请使用 ." + options.format.suffix
      return
    }
    stopPicking()
    activity.progress = pin ? "正在贴图…" : url == nil ? "正在复制图片…" : "正在保存图片…"
    pinning = pin
    let clipboard = !pin && url == nil ? ShotClipboard(copyBoard()) : nil
    exportTask = Task {
      defer {
        activity.progress = nil
        pinning = false
      }
      do {
        let style = canvasStyle
        let data = try await EditorExport.encode(image, marks: marks, style: style, options: options)
        guard !Task.isCancelled else { return }
        if pin {
          let item = try await PinImage.make(data)
          guard !Task.isCancelled else { return }
          guard pins.show(item) else {
            error = "贴图容量已满，请先关闭部分贴图"
            return
          }
          done(.pinned, "已置顶贴图")
        } else if let url {
          try await Self.write(data, url)
          done(.saved, "已保存 " + options.format.rawValue)
        } else if let clipboard {
          switch clipboard.commit(data) {
          case .changed: error = "剪贴板已有新内容，未覆盖。可再次点复制图片"
          case .failed: error = "复制失败"
          case .copied:
            activity.copiedPNG = data
            defer { activity.copiedPNG = nil }
            done(.copied, "已复制标注截图")
          }
        }
      } catch {
        if !Task.isCancelled { self.error = "导出失败，请检查图片大小和存储空间" }
      }
    }
  }
  @concurrent static func write(_ data: Data, _ url: URL) async throws {
    try Task.checkCancellation()
    try data.write(to: url, options: .atomic)
  }

  private func findRedactionAreas() {
    guard !findingRedactions else { return }
    findingRedactions = true
    error = ""
    let snapshot = image
    Task {
      defer { findingRedactions = false }
      do {
        let found = try await EditorRedactionFinder.find(in: snapshot)
        redactionSuggestions = found
        if found.isEmpty {
          error = "未发现常见的可遮挡区域，可手动使用实色遮挡"
        } else {
          showSuggestions = true
        }
      } catch {
        self.error = "未能识别可遮挡区域，可手动使用实色遮挡"
      }
    }
  }

  private var redactionSuggestionPopover: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("可遮挡区域建议（\(redactionSuggestions.count) 处）").font(.headline)
        Spacer()
        Button("关闭") { showSuggestions = false }
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          ForEach($redactionSuggestions) { $item in
            Toggle(isOn: $item.selected) {
              Text("\(item.category.rawValue) · (\(Int(item.unitRect.minX * original.width)), \(Int(item.unitRect.minY * original.height)))")
            }
          }
        }
      }.frame(maxHeight: 180)
      HStack {
        Button("清空建议") {
          redactionSuggestions.removeAll()
          showSuggestions = false
        }
        Spacer()
        Button("应用所选遮挡") {
          let chosen = redactionSuggestions.filter(\.selected).map { $0.asMark() }
          if !chosen.isEmpty {
            history.change { $0.append(contentsOf: chosen) }
            error = "已添加 \(chosen.count) 处实色遮挡，可 ⌘Z 撤销"
          }
          showSuggestions = false
        }
        .buttonStyle(ClayButton(primary: true))
        .disabled(!redactionSuggestions.contains(where: \.selected))
      }
    }
    .padding(14)
    .frame(width: 300)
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
        .font(.system(size: 11, weight: .semibold, design: .monospaced))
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
            marks: [Mark] = [], tool: Ink? = nil, save: Bool = false, pickColor: Bool = false) {
    guard !revealEditor() else { return }
    let window = EditorWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
      styleMask: [.titled, .resizable, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
    window.level = .floating
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    window.hidesOnDeactivate = false
    window.becomesKeyOnlyIfNeeded = false
    window.title = "七巧 · 截图标注"
    window.isReleasedWhenClosed = false
    let reading = EditorReading()
    let selection = EditorSelection(
      area: area, shadow: options.shadow,
      request: { [weak self, weak window] previous, reply in
        guard let self, let window else { reply(.failure(CancellationError())); return }
        self.recapture(window: window, area: previous, options: options, completion: reply)
      },
      accepted: { [weak self] in self?.lastShot = $0 })
    var initialHistory = MarkHistory()
    for mark in marks { initialHistory.change { $0.append(mark) } }
    window.contentView = NSHostingView(
      rootView: Editor(image: image, pins: pins, reading: reading, quick: quickDestination,
        activity: window.activity, selection: selection, history: initialHistory, saveOnOpen: save, pickColorOnOpen: pickColor, tool: tool ?? .redact) {
        [weak self, weak window] result, note in
        guard let self, let window, self.editing === window else { return }
        if result == nil { window.close() } else { window.finish() }
        if result == .copied, let png = window.activity.copiedPNG {
          self.shotResult.copied(note, png: png, model: self)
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
