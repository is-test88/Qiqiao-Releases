import SwiftUI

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
    var title: String { ink?.rawValue ?? "选择" }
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
            Text(item.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
              .minimumScaleFactor(0.87)
          }.frame(maxWidth: .infinity).frame(height: 46)
            .foregroundStyle(selected ? Color.studioAction : Color.primary)
            .overlay(alignment: .topTrailing) {
              Text(String(item.id).uppercased()).font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary).padding(.trailing, 3).padding(.top, 2)
            }.contentShape(Rectangle())
        }.buttonStyle(ToolFace(selected: selected))
          .keyboardShortcut(commands.shortcut(KeyEquivalent(item.id)))
          .accessibilityLabel(item.title).accessibilityAddTraits(selected ? .isSelected : [])
          .panelHint(item.title + " · " + String(item.id).uppercased())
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
      .overlay(cap.strokeBorder(Color.studioAccent.opacity(selected ? 0.43 : 0), lineWidth: 1))
      .onHover { hover = $0 }
  }
}
