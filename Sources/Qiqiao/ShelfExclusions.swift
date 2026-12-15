import Foundation
import Observation

@MainActor @Observable final class ShelfExclusions {
  private let key: String
  private let clipboard: Bool
  private let defaults: UserDefaults
  @ObservationIgnored var changed: () -> Void = {}
  private(set) var identifiers: [String] = []
  private(set) var invalid = false

  init(defaults: UserDefaults = .standard, clipboard: Bool = false) {
    self.clipboard = clipboard
    key = clipboard ? "clipExcluded.v1" : "shelf.trigger.exclusions.v1"
    self.defaults = defaults
    guard let raw = defaults.object(forKey: key) else { return }
    // Never silently discard a damaged exclusion and start observing that app.
    guard let values = raw as? [String], values.allSatisfy(Self.valid) else {
      invalid = true
      return
    }
    var seen = Set<String>()
    identifiers = values.filter { seen.insert($0.lowercased()).inserted }
  }

  func allows(_ id: String?) -> Bool {
    guard !invalid else { return false }
    if !clipboard && identifiers.isEmpty { return true }
    guard let id, Self.valid(id) else { return false }
    if clipboard {
      // The built-in filter is independent of user preferences, including after a reset.
      let source = id.lowercased()
      if ["1password", "bitwarden", "com.apple.passwords", "keepass"].contains(
        where: source.contains)
      {
        return false
      }
    }
    return !contains(id)
  }

  @discardableResult
  func add(_ id: String) -> Bool {
    guard !invalid, Self.valid(id), !contains(id) else { return false }
    identifiers.append(id)
    save()
    return true
  }

  func remove(_ id: String) {
    guard !invalid, Self.valid(id), contains(id) else { return }
    identifiers.removeAll { $0.caseInsensitiveCompare(id) == .orderedSame }
    save()
  }

  func clear() {
    guard invalid || !identifiers.isEmpty else { return }
    identifiers = []
    invalid = false
    save()
  }

  private func contains(_ id: String) -> Bool {
    identifiers.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
  }

  private func save() {
    if identifiers.isEmpty {
      defaults.removeObject(forKey: key)
    } else {
      defaults.set(identifiers, forKey: key)
    }
    changed()
  }

  private nonisolated static func valid(_ id: String) -> Bool {
    guard !id.isEmpty, !id.hasPrefix("."), !id.hasSuffix("."), !id.contains("..") else {
      return false
    }
    return id.utf8.allSatisfy {
      switch $0 {
      case 48...57, 65...90, 97...122, 45, 46, 95: true
      default: false
      }
    }
  }
}
