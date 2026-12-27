import SwiftUI

// The capture overlay and editor share gestures. Keep the hint tied to the
// active tool, with secondary shortcuts on the control that performs them.
enum AnnotationHints {
  static let moving = "按住 ⇧ 锁定方向，按住 ⌥ 拖动复制"
  static let polyline = "点按添加节点，双击或回车完成，Esc 取消折线"
  static let edges = "⌘方向键扩边，⇧⌘方向键缩边，每次 1 像素"
  static let hide = "按住空格暂时隐藏工具栏"
  static let reveal = "移动或删除遮挡会露出原图"
}

extension Ink {
  // rawValue also keys the saved styles. Presentation can change independently.
  var toolTitle: String { self == .mosaic ? "安全马赛克" : rawValue }

  var drawingHint: String {
    switch self {
    case .box: "按住 ⇧ 画正方形"
    case .ellipse: "按住 ⇧ 画正圆"
    case .line: "拖动画直线，连续点按画折线"
    case .arrow: "按住 ⇧ 画水平或垂直箭头"
    case .label: "点按放置文字"
    case .number: "点按放置编号"
    case .pen: "在粗细选项上滚动可调笔宽"
    case .highlight: "高亮不能遮挡敏感信息，请用实色遮挡"
    case .redact, .mosaic: "拖动遮挡，导出后无法还原"
    }
  }

  func toolHint(key: String) -> String {
    let detail = self == .line ? "按住 ⇧ 锁定方向，按退格键撤回节点" : drawingHint
    return "\(toolTitle)（\(key)）。\(detail)。\(AnnotationHints.hide)"
  }
}

struct EditorCommands {
  let typing: Bool
  let dragging: Bool
  let picking: Bool
  let busy: Bool
  var acceptsTools: Bool { !typing && !dragging && !picking && !busy }

  // Keep assignments stable if a new drawing tool is added to Ink.
  struct Tool: Identifiable {
    let id: Character
    let ink: Ink?
    var symbol: String { RegionAction.drawingKeys[String(id)]?.info.0 ?? "cursorarrow" }
    var title: String { ink?.toolTitle ?? "选择" }
    var help: String {
      ink?.toolHint(key: String(id)) ?? "选择（V）。\(AnnotationHints.moving)。方向键微调，按住 ⇧ 加速"
    }
    init(_ key: Character, _ ink: Ink?) {
      id = key
      self.ink = ink
    }
  }
  static let tools: [Tool] = [Tool("v", nil)] + "1234567890".compactMap { key in
    guard let ink = RegionAction.drawingKeys[String(key)]?.info.2 else { return nil }
    return Tool(key, ink)
  }

  func shortcut(_ key: KeyEquivalent, modifiers: EventModifiers = []) -> KeyboardShortcut? {
    acceptsTools ? KeyboardShortcut(key, modifiers: modifiers) : nil
  }
}

struct EditorToolStrip: View {
  let commands: EditorCommands
  let active: Ink?
  let choose: (Ink?) -> Void
  var body: some View {
    HStack(spacing: 3) {
      ForEach(EditorCommands.tools) { item in
        let selected = active == item.ink
        Button {
          choose(item.ink)
        } label: {
          VStack(spacing: 3) {
            Image(systemName: item.symbol)
              .font(.system(size: 16, weight: .medium)).frame(height: 19)
            Text(item.title).font(.system(size: 11, weight: .medium)).fixedSize()
          }.frame(maxWidth: .infinity).frame(height: 46)
            .foregroundStyle(selected ? Color.studioAction : Color.primary)
            .contentShape(Rectangle())
        }.buttonStyle(ToolFace(selected: selected))
          .keyboardShortcut(commands.shortcut(KeyEquivalent(item.id)))
          .accessibilityLabel(item.title).accessibilityAddTraits(selected ? .isSelected : [])
          .panelHint(item.help)
      }
    }.disabled(commands.dragging)
  }
}

private struct ToolFace: ButtonStyle {
  let selected: Bool
  @State private var hover = false
  func makeBody(configuration: Configuration) -> some View {
    let cap = RoundedRectangle(cornerRadius: 9, style: .continuous)
    configuration.label
      .background(selected ? Color.studioAccent.opacity(0.12) :
        Color.primary.opacity(configuration.isPressed ? 0.13 : hover ? 0.07 : 0), in: cap)
      .onHover { hover = $0 }
  }
}
