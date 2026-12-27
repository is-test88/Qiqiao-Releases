import SwiftUI

struct EditorFrame {
  let image: CGImage
  let area: ShotArea?
  let shadow: Bool
  let history: MarkHistory
  let caption: String
  let selected: Int?

  private var size: CGSize { CGSize(width: image.width, height: image.height) }

  @concurrent func replacing(with next: CGImage, on target: ShotArea, shadow: Bool) async throws -> EditorFrame {
    try Task.checkCancellation()
    var moved = MarkHistory()
    if history.canUndo || history.canRedo || !history.marks.isEmpty {
      // A new screen grab may have different pixels. Never reinterpret a crop
      // (including one on the redo stack) on a different underlying image.
      guard let area, !history.hasCropHistory else { throw ShotMigration.Failure.displayChanged }
      let migration = try ShotMigration(from: area, to: target, oldShadow: self.shadow, newShadow: shadow)
      guard size == migration.sourceSize,
        CGSize(width: next.width, height: next.height) == migration.targetSize
      else { throw ShotMigration.Failure.invalidGeometry }
      moved = try migration.migrate(history)
    }
    try Task.checkCancellation()
    return EditorFrame(image: next, area: target, shadow: shadow, history: moved,
                       caption: caption, selected: selected)
  }
}

struct EditorSelection {
  typealias Reply = @MainActor (Result<(CGImage, ShotArea), Error>) -> Void
  let area: ShotArea?
  let shadow: Bool
  let request: @MainActor (ShotArea?, @escaping Reply) -> Void
  let accepted: @MainActor (ShotArea?) -> Void
}

struct SelectionReview: View {
  let frame: EditorFrame
  let cancel: () -> Void
  let accept: () -> Void
  @State private var preview: CGImage?
  @State private var failed = false

  var body: some View {
    VStack(spacing: 14) {
      Text("检查新选区").font(.headline)
      if let preview {
        Image(decorative: preview, scale: 1).resizable().scaledToFit()
          .frame(maxWidth: .infinity, maxHeight: .infinity).bed(15)
      } else if failed {
        Text("预览生成失败，原稿已保留。").frame(maxHeight: .infinity)
      } else {
        ProgressView("正在合成标注…").frame(maxHeight: .infinity)
      }
      HStack {
        Text(frame.history.marks.isEmpty ? "确认后仍可返回上一稿。" : "画面可能已变化，请核对标注和遮挡位置。")
          .font(.callout)
        Spacer()
        Button("返回原稿", action: cancel).keyboardShortcut(.cancelAction)
        Button("使用新选区", action: accept).buttonStyle(ClayButton(primary: true))
          .disabled(preview == nil)
      }
    }.padding().background(Color.cream)
      .task {
        let result = await Self.composite(frame)
        guard !Task.isCancelled else { return }
        preview = result
        failed = result == nil
      }
  }

  @concurrent static func composite(_ frame: EditorFrame) async -> CGImage? {
    guard let visible = EditorCrop(frame.image, rect: frame.history.crop).visible else { return nil }
    return frame.history.marks.isEmpty ? visible : Flatten.image(visible, marks: frame.history.marks)
  }
}
