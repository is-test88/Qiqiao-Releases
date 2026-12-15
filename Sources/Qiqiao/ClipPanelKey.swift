import SwiftUI

enum ClipPanelKey: Equatable {
  case board(Int)
  case stepBoard(Int)
  case edge(Bool)
  case quick(Int, plain: Bool)
  case edit, newBoard, remove, selectAll, pause

  private static let quickKey = "clip.quick.v1"
  private static let shiftedDigits = Array("!@#$%^&*(")

  static func quickEnabled(_ defaults: UserDefaults = .standard) -> Bool {
    guard let flag = defaults.object(forKey: quickKey) as? NSNumber,
      CFGetTypeID(flag) == CFBooleanGetTypeID() else { return false }
    return flag.boolValue
  }

  static func saveQuick(_ enabled: Bool, to defaults: UserDefaults = .standard) {
    // UserDefaults can treat a numeric 1 and true as the same value.
    if let previous = defaults.object(forKey: quickKey) as? NSNumber,
      CFGetTypeID(previous) != CFBooleanGetTypeID()
    {
      defaults.removeObject(forKey: quickKey)
    }
    defaults.set(enabled, forKey: quickKey)
  }

  // The host owns focus and marked-text checks. Match the key equivalent, never composed text.
  static func resolve(
    _ key: KeyEquivalent, modifiers: EventModifiers, repeating: Bool, quick: Bool
  ) -> Self? {
    guard !repeating else { return nil }
    if modifiers.isEmpty { return key == .delete ? .remove : nil }

    // macOS marks the dedicated arrow cluster as numeric-pad keys.
    if modifiers == .command || modifiers == [.command, .numericPad] {
      switch key {
      case .leftArrow: return .stepBoard(-1)
      case .rightArrow: return .stepBoard(1)
      case .upArrow: return .edge(false)
      case .downArrow: return .edge(true)
      default: break
      }
    }

    let shifted = modifiers == [.command, .shift]
    guard modifiers == .command || shifted else { return nil }
    let character = key.character
    if shifted {
      if character == "N" || character == "n" { return .newBoard }
      guard quick else { return nil }
      // SwiftUI may deliver the shifted symbol or the underlying digit.
      if let index = shiftedDigits.firstIndex(of: character) {
        return .quick(index + 1, plain: true)
      }
    } else {
      switch character {
      case "[": return .stepBoard(-1)
      case "]": return .stepBoard(1)
      case "0": return .board(0)
      case "e", "E": return .edit
      case "a", "A": return .selectAll
      case "t", "T": return .pause
      default: break
      }
    }
    guard let digit = character.asciiValue, (49...57).contains(digit) else { return nil }
    let number = Int(digit) - 48
    return quick ? .quick(number, plain: shifted) : .board(number)
  }
}
