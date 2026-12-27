import SwiftUI

// Keep focus on the item, not its index, when the order changes.
struct ShelfOrderRow<ID: Hashable, Content: View>: View {
  let item: ID
  let focus: FocusState<ID?>.Binding
  let title: String
  let index: Int
  let count: Int
  let move: (Int) -> Void
  @ViewBuilder let content: () -> Content

  var body: some View {
    HStack(spacing: 12) {
      content()
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading).contentShape(Rectangle())
        .focusable().focused(focus, equals: item)
        .onTapGesture { focus.wrappedValue = item }
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
          guard key.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else {
            return .ignored
          }
          move(key.key == .upArrow ? -1 : 1)
          return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + "排序")
        .accessibilityValue("第 \(index + 1) 项，共 \(count) 项")
        .accessibilityHint("选中后按上下方向键排序")
        .accessibilityAdjustableAction { direction in
          move(direction == .increment ? 1 : -1)
        }
      ForEach([-1, 1], id: \.self) { step in
        let action = (step < 0 ? "上移" : "下移") + title
        Button { move(step) } label: {
          Image(systemName: step < 0 ? "arrow.up" : "arrow.down")
        }.buttonStyle(ClayIconButton(inline: true))
          .disabled(!(0..<count).contains(index + step))
          .accessibilityLabel(action).panelHint(action)
      }
    }
  }
}

struct ShelfActionsEditor: View {
  let model: Model
  let close: () -> Void
  @State private var confirming = false
  @FocusState private var focused: ShelfAction?

  private var actions: ShelfActions { model.shelfActions }

  @Environment(\.studio) private var studio

  var body: some View {
    VStack(spacing: 7) {
      HStack {
        if !actions.damaged && !confirming {
          Text("拖入文件时，浮窗会显示收藏的操作").font(.callout)
        }
        Spacer()
        if !confirming {
          Button("恢复默认…") { confirming = true }.buttonStyle(ClayButton())
          Button("完成", action: close).buttonStyle(ClayButton(primary: true))
        }
      }
      if actions.damaged || confirming {
        recovery.frame(height: 140)
      } else {
        ScrollViewReader { reader in
          ClayScroll {
            VStack(spacing: 4) {
              ForEach(actions.ordered, id: \.self) { action in
                row(action).id(action)
              }
            }
          }
          .onChange(of: actions.ordered) { _, _ in
            if let focused { reader.scrollTo(focused) }
          }
          .onChange(of: focused) { _, action in
            if let action { reader.scrollTo(action) }
          }
        }.frame(height: studio ? nil : 116).frame(maxHeight: studio ? .infinity : nil, alignment: .top)
      }
    }.padding(.horizontal, 12).padding(.vertical, studio ? 14 : 0)
      .background(studio ? Color.studioPanel : .clear, in: RoundedRectangle(cornerRadius: 12))
      .foregroundStyle(Color.ink)
  }

  private func row(_ action: ShelfAction) -> some View {
    let favorite = actions.favorites.contains(action)
    let full = !favorite && actions.favorites.count >= 6
    let index = actions.ordered.firstIndex(of: action) ?? 0
    return HStack(spacing: 10) {
      if full {
        Menu {
          Text("收藏已满，选择要替换的操作")
          ForEach(actions.favorites) { previous in
            Button("替换「" + previous.title + "」") { actions.replace(previous, with: action) }
          }
        } label: {
          Image(systemName: "star").frame(width: 16)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Color.ink)
          .frame(width: 38, height: 28).modifier(ClayPlate(inline: true)).panelHint("替换一个收藏的操作")
          .accessibilityLabel("收藏" + action.title + "，选择要替换的操作")
      } else {
        Button { actions.toggle(action) } label: {
          Image(systemName: favorite ? "star.fill" : "star").frame(width: 16)
            .foregroundStyle(favorite ? Color.studioAccent : Color.studioDetail)
        }.buttonStyle(ClayButton(inline: true))
          .panelHint(favorite ? "取消收藏" : "收藏到浮窗，最多 6 项")
          .accessibilityLabel((favorite ? "取消收藏" : "收藏") + action.title)
          .accessibilityAddTraits(favorite ? .isSelected : [])
      }
      symbolMenu(action)
      ShelfOrderRow(item: action, focus: $focused, title: action.title, index: index,
        count: actions.ordered.count, move: { move(action, by: $0) }) {
          Text(action.title).frame(maxWidth: .infinity, alignment: .leading)
            .help("选中后按 ↑ ↓ 排序")
        }
    }.padding(.vertical, 4).padding(.horizontal, 9)
  }

  private func move(_ action: ShelfAction, by delta: Int) {
    guard !actions.damaged, let index = actions.ordered.firstIndex(of: action),
      actions.ordered.indices.contains(index + delta)
    else { return }
    focused = action
    actions.move(action, by: delta)
  }

  private func symbolMenu(_ action: ShelfAction) -> some View {
    let symbol = actions.symbol(action)
    return Menu {
      Picker(
        "图标",
        selection: Binding(
          get: { actions.symbol(action) },
          set: { actions.setSymbol($0, for: action) }
        )
      ) {
        ForEach(ShelfActions.symbols, id: \.self) { name in
          Label(option(name, for: action), systemImage: name)
            .tag(name)
        }
      }.pickerStyle(.inline)
    } label: {
      Image(systemName: symbol).frame(width: 24)
    }.clayMenu().fixedSize().panelHint("更改" + action.title + "的图标")
      .accessibilityLabel(action.title + "图标").accessibilityValue(symbolTitle(symbol))
  }

  private func option(_ name: String, for action: ShelfAction) -> String {
    let title = symbolTitle(name) + (name == action.symbol ? "（默认）" : "")
    let others = actions.ordered.filter { $0 != action && actions.symbol($0) == name }
    guard let first = others.first else { return title }
    let used = others.count == 1 ? "「" + first.title + "」" : "\(others.count) 个操作"
    return title + "（" + used + "已使用）"
  }

  private func symbolTitle(_ name: String) -> String {
    switch name {
    case "doc.on.doc": "双页文档"
    case "link": "链接"
    case "folder": "文件夹"
    case "folder.badge.plus": "带加号的文件夹"
    case "doc.zipper": "压缩文件"
    case "eye": "眼睛"
    case "doc": "单页文档"
    case "paperclip": "回形针"
    case "archivebox": "归档盒"
    case "tray": "托盘"
    case "magnifyingglass": "放大镜"
    case "star": "星标"
    default: name
    }
  }

  private var recovery: some View {
    VStack(spacing: 12) {
      if actions.damaged {
        Label("无法读取快捷操作设置，可能由更高版本创建。", systemImage: "exclamationmark.triangle")
      }
      Text("恢复默认会重置收藏、图标和排序，原设置无法找回。")
      if confirming {
        HStack {
          Button("取消") { confirming = false }.buttonStyle(ClayButton())
          Button("确认恢复默认") {
            confirming = false
            actions.reset()
          }.buttonStyle(ClayButton(primary: true))
        }
      }
    }.frame(maxWidth: .infinity)
  }
}
