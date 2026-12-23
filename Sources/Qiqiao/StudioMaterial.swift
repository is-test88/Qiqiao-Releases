import SwiftUI
import CoreText

// The OFL subset covers fixed labels only. Keep it private to the view, without
// registering a font with the system or affecting editable/user-supplied strings.
@MainActor enum StudioTitle {
  private static let face: CGFont? = {
    guard let url = Bundle.main.url(forResource: "QiqiaoTitle", withExtension: "otf"),
      let provider = CGDataProvider(url: url as CFURL), let face = CGFont(provider),
      face.postScriptName as String? == "QiqiaoTitle-Medium" else { return nil }
    return face
  }()

  static func font(_ text: String, size: CGFloat) -> Font {
    let fallback = Font.system(size: size, weight: .semibold)
    guard let face, !text.isEmpty else { return fallback }
    let font = CTFontCreateWithGraphicsFont(face, size, nil, nil)
    let units = Array(text.utf16)
    var glyphs = [CGGlyph](repeating: 0, count: units.count)
    guard CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count) else { return fallback }
    return Font(font)
  }
}

private struct SidebarMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.blendingMode = .behindWindow
    view.material = .sidebar
    view.state = .followsWindowActiveState
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct StudioGlass: View {
  enum Surface {
    case rail
    case selection
    case panel(CGFloat)
  }
  let surface: Surface
  @Environment(\.accessibilityReduceTransparency) private var reduced
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.colorScheme) private var scheme
  @Environment(\.displayScale) private var scale

  private var opaque: Bool {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--studio-solid") { return true }
    #endif
    return reduced || contrast == .increased
  }

  var body: some View {
    let dark = scheme == .dark
    switch surface {
    case .rail:
      if opaque {
        Color.studioRail
      } else {
        SidebarMaterial()
          .overlay(Color.studioRail.opacity(dark ? 0.22 : 0.56))
          .overlay(LinearGradient(colors: [.white.opacity(dark ? 0.045 : 0.24), .clear],
            startPoint: .topLeading, endPoint: .center))
      }
    case .selection:
      let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
      shape.fill(Color.studioPanel)
        .overlay(shape.fill(Color.foldOrange.opacity(dark ? 0.19 : 0.095)))
        .overlay(shape.strokeBorder(Color.studioAccent.opacity(opaque ? 1 : 0.19), lineWidth: 1))
        .overlay(alignment: .topTrailing) { FoldMark() }
        .clipShape(shape)
    case .panel(let radius):
      let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
      if opaque {
        shape.fill(Color.studioPanel).overlay(shape.strokeBorder(Color.studioLine))
      } else {
        MenuBarMaterial().clipShape(shape)
          .overlay(shape.fill(Color.studioPanel.opacity(dark ? 0.10 : 0.14)))
          .overlay(rim(shape))
      }
    }
  }

  private func rim(_ shape: RoundedRectangle) -> some View {
    let dark = scheme == .dark
    return shape.strokeBorder(LinearGradient(
      colors: [.white.opacity(dark ? 0.22 : 0.92), .white.opacity(dark ? 0.06 : 0.22),
               .black.opacity(dark ? 0.20 : 0.10)], startPoint: .top, endPoint: .bottom),
      lineWidth: 1 / max(scale, 1))
  }
}

extension View {
  func studioGlass(_ radius: CGFloat) -> some View {
    tint(Color.studioAccent).background { StudioGlass(surface: .panel(radius)).allowsHitTesting(false) }
  }
}

// Keep this independent from the opaque fill used by settings cards.
extension View {
  func menuBarGlass(radius: CGFloat = 13) -> some View { modifier(MenuBarGlass(radius: radius)) }
}

private struct MenuBarGlass: ViewModifier {
  let radius: CGFloat
  @Environment(\.accessibilityReduceTransparency) private var reduced
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.displayScale) private var scale

  private var solid: Bool {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--studio-solid") { return true }
    #endif
    return reduced || contrast == .increased
  }

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if solid {
      content.background(Color(nsColor: .windowBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.32), lineWidth: 1 / max(scale, 1)).allowsHitTesting(false))
    } else if #available(macOS 26.0, *) {
      content.glassEffect(.regular, in: shape)
    } else {
      content.background { MenuBarMaterial().clipShape(shape).allowsHitTesting(false) }
        .overlay(shape.strokeBorder(Color.white.opacity(0.35), lineWidth: 1 / max(scale, 1)).allowsHitTesting(false))
    }
  }
}

