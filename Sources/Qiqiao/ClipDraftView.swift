import SwiftUI

struct ClipDraftView: View {
  let model: Model
  @Binding var draft: ClipDraft
  let session: ClipEditor.Copy<ClipDraft>
  var showsTitle = true
  let close: () -> Void

  var body: some View {
    let title = draft.isColor ? "编辑颜色副本" : draft.isLink ? "编辑链接副本" : "编辑文本副本"
    VStack(spacing: 9) {
      HStack {
        if showsTitle { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
        Spacer()
        if draft.isColor {
          ClaySegments(values: EditorColor.Format.allCases,
            selection: Binding(get: { draft.colorFormat }, set: { draft.formatColor($0) })
          ) { $0.rawValue }.frame(width: 110).disabled(draft.color == nil)
          Button("改为文本") { draft.isColor = false }
        } else {
          let showSingleLine = !draft.isLink && draft.text.contains(where: \.isNewline)
          if !draft.isLink && ClipColor.parse(draft.text) != nil {
            Button("编辑颜色") { draft.isColor = true }
          }
          if showSingleLine {
            Button("合并为一行") { draft.apply(.singleLine) }.help("把连续的空格和换行合并成一个空格")
          }
          Menu(draft.isLink ? "整理链接" : "转换文本") {
            ForEach(draft.actions, id: \.self) { action in
              if !showSingleLine || action != .singleLine {
                Button(action.rawValue) { draft.apply(action) }
              }
            }
          }.clayMenu().fixedSize()
        }
        Button("撤销") { draft.undo() }.disabled(!draft.canUndo)
        Button("重置") { draft.reset() }.disabled(!draft.changed)
      }
      DraftEditor(
        text: Binding(get: { draft.text }, set: { draft.replace($0) }), title: title, close: close,
        selection: session.selection, remember: { session.selection = $0 }
      )
      .padding(8).bed(12)
      if draft.isColor { ClipColorControls(draft: $draft) }
      HStack {
        if let issue = draft.issue {
          Text(issue).font(.caption).foregroundStyle(.red)
        } else if let notice = draft.colorNotice {
          Text(model.alwaysPlain && draft.isColor ? "已启用纯文本复制，仅复制 HEX" : notice)
            .font(.caption).foregroundStyle(Color.clayCaption)
        }
        Spacer()
        Button("取消", action: close)
        Button(draft.isColor ? "复制颜色值" : draft.isLink && !model.alwaysPlain ? "复制链接" : "复制纯文本") {
          guard let output = draft.output, model.copy(output) else { return }
          close()
        }.buttonStyle(ClayButton(primary: true)).disabled(draft.issue != nil)
          .keyboardShortcut(.return, modifiers: .command)
          .help("复制副本，原记录和收藏不变。⌘↩")
          .accessibilityHint("原记录和收藏不变")
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .onExitCommand(perform: close)
  }
}
