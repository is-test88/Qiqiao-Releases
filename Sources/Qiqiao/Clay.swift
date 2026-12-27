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
      Outline("37,47 78,2 99,25 75,47").fill(Color(red: 1, green: 0.57, blue: 0.19))
      Outline("2,83 37,47 61,83").fill(Color(red: 0.96, green: 0.45, blue: 0.14))
      Outline("37,47 75,47 75,98 53,83").fill(Color(red: 0.86, green: 0.33, blue: 0.10))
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
  var selected = false
  var radius: CGFloat = 7
  var raised = true
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.modifier(ClayPlate(
      down: configuration.isPressed, active: selected, inline: !raised, radius: radius))
  }
}
extension EnvironmentValues { @Entry var clayQuiet = false }
extension View {
  func bed(_ radius: CGFloat) -> some View {
    background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: min(10, radius)))
  }
}
struct ClayFolder: View {
  var opened: Bool
  @State private var over = false
  @Environment(\.clayQuiet) var quiet
  var body: some View {
    let open = opened || over
    ZStack {
      RoundedRectangle(cornerRadius: 16).fill(Color.blue).padding(18)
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
