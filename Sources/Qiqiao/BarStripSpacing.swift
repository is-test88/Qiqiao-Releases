import Foundation

enum BarStripSpacing: String, CaseIterable, Sendable {
  case compact, standard, relaxed

  private static let key = "bar.strip.spacing.v1"
  private static let margin: CGFloat = 8

  init(defaults: UserDefaults) {
    let value = defaults.object(forKey: Self.key) as? String
    self = value.flatMap(Self.init(rawValue:)) ?? .standard
  }

  func save(_ defaults: UserDefaults) {
    if self == .standard {
      defaults.removeObject(forKey: Self.key)
    } else {
      defaults.set(rawValue, forKey: Self.key)
    }
  }

  var title: String {
    switch self {
    case .compact: "紧凑"
    case .standard: "标准"
    case .relaxed: "宽松"
    }
  }

  var gap: CGFloat {
    switch self {
    case .compact: 2
    case .standard: 6
    case .relaxed: 12
    }
  }

  func width(capacity: Int) -> CGFloat {
    let count = CGFloat(min(8, max(5, capacity)))
    return 46 + 48 * count + (count - 1) * gap
  }

  // Pass the full visible screen width. The margin belongs to the window, not the card.
  func capacity(available: CGFloat) -> Int {
    (6...8).reversed().first { width(capacity: $0) + Self.margin * 2 <= available } ?? 5
  }

  func frame(in screen: CGRect, centerX: CGFloat, top: CGFloat, height: CGFloat = 124, preferredWidth: CGFloat? = nil, ribbon: Bool = false) -> CGRect {
    guard !screen.isEmpty, !screen.isInfinite,
      [screen.minX, screen.maxX, screen.minY, screen.maxY].allSatisfy(\.isFinite)
    else { return .zero }
    let bounds = screen.insetBy(dx: min(Self.margin, screen.width / 2),
                                dy: min(ribbon ? 2 : Self.margin, screen.height / 2))
    let w = min(bounds.width, preferredWidth ?? width(capacity: capacity(available: screen.width)))
    let h = min(bounds.height, height)
    let x = (centerX.isFinite ? centerX : bounds.midX) - w / 2
    let y = (top.isFinite ? top : bounds.maxY) - h
    return CGRect(x: max(bounds.minX, min(x, bounds.maxX - w)),
                  y: max(bounds.minY, min(y, bounds.maxY - h)), width: w, height: h)
  }
}
