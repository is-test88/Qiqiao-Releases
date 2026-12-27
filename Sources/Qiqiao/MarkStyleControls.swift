import SwiftUI

enum MarkWidthKind: String {
  case fontSize = "字号", stroke = "粗细"
  var help: String { "点按或上下滚动调整" + rawValue }
  func label(_ weight: CGFloat) -> String {
    if weight == 1 { return "中" }
    if self == .fontSize { return weight < 1 ? "小" : "大" }
    return weight < 1 ? "细" : "粗"
  }
}

extension Ink {
  var widthKind: MarkWidthKind? {
    switch self {
    case .label, .number: .fontSize
    case .box, .ellipse, .arrow, .line, .pen: .stroke
    case .highlight, .redact, .mosaic: nil
    }
  }
}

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
        }.buttonStyle(.plain).accessibilityLabel(p.rawValue + "色").panelHint(p.rawValue + "色")
          .accessibilityAddTraits(style.pigment == p ? .isSelected : [])
      }
      if let kind = ink.widthKind {
        ClaySegments(values: MarkStyle.weights, selection: $style.weight) {
          kind.label($0)
        }.frame(width: 112)
          .background { WidthWheelTarget(style: $style).id(ink) }
          .accessibilityElement(children: .contain).accessibilityLabel(kind.rawValue)
          .panelHint(kind.help)
      }
      if ink != .redact {
        HStack(spacing: 3) {
          Button {
            if index > 0 { style.percent = MarkStyle.levels[index - 1] }
          } label: {
            Image(systemName: "minus")
          }
          .disabled(index == 0).keyboardShortcut(commands.shortcut("["))
          .accessibilityLabel("降低不透明度").panelHint("按 [ 降低不透明度")
          Menu("不透明度 \(style.percent)%") {
            Picker("不透明度", selection: $style.percent) {
              ForEach(MarkStyle.levels, id: \.self) { Text("\($0)%") }
            }.pickerStyle(.inline)
          }.clayMenu().fixedSize().panelHint("按 [ 降低不透明度，按 ] 提高")
          Button {
            if index + 1 < MarkStyle.levels.count { style.percent = MarkStyle.levels[index + 1] }
          } label: {
            Image(systemName: "plus")
          }
          .disabled(index + 1 >= MarkStyle.levels.count).keyboardShortcut(commands.shortcut("]"))
          .accessibilityLabel("提高不透明度").panelHint("按 ] 提高不透明度")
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

extension MarkWidthWheel {
  @MainActor static func accepts(_ event: NSEvent, over view: NSView) -> Bool {
    // SwiftUI can expose the hosting window's entire visibleRect to a
    // background NSView. Always intersect it with the actual control.
    guard let window = view.window, window.isKeyWindow, event.window === window else { return false }
    return !view.isHiddenOrHasHiddenAncestor &&
      view.bounds.intersection(view.visibleRect).contains(view.convert(event.locationInWindow, from: nil)) &&
      event.modifierFlags.intersection([.control, .command, .option]).isEmpty &&
      abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
  }

  @MainActor mutating func adjust(_ style: MarkStyle, event: NSEvent) -> MarkStyle? {
    if event.phase.contains(.began) { self = MarkWidthWheel() }
    if event.phase.contains(.cancelled) || event.phase.contains(.ended) || !event.momentumPhase.isEmpty {
      self = MarkWidthWheel()
      return nil
    }
    return adjust(style, delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
  }
}

// Keep the existing clickable segments. Observe wheel events only on their
// visible frame, and tear down the monitor as soon as the controls go away.
private struct WidthWheelTarget: NSViewRepresentable {
  @Binding var style: MarkStyle
  @Environment(\.isEnabled) private var enabled

  func makeNSView(context: Context) -> Target { Target() }
  func updateNSView(_ view: Target, context: Context) {
    view.style = enabled ? $style : nil
  }

  final class Target: NSView {
    var style: Binding<MarkStyle>?
    private var monitor: Any?
    private var wheel = MarkWidthWheel()
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
      if let window {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
      }
      resetWheel()
      super.viewWillMove(toWindow: newWindow)
      guard let newWindow else { return }
      NotificationCenter.default.addObserver(self, selector: #selector(resetWheel),
        name: NSWindow.didResignKeyNotification, object: newWindow)
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown, .leftMouseDown]) { [weak self] event in
        guard event.type == .scrollWheel else { self?.resetWheel(); return event }
        return self?.adjust(event) == true ? nil : event
      }
    }

    @objc private func resetWheel() { wheel = MarkWidthWheel() }

    private func adjust(_ event: NSEvent) -> Bool {
      guard let style, let window,
        (window.firstResponder as? NSTextView)?.hasMarkedText() != true,
        MarkWidthWheel.accepts(event, over: self)
      else { resetWheel(); return false }
      if let next = wheel.adjust(style.wrappedValue, event: event) {
        style.wrappedValue = next
      }
      return true
    }
  }
}
