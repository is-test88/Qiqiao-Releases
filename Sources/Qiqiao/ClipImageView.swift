import SwiftUI
import UniformTypeIdentifiers

struct ImageEdits: Equatable {
  struct Step: Equatable {
    var transform = ClipImage.Transform()
    var cutout = false
  }
  private(set) var current = Step()
  private var undoSteps = [Step]()
  private var redoSteps = [Step]()
  var canUndo: Bool { !undoSteps.isEmpty }
  var canRedo: Bool { !redoSteps.isEmpty }
  mutating func change(_ apply: (inout Step) -> Void) {
    let previous = current
    apply(&current)
    guard previous != current else { return }
    undoSteps.append(previous)
    if undoSteps.count > 100 { undoSteps.removeFirst() }
    redoSteps.removeAll()
  }
  mutating func undo() {
    guard let step = undoSteps.popLast() else { return }
    redoSteps.append(current)
    current = step
  }
  mutating func redo() {
    guard let step = redoSteps.popLast() else { return }
    undoSteps.append(current)
    current = step
  }
}

struct ClipImageView: View {
  let model: Model
  let item: Clip
  let close: () -> Void
  @Binding var edits: ImageEdits
  @State private var proposed = ImageEdits()
  @State private var original: CGImage?
  @State private var foreground: CGImage?
  @State private var preview: CGImage?
  @State private var output: Clip?
  @State private var issue: String?
  @State private var working = true
  @State private var revision = 0

  private func edit(_ action: (inout ImageEdits) -> Void) {
    guard !working else { return }
    proposed = edits
    action(&proposed)
    issue = nil
    working = true
    revision &+= 1
  }

  private func render(_ request: Int) async {
    let next = request == 0 ? edits : proposed
    do {
      let source: CGImage
      if let original {
        source = original
      } else {
        source = try await ClipImage.render(item, transform: .init())
      }
      try Task.checkCancellation()
      let base: CGImage
      if next.current.cutout {
        if let foreground {
          base = foreground
        } else {
          base = try await ClipForeground.removeBackground(source)
        }
      } else {
        base = source
      }
      try Task.checkCancellation()
      let image =
        next.current.transform == .init()
        ? base : try await ClipImage.render(base, transform: next.current.transform)
      let copy = try await ClipImage.output(image)
      guard !Task.isCancelled, request == revision else { return }
      // Commit history only when both the preview and its PNG are available.
      original = source
      if next.current.cutout { foreground = base }
      preview = image
      output = copy
      edits = next
    } catch {
      guard !Task.isCancelled, request == revision else { return }
      issue = (error as? ClipImage.Failure)?.message ?? error.localizedDescription
    }
    working = false
  }

  private func save(_ copy: Clip) {
    guard let png = copy.parts.first?[NSPasteboard.PasteboardType.png.rawValue] else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.allowsOtherFileTypes = false
    panel.nameFieldStringValue = "七巧图片.png"
    panel.level = .floating
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard EditorExport.accepts(url, format: .png), let destination = try? ShotSaveDestination(url)
    else { model.say("无法保存，请重新选择 PNG 文件位置"); return }
    Task {
      do {
        try await destination.write(png)
        model.say("已保存 PNG")
      } catch {
        if !ShotSaveDestination.offerRecovery(error) { model.say("保存失败，请检查目标文件夹并重试") }
      }
    }
  }

  var body: some View {
    HStack(spacing: 14) {
      ZStack {
        if let preview {
          Image(decorative: preview, scale: 1).resizable().scaledToFit()
            .background {
              TransparencyTiles(minimumSide: 10).fill(.white.opacity(0.55)).clipped()
            }
        } else if !working {
          Image(systemName: "photo.badge.exclamationmark").font(.largeTitle)
        }
        if working {
          ProgressView(proposed.current.cutout && foreground == nil ? "正在本机去背景" : "正在处理图片")
            .controlSize(.small).padding(10).background(
              Color.cream, in: RoundedRectangle(cornerRadius: 12))
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(7).bed(16)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(preview.map { "图片预览，宽\($0.width)高\($0.height)像素" } ?? "图片预览")
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Text("编辑图片副本").font(.headline)
          Spacer()
          if let preview {
            Text("\(preview.width) × \(preview.height)").monospacedDigit().foregroundStyle(
              .secondary)
          }
        }
        HStack {
          Button("左转") { edit { $0.change { $0.transform.apply(.left) } } }
          Button("右转") { edit { $0.change { $0.transform.apply(.right) } } }
          Button("水平翻转") { edit { $0.change { $0.transform.apply(.horizontal) } } }
          Button("垂直翻转") { edit { $0.change { $0.transform.apply(.vertical) } } }
        }.disabled(working || preview == nil)
        HStack {
          Button(edits.current.cutout ? "还原背景" : "移除背景") {
            edit { $0.change { $0.cutout.toggle() } }
          }
          .disabled(preview == nil)
          Button("撤销") { edit { $0.undo() } }.disabled(!edits.canUndo).keyboardShortcut("z")
          Button("重做") { edit { $0.redo() } }.disabled(!edits.canRedo).keyboardShortcut(
            "z", modifiers: [.command, .shift])
          Button("重置") { edit { $0.change { $0 = .init() } } }.disabled(edits.current == .init())
        }.disabled(working)
        if let issue {
          Text(issue).font(.caption).foregroundStyle(.red)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        HStack {
          Button("取消", action: close)
          Spacer()
          Button("另存 PNG…") { if let output { save(output) } }.disabled(working || output == nil)
            .help("保存图片副本，原记录和收藏不变")
          Button("复制图片") { if let output, model.copyOriginal(output) { close() } }
            .buttonStyle(ClayButton(primary: true)).keyboardShortcut(.return, modifiers: .command)
            .disabled(working || output == nil)
            .help("复制图片副本，原记录和收藏不变。⌘↩")
            .accessibilityHint("原记录和收藏不变")
        }
      }.frame(width: 365)
    }.padding(.horizontal, 5).task(id: revision) { [revision] in await render(revision) }
  }
}
