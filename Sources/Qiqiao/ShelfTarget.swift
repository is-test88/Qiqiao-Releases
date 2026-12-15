import AppKit

enum ShelfTarget: Equatable, Sendable {
  case page(UUID)
  case new
}

extension Model {
  var shelfArchiveBlocked: Bool {
    shelfStorage.locked || (shelfStorage.enabled && !shelfStorage.error.isEmpty)
  }

  var acceptsShelfFiles: Bool {
    contentTask == nil && shelfAvailable
  }

  var shelfAvailable: Bool {
    !shelfStorage.restoring && !busy && editing == nil && !reading.active
      && !imageJob.active && !editingShelfName
  }

  @discardableResult
  func add(_ urls: [URL], to target: ShelfTarget, activate: Bool = true, floatOnSuccess: Bool = false) -> Bool {
    guard !shelfArchiveBlocked else {
      reportShelfIssue(ShelfIntakeError.archive.rawValue)
      return false
    }
    guard acceptsShelfFiles else {
      say(ShelfIntakeError.busy.rawValue)
      return false
    }
    guard !urls.isEmpty, urls.allSatisfy(ShelfIntake.local) else {
      say(ShelfIntakeError.unavailable.rawValue)
      return false
    }

    // Stage the complete change so a failed intake cannot leave an empty page or change focus.
    var next = deck
    do {
      switch target {
      case .page(let id): try next.select(id)
      case .new: try next.create()
      }
      let result = next.shelf.receive(urls, retained: deck.snapshot.accesses)
      if result.added > 0 {
        shelfIntakeIssue = nil
        let destination = next.selected
        if !activate { try next.select(deck.selected) }
        deck = next
        if floatOnSuccess { floatShelf(destination) }
        if activate {
          shelfPreferences = nil
          select(.shelf)
        }
      }
      if result.unavailable > 0 {
        let prefix = result.added > 0 ? "已加入 \(result.added) 项，" : ""
        say(prefix + "\(result.unavailable) 项无法读取，请点＋重新选择")
      } else {
        say(result.added > 0 ? "已加入 \(result.added) 项" : "没有新增文件")
      }
      return result.added > 0
    } catch {
      say(error.localizedDescription)
      return false
    }
  }
}
