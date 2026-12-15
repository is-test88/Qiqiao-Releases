import SwiftUI

struct MarkStyleControls: View {
  let ink: Ink
  @Binding var style: MarkStyle
  let commands: EditorCommands
  let editing: Bool
  private var index: Int { MarkStyle.levels.firstIndex(of: style.percent) ?? 0 }

  var body: some View {
    HStack(spacing: 8) {
      ForEach(Pigment.allCases, id: \.self) { p in
        Button {
          style.pigment = p
        } label: {
          Circle().fill(Color(cgColor: p.color)).frame(width: 18, height: 18)
            .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
            .overlay {
              if style.pigment == p {
                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(
                  p == .yellow || p == .white ? .black : .white)
              }
            }
        }.buttonStyle(.plain).accessibilityLabel(p.rawValue).panelHint(p.rawValue)
          .accessibilityAddTraits(style.pigment == p ? .isSelected : [])
      }
      if ink != .highlight && ink != .redact {
        ClaySegments(values: [0.7, 1, 1.7], selection: $style.weight) {
          $0 < 1 ? "细" : $0 == 1 ? "中" : "粗"
        }.frame(width: 112)
      }
      if ink != .redact {
        HStack(spacing: 3) {
          Button {
            if index > 0 { style.percent = MarkStyle.levels[index - 1] }
          } label: {
            Image(systemName: "minus")
          }
          .disabled(index == 0).keyboardShortcut(commands.shortcut("["))
          .accessibilityLabel("降低不透明度").panelHint("降低不透明度 · [")
          Menu("不透明度 \(style.percent)%") {
            Picker("不透明度", selection: $style.percent) {
              ForEach(MarkStyle.levels, id: \.self) { Text("\($0)%") }
            }.pickerStyle(.inline)
          }.clayMenu().fixedSize().panelHint("不透明度 · 按 [ 降低，按 ] 提高")
          Button {
            if index + 1 < MarkStyle.levels.count { style.percent = MarkStyle.levels[index + 1] }
          } label: {
            Image(systemName: "plus")
          }
          .disabled(index + 1 >= MarkStyle.levels.count).keyboardShortcut(commands.shortcut("]"))
          .accessibilityLabel("提高不透明度").panelHint("提高不透明度 · ]")
        }
      }
      if !editing {
        Button("恢复默认") { style = .standard(ink) }
          .disabled(style == .standard(ink))
          .panelHint("恢复本工具默认样式，不影响已画的标注")
      }
    }.fixedSize().disabled(commands.dragging || commands.picking)
      .help(editing ? "只修改当前标注" : "自动记住此工具的样式")
  }
}