private struct MenuBarMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.blendingMode = .behindWindow
    view.material = .menu
    view.state = .active
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// For short-lived desktop panels. The action stays in place as the pointer enters.
struct PanelAction: ButtonStyle {
  var primary = false
  func makeBody(configuration: Configuration) -> some View {
    Face(label: configuration.label, primary: primary, pressed: configuration.isPressed)
  }

  private struct Face: View {
    let label: ButtonStyleConfiguration.Label
    let primary: Bool
    let pressed: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    var body: some View {
      label.font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 9).frame(minHeight: 26)
        .foregroundStyle(primary ? Color.white : Color.studioInk)
        .background {
          let shape = RoundedRectangle(cornerRadius: 8)
          let over = enabled && hover
          shape.fill(primary ? Color.studioAction : Color.primary.opacity(pressed ? 0.16 : over ? 0.11 : 0.055))
          if primary && enabled { shape.fill(.black.opacity(pressed ? 0.22 : over ? 0.08 : 0)) }
        }
        .contentShape(Rectangle()).opacity(enabled ? 1 : 0.44)
        .onHover { hover = $0 }
    }
  }
}

struct PanelIcon: View {
  let title: String
  let symbol: String
  let action: () -> Void
  @State private var hovered = false
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 13, weight: .medium))
        .frame(width: 26, height: 26)
        .background(Color.primary.opacity(hovered ? 0.09 : 0), in: Circle())
        .contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hovered = $0 }.panelHint(title).accessibilityLabel(title)
  }
}

// Draw above scrolling content without creating another window or taking keyboard focus.
private struct PanelHint: PreferenceKey {
  struct Entry {
    let text: String
    let bounds: Anchor<CGRect>
  }
  static var defaultValue: Entry? { nil }
  static func reduce(value: inout Entry?, nextValue: () -> Entry?) {
    if let next = nextValue() { value = next }
  }
}

private struct PanelHintButton: ViewModifier {
  let text: String
  @State private var hovering = false
  func body(content: Content) -> some View {
    content.accessibilityHint(text)
      .onHover { hovering = $0 }
      .onDisappear { hovering = false }
      .anchorPreference(key: PanelHint.self, value: .bounds) { hovering && !text.isEmpty ? .init(text: text, bounds: $0) : nil }
  }
}

// Keep the delay in the one active overlay, rather than starting a task
// for every button in a scrolling view. Crossing controls, opening a panel
// and scrolling under a stationary pointer must not flash unrelated hints.
private struct HoverHint: View {
  struct Target: Equatable {
    let text: String
    let button: CGRect
  }
  let target: Target
  let size: CGSize
  @State private var shown: Target?

  var body: some View {
    Color.clear.task(id: target) {
      shown = nil
      guard !target.text.isEmpty, NSEvent.pressedMouseButtons == 0,
        CGRect(origin: .zero, size: size).intersects(target.button) else { return }
      do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
      guard !Task.isCancelled, NSEvent.pressedMouseButtons == 0 else { return }
      shown = target
    }.overlay {
      if shown == target, CGRect(origin: .zero, size: size).intersects(target.button) {
        let width = min(max(0, size.width - 12), ceil((target.text as NSString).size(
          withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width) + 24)
        Text(verbatim: target.text)
          .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
          .lineLimit(1).frame(width: width, height: 26)
          .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 7))
          .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
          .position(PanelHintLayout.center(button: target.button, width: width, in: size))
      }
    }
  }
}

extension View {
  func panelHint(_ text: String) -> some View { modifier(PanelHintButton(text: text)) }

  func panelHintLayer() -> some View {
    overlayPreferenceValue(PanelHint.self) { hint in
      if let hint {
        GeometryReader { proxy in
          HoverHint(target: .init(text: hint.text, button: proxy[hint.bounds]), size: proxy.size)
        }.allowsHitTesting(false).accessibilityHidden(true)
      }
    }
  }
}

enum PanelHintLayout {
  static func center(button: CGRect, width: CGFloat, in size: CGSize) -> CGPoint {
    let edge = width / 2 + 6
    let x = min(size.width - edge, max(edge, button.midX))
    if button.minY >= 36 { return CGPoint(x: x, y: button.minY - 19) }
    if size.height - button.maxY >= 36 { return CGPoint(x: x, y: button.maxY + 19) }
    // A single-row strip has no room above or below the pointer.
    let side = button.midX > size.width / 2 ? button.minX - edge : button.maxX + edge
    return CGPoint(x: min(size.width - edge, max(edge, side)), y: size.height / 2)
  }
}
