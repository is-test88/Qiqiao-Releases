import Foundation

enum ShelfIntentTarget: Equatable, Sendable {
  case current, new, named(String)

  func resolve(in deck: ShelfDeck) throws -> ShelfTarget {
    switch self {
    case .current:
      return .page(deck.selected)
    case .new:
      guard deck.pages.count < ShelfDeck.maxPages else { throw ShelfDeck.Failure.limit }
      return .new
    case .named(let name):
      // Match ShelfDeck's duplicate check so two legal page names never resolve to one target.
      let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !key.isEmpty else { throw ShelfDeck.Failure.name }
      guard let page = deck.pages.first(where: { $0.name.lowercased() == key }) else {
        throw ShelfDeck.Failure.unavailable
      }
      return .page(page.id)
    }
  }

  static func create(_ name: String?, in deck: inout ShelfDeck) throws -> UUID {
    // Stage both steps together. A failed rename must not leave an empty page or move focus.
    var next = deck
    try next.create()
    if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
      let page = next.current
      try next.edit(name: name, pinned: page.pinned, list: page.list, color: page.color)
    }
    deck = next
    return next.selected
  }
}
