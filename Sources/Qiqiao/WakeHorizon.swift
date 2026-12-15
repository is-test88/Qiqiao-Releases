import SwiftUI

/// The horizon describes the current assertion. A resting sun never signals an active timer.
struct WakeHorizon: View {
  let active: Bool
  let lit: Bool
  let remaining: TimeInterval?
  let length: TimeInterval?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let warm = active && lit
    let ink = scheme == .dark
    let sky = warm ? Color(red: 1, green: 0.66, blue: 0.26) : Color(red: 0.44, green: 0.68, blue: 0.88)
    let base = ink ? Color.studioPanel : Color.white
    GeometryReader { proxy in
      let w = proxy.size.width, h = proxy.size.height
      let fraction = CGFloat(min(1, max(0, (remaining ?? 1) / max(1, length ?? 1))))
      let x = w * 0.76, y = h * (active ? 0.68 - 0.38 * fraction : 0.64), r = h * 0.225
      let sea = h * 0.69
      ZStack(alignment: .topLeading) {
        LinearGradient(colors: [sky.opacity(0.38), sky.opacity(0.09), base],
          startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.69))
        ForEach(1...3, id: \.self) { i in
          let b = r * (1 + CGFloat(i) * 0.48)
          Circle().stroke(.white.opacity(0.44), lineWidth: 0.8)
            .frame(width: b*2, height: b*2).position(x: x, y: y)
        }
        Circle().fill(LinearGradient(
          colors: active ? [.yellow, .foldOrange] : [.white, .orange.opacity(0.65)],
          startPoint: .top, endPoint: .bottom))
          .frame(width: r*2, height: r*2).position(x: x, y: y)
        base.overlay(sky.opacity(0.19)).frame(width: w, height: h-sea).offset(y: sea)
        ForEach(0..<7, id: \.self) { i in
          let width = r * (1.7 - CGFloat(i)*0.2)
          Rectangle().fill(.orange.opacity(0.6 - Double(i)*0.075))
            .frame(width: width, height: 2)
            .position(x: x + CGFloat(i%2)*5, y: sea+4+CGFloat(i)*h*0.037)
        }
        mountains(sky: sky)
        LinearGradient(colors: [base, base.opacity(0.95), base.opacity(0)],
          startPoint: .leading, endPoint: UnitPoint(x: 0.76, y: 0.5))
      }.clipped()
    }.accessibilityHidden(true)
  }

  private func mountains(sky: Color) -> some View {
    ZStack {
      ridge([(0,0.75),(0.46,0.65),(0.56,0.44),(0.73,0.75)], sky.opacity(0.58))
      ridge([(0.56,0.44),(0.60,0.69),(0.73,0.75)], .white.opacity(0.36))
      ridge([(0.8,0.78),(0.94,0.38),(1,0.53),(1,0.78)], sky.opacity(0.76))
      ridge([(0.94,0.38),(1,0.53),(1,0.78)], .indigo.opacity(0.16))
      ridge([(0.84,1),(1,0.61),(1,1)], .indigo.opacity(0.22))
      ridge([(0,1),(0.48,0.6),(0.69,1)], .indigo.opacity(0.22))
    }
  }

  private func ridge(_ points: [(CGFloat, CGFloat)], _ color: Color) -> some View {
    GeometryReader { proxy in
      Path { path in
        for (i, p) in points.enumerated() {
          let point = CGPoint(x: proxy.size.width*p.0, y: proxy.size.height*p.1)
          if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
      }.fill(color)
    }
  }
}
