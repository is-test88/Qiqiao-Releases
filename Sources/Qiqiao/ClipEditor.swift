import SwiftUI

/// One in-memory editor per panel. Keep committed edits across view replacement, never a
/// rendered bitmap, a pending task, or a second copy of the pasteboard history.
@MainActor enum ClipEditor {
  @MainActor @Observable final class Copy<Edits> {
    let source: Clip
    var edits: Edits
    @ObservationIgnored var selection: NSRange?
    init(_ source: Clip, _ edits: Edits) {
      self.source = source
      self.edits = edits
    }
  }

  case text(Copy<ClipDraft>)
  case image(Copy<ImageEdits>)
  case board(BoardDraft)

  var hasChanges: Bool {
    switch self {
    case .text(let copy): return copy.edits.changed || copy.edits.isColor != copy.edits.startedAsColor
    case .image(let copy): return copy.edits.current != .init()
    case .board(let draft):
      return draft.name != (draft.board?.name ?? "") || draft.tint != (draft.board?.tint ?? .orange)
        || draft.position != draft.initialPosition
    }
  }

  init?(copy item: Clip) {
    if ClipImage.supports(item) {
      self = .image(Copy(item, ImageEdits()))
    } else if let draft = ClipDraft(item) {
      self = .text(Copy(item, draft))
    } else {
      return nil
    }
  }

  func valid(in history: History) -> Bool {
    // A repeat copy of identical bytes can move the entry and refresh its creation date.
    // Conversely, replacement during import can keep both ID and date but change its bytes.
    func unchanged(_ source: Clip) -> Bool {
      guard let item = history.entries.first(where: { $0.id == source.id }) else { return false }
      return !item.expired(at: .now) && item.parts == source.parts
    }
    switch self {
    case .text(let copy): return unchanged(copy.source)
    case .image(let copy): return unchanged(copy.source)
    case .board(let draft):
      if let board = draft.board, !history.boards.contains(board) { return false }
      if let item = draft.item { return unchanged(item) }
      return true
    }
  }
}
