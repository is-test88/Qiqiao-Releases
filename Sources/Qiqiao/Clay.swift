import SwiftUI

@MainActor enum Art {
  private static let sheet = Bundle.main.url(forResource: "Clay", withExtension: "png").flatMap {
    NSImage(contentsOf: $0)
  }?.cgImage(forProposedRect: nil, context: nil, hints: nil)
  static func part(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> NSImage {
    guard let cg = sheet?.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else {
      return NSImage(size: NSSize(width: w, height: h))
    }
    return NSImage(cgImage: cg, size: NSSize(width: w, height: h))
  }
  // Coordinates in the runtime atlas. CompileClay.swift owns the source mapping.
  static let folder = part(335, 0, 305, 264)
  static let photoImage = sheet?.cropping(to: CGRect(x: 0, y: 0, width: 335, height: 317))
  static let photo = part(0, 0, 335, 317)
  static let pdf = part(640, 0, 237, 275)
}
struct Outline: Shape {
  let points: [CGPoint]
  init(_ string: String) {
    points = string.split(separator: " ").map { pair in
      let numbers = pair.split(separator: ",").compactMap { Double($0) }
      return CGPoint(x: numbers[0] / 100, y: numbers[1] / 100)
    }
  }
  func path(in rect: CGRect) -> Path {
    var p = Path()
    p.addLines(points.map { CGPoint(x: rect.width * $0.x, y: rect.height * $0.y) })
    p.closeSubpath()
    return p
  }
}
struct Bird: View {
  var body: some View {
    ZStack {
      Outline("37,47 78,2 99,25 75,47")
        .fill(LinearGradient(
          colors: [Color(red: 1.0, green: 0.694, blue: 0.29), Color(red: 0.973, green: 0.455, blue: 0.157),
                   Color(red: 0.898, green: 0.337, blue: 0.094)],
          startPoint: .top, endPoint: .bottomTrailing))
      Outline("2,83 37,47 61,83")
        .fill(LinearGradient(
          colors: [Color(red: 1.0, green: 0.592, blue: 0.196), Color(red: 0.875, green: 0.31, blue: 0.071)],
          startPoint: .bottomLeading, endPoint: .topTrailing))
      Outline("37,47 75,47 75,98 53,83")
        .fill(LinearGradient(
          colors: [Color(red: 1.0, green: 0.647, blue: 0.239), Color(red: 0.957, green: 0.388, blue: 0.133),
                   Color(red: 0.839, green: 0.282, blue: 0.063)],
          startPoint: .topLeading, endPoint: .bottomTrailing))
      GeometryReader { proxy in
        let w = proxy.size.width, h = proxy.size.height
        Path { p in
          p.move(to: CGPoint(x: w * 0.37, y: h * 0.47))
          p.addLine(to: CGPoint(x: w * 0.75, y: h * 0.47))
        }.stroke(Color(red: 1.0, green: 0.84, blue: 0.60).opacity(0.55), lineWidth: max(0.8, w * 0.015))
        Path { p in
          p.move(to: CGPoint(x: w * 0.37, y: h * 0.47))
          p.addLine(to: CGPoint(x: w * 0.61, y: h * 0.83))
        }.stroke(Color(red: 0.60, green: 0.18, blue: 0.03).opacity(0.28), lineWidth: max(0.8, w * 0.014))
      }
    }
    .shadow(color: .shadowClay.opacity(0.24), radius: 1.4, y: 1.8)
    .accessibilityHidden(true)
  }
}
struct SoftPress: ButtonStyle {
  @Environment(\.studio) private var studio
  var selected = false
  var radius: CGFloat = 13
  var raised = true
  @Environment(\.accessibilityReduceMotion) var reduce
  @Environment(\.clayQuiet) var quiet
  @ViewBuilder func makeBody(configuration: Configuration) -> some View {
    if studio {
      configuration.label.modifier(ClayPlate(down: configuration.isPressed, active: selected, inline: !raised))
    } else {
      Surface(
      label: configuration.label, down: configuration.isPressed, selected: selected, radius: radius,
      raised: raised, still: reduce || quiet)
    }
  }
  private struct Surface: View {
    let label: Configuration.Label
    let down, selected: Bool
    let radius: CGFloat
    let raised, still: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    var body: some View {
      let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
      let lift = down ? 1.0 : (over ? 6.0 : 3.5)
      label.foregroundStyle(selected ? .clayActionInk : Color.ink)
        .background {
          if raised {
            shape.fill(
              LinearGradient(
                colors: selected
                  ? [
                    Color(red: 1, green: 0.62, blue: 0.15), .honey,
                    Color.clayOrangeEnd,
                  ]
                  : [
                    Color.clayButtonTop, .cream,
                    Color.clayButtonBottom,
                  ], startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .overlay(
              shape.strokeBorder(
                LinearGradient(
                  colors: [.clayRim.opacity(0.8), .clear, .shadowClay.opacity(0.18)],
                  startPoint: .top, endPoint: .bottom), lineWidth: 1.4)
            )
            .shadow(color: .shadowClay.opacity(0.28), radius: 1, y: 1.8)
            .shadow(color: .shadowClay.opacity(0.31), radius: lift, y: lift + 1)
          }
        }.contentShape(shape)
        .scaleEffect(!still && down ? 0.956 : 1)
        .offset(y: still ? 0 : (down ? 1.6 : over ? -2.5 : 0))
        .animation(
          still ? nil : (down ? .easeOut(duration: 0.06) : .spring(duration: 0.22, bounce: 0.32)),
          value: down
        )
        .animation(still ? nil : .easeOut(duration: 0.15), value: over)
        .opacity(enabled ? 1 : 0.46).onHover { over = enabled && $0 }
    }
  }
}
extension EnvironmentValues { @Entry var clayQuiet = false }
func insetShade(_ opacity: Double, depth: CGFloat) -> LinearGradient {
  LinearGradient(colors: [.shadowClay.opacity(opacity), .shadowClay.opacity(0)],
    startPoint: .top, endPoint: UnitPoint(x: 0.5, y: depth))
}
extension View {
  func bed(_ radius: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return background(StudioInset(radius: radius, shape: shape))
  }
}
private struct StudioInset: View {
  let radius: CGFloat
  let shape: RoundedRectangle
  @Environment(\.studio) private var studio
  var body: some View {
    if studio {
      RoundedRectangle(cornerRadius: min(10, radius)).fill(Color.primary.opacity(0.055))
    } else {
      // A short gradient preserves the inset without a Metal inner-shadow pass.
      shape.fill(Color.clayInset)
        .overlay(shape.fill(insetShade(0.26, depth: 0.12)))
        .shadow(color: .clayRim.opacity(0.9), radius: 1, y: 1)
    }
  }
}
struct ClayFolder: View {
  var opened: Bool
  @State private var over = false
  @Environment(\.clayQuiet) var quiet
  var body: some View {
    let open = opened || over
    ZStack {
      RoundedRectangle(cornerRadius: 16).fill(.blue.gradient).padding(18)
      Image(nsImage: Art.folder).resizable().clipShape(
        Outline("4,43 5,17 8,10 13,5 19,2 35,2 44,7 74,6 80,8 85,14 87,24 87,80 4,80")
      )
      .offset(y: open && !quiet ? -9 : 0)
      Image(nsImage: Art.folder).resizable().clipShape(
        Outline(
          "1,42 3,36 7,32 12,30 78,31 85,24 93,24 99,31 92,31 89,36 91,40 92,47 91,85 90,91 85,97 80,98 15,99 9,97 4,93 2,88"
        )
      )
      .rotation3DEffect(.degrees(open && !quiet ? -35 : 0), axis: (1, 0, 0), anchor: .bottom)
    }.frame(width: 145, height: 126).shadow(color: .shadowClay.opacity(0.35), radius: 5, y: 7)
      .animation(quiet ? nil : .easeOut(duration: 0.18), value: open).onHover { over = $0 }
  }
}
