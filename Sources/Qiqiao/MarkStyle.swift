import SwiftUI

extension Ink {
  var allowsStyle: Bool { self != .mosaic }
}

struct MarkStyle: Codable, Equatable {
  static let weights: [CGFloat] = [0.7, 1, 1.7]
  static let levels = [20, 38, 50, 75, 100]
  var pigment: Pigment = .red
  var weight: CGFloat = 1
  var percent = 100

  static func standard(_ ink: Ink) -> Self {
    if ink == .redact { return Self(pigment: .white) }
    return ink == .highlight ? Self(pigment: .yellow, percent: 38) : Self()
  }

  func validated(for ink: Ink) -> Self {
    if ink == .redact { return Self(pigment: pigment) }
    guard ink.allowsStyle, Self.levels.contains(percent), Self.weights.contains(weight)
    else { return Self.standard(ink) }
    var valid = self
    if ink == .highlight { valid.weight = 1 }
    return valid
  }

  static func load(_ ink: Ink, from data: Data) -> Self {
    let saved = try? JSONDecoder().decode([String: Self].self, from: data)
    return saved?[ink.rawValue]?.validated(for: ink) ?? standard(ink)
  }

  func saving(_ ink: Ink, in data: Data) -> Data {
    guard ink.allowsStyle else { return data }
    var saved = (try? JSONDecoder().decode([String: Self].self, from: data)) ?? [:]
    let value = validated(for: ink)
    saved[ink.rawValue] = value == Self.standard(ink) ? nil : value
    return (try? JSONEncoder().encode(saved)) ?? data
  }
}

struct MarkWidthWheel {
  private var accumulated: CGFloat = 0

  // A wheel click is one step. Trackpads report small and inertial deltas;
  // they must not run past the selected level once the fingers lift.
  mutating func adjust(_ style: MarkStyle, delta: CGFloat, precise: Bool, momentum: Bool = false) -> MarkStyle? {
    guard !momentum, delta.isFinite, delta != 0,
          let index = MarkStyle.weights.firstIndex(of: style.weight) else { return nil }
    if precise {
      if accumulated.sign != delta.sign { accumulated = 0 }
      accumulated += delta
      guard abs(accumulated) >= 12 else { return nil }
    }
    accumulated = 0
    let next = index + (delta > 0 ? 1 : -1)
    guard MarkStyle.weights.indices.contains(next) else { return nil }
    var result = style
    result.weight = MarkStyle.weights[next]
    return result
  }
}

extension Mark {
  var style: MarkStyle {
    get {
      MarkStyle(
        pigment: pigment, weight: weight, percent: opacity ?? MarkStyle.standard(ink).percent
      )
      .validated(for: ink)
    }
    set {
      guard ink.allowsStyle else { return }
      let safe = newValue.validated(for: ink)
      pigment = safe.pigment
      weight = safe.weight
      opacity = safe.percent == MarkStyle.standard(ink).percent ? nil : safe.percent
    }
  }
}
