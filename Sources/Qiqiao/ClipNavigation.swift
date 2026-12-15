import Foundation

struct ClipVersion: Equatable {
  let id: UUID
  let created: Date
  init(_ item: Clip) {
    id = item.id
    created = item.created
  }
  func matches(_ item: Clip) -> Bool {
    item.id == id && item.created == created && !item.expired(at: Date())
  }
}

enum ClipNavigation {
  static func index(_ current: Int, step: Int, count: Int) -> Int? {
    guard (0..<count).contains(current), step == 1 || step == -1 else { return nil }
    return min(count - 1, max(0, current + step))
  }
  static func cards(_ defaults: UserDefaults = .standard) -> Bool {
    defaults.string(forKey: "clip.layout.v1") != "list"
  }
  static func save(cards: Bool, to defaults: UserDefaults = .standard) {
    defaults.set(cards ? "cards" : "list", forKey: "clip.layout.v1")
  }
}

extension ClipPage {
  func index(of version: ClipVersion, for current: ClipRequest, entries: [Clip]) -> Int? {
    rows(for: current, entries: entries).firstIndex(where: version.matches)
  }
}
