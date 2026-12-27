import SwiftUI

struct ShelfTrashBanner: View {
  let model: Model
  @State private var endingUndo = false

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    let session = model.shelfTrash
    if session.busy || session.undoCount > 0 || !session.message.isEmpty {
      let text = session.busy ? "正在处理原件…" : session.message
      HStack(spacing: 8) {
        if session.busy {
          ProgressView().controlSize(.small).accessibilityHidden(true)
        } else {
          Image(systemName: "trash").accessibilityHidden(true)
        }
        Text(text).font(.system(size: 12)).lineLimit(2).help(text)
          .frame(maxWidth: .infinity, alignment: .leading)
        if session.undoCount > 0 {
          Button {
            Task { await session.undo(model: model) }
          } label: {
            Label("撤销移至废纸篓（\(session.undoCount)）", systemImage: "arrow.uturn.backward")
          }.buttonStyle(ClayButton()).fixedSize()
            .disabled(
              session.busy || model.shelfActionRunner.busy || !model.acceptsShelfFiles
                || model.shelfStorage.locked
            )
            .accessibilityHint("尝试将原件恢复到原来的位置")
        }
        if !session.busy {
          let title = session.undoCount > 0 ? "结束最近一批的撤销…" : "关闭提示"
          Button {
            if session.undoCount > 0 { endingUndo = true } else { session.dismiss() }
          } label: {
            Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle())
          }.buttonStyle(SoftPress(radius: 8, raised: false)).panelHint(title).accessibilityLabel(title)
            .confirmationDialog(
              "结束最近一批的撤销？原件仍在废纸篓", isPresented: $endingUndo, titleVisibility: .visible
            ) {
              Button("结束撤销", role: .destructive) {
                guard !session.busy else { return }
                session.dismiss()
              }
              Button("取消", role: .cancel) {}
            } message: {
              Text("结束后仅能在访达尝试恢复。")
            }
        }
      }.clayRow().layoutPriority(1)
        .onChange(of: session.busy) { _, busy in if busy { endingUndo = false } }
        .onChange(of: text, initial: true) { _, value in
          if !value.isEmpty { AccessibilityNotification.Announcement(value).post() }
        }
    }
  }
}

struct ShelfTrashView: View {
  let urls: [URL]
  let cancel: () -> Void
  let confirm: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("将 \(urls.count) 个原件移至废纸篓？", systemImage: "exclamationmark.triangle.fill")
        .font(.headline).accessibilityAddTraits(.isHeader)
      Text("这会移动磁盘上的原文件，其他暂存架也会受影响。只想整理当前架，请取消后用「移出」。")
        .fixedSize(horizontal: false, vertical: true)
      ClayScroll {
        VStack(alignment: .leading, spacing: 9) {
          ForEach(urls.indices, id: \.self) { index in
            let url = urls[index]
            VStack(alignment: .leading, spacing: 3) {
              Text(verbatim: "\(index + 1). " + url.lastPathComponent).fontWeight(.semibold)
              Text(verbatim: url.path).font(.system(size: 12, design: .monospaced))
            }.fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 4)
              .accessibilityElement(children: .combine)
          }
        }.padding(6)
      }.frame(height: urls.count == 1 ? 100 : 165).bed(14)
      Text("请核对完整路径。清空废纸篓或原位置被占用后，可能无法撤销。退出七巧后仅能在访达尝试恢复。")
        .font(.caption).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("将原件移至废纸篓", role: .destructive, action: confirm)
          .accessibilityHint("移动上方列出的 \(urls.count) 个磁盘原件")
        Spacer()
        Button("取消", role: .cancel, action: cancel)
          .buttonStyle(ClayButton(primary: true)).keyboardShortcut(.cancelAction)
      }
    }
    .padding(20).frame(width: 520)
    .font(.system(size: 13)).foregroundStyle(Color.ink)
    .buttonStyle(ClayButton())
    .background(Color.studioPanel)
  }
}
