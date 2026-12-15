import AppKit
import SwiftUI

struct ShelfPasteView: NSViewRepresentable {
  let model: Model
  @Binding var targeted: Bool

  static func enabled(_ model: Model) -> Bool {
    !model.configuring && model.tab != .paste && !model.settings && model.query.isEmpty
      && !model.wheel.showingEditor && model.shelfPreferences == nil
      && !(model.tab == .windows && model.cycleRules.editing)
      && !(model.tab == .capture && model.editingFeedback)
      && model.acceptsShelfFiles && !model.shelfArchiveBlocked
  }

  func makeNSView(context: Context) -> Destination {
    let view = Destination()
    view.registerForDraggedTypes(ShelfContentBoard.types)
    return view
  }

  func updateNSView(_ view: Destination, context: Context) {
    view.model = model
    view.highlight = { targeted = $0 }
  }

  static func dismantleNSView(_ view: Destination, coordinator: ()) {
    view.highlight = nil
    view.model = nil
    view.unregisterDraggedTypes()
    view.clear()
  }

  final class Destination: NSView {
    weak var model: Model?
    var highlight: ((Bool) -> Void)?

    private struct Offer: Equatable {
      let sequence: Int
      let board: NSPasteboard.Name
      let version: Int
      let page: UUID
      let model: ObjectIdentifier
      let window: ObjectIdentifier
    }

    private var offer: Offer?
    private var consumed: Int?

    // A transparent full-panel overlay must never become the ordinary input target.
    override func hitTest(_ point: NSPoint) -> NSView? {
      switch NSApp.currentEvent?.type {
      case nil, .appKitDefined, .systemDefined, .applicationDefined, .periodic, .leftMouseDragged:
        break
      default: return nil
      }
      guard let model, ShelfPasteView.enabled(model), let superview else { return nil }
      if let editor = window?.firstResponder as? NSTextView,
        editor.visibleRect.contains(editor.convert(point, from: superview))
      {
        return nil
      }
      return super.hitTest(point)
    }

    private func candidate(_ sender: NSDraggingInfo) -> Offer? {
      guard let model, let window, ShelfPasteView.enabled(model),
        sender.draggingSequenceNumber != consumed, sender.draggingSource == nil,
        sender.draggingSourceOperationMask.contains(.copy),
        sender.draggingDestinationWindow == nil || sender.draggingDestinationWindow === window,
        model.deck.pages.contains(where: { $0.id == model.deck.selected })
      else { return nil }
      let board = sender.draggingPasteboard
      return Offer(
        sequence: sender.draggingSequenceNumber, board: board.name, version: board.changeCount,
        page: model.deck.selected, model: ObjectIdentifier(model), window: ObjectIdentifier(window))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      clear()
      guard let initial = candidate(sender), ShelfContentBoard.canRead(sender.draggingPasteboard),
        candidate(sender) == initial
      else { return [] }
      offer = initial
      highlight?(true)
      return .copy
    }

    private func valid(_ sender: NSDraggingInfo) -> Bool {
      guard let offer, offer.sequence == sender.draggingSequenceNumber else { return false }
      guard candidate(sender) == offer else {
        clear()
        return false
      }
      return true
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      valid(sender) ? .copy : []
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { valid(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard valid(sender), let offer, let model else { return false }
      let board = sender.draggingPasteboard
      consumed = offer.sequence
      clear()
      guard board.name == offer.board, board.changeCount == offer.version else { return false }
      return model.acceptShelfDrop(board, to: .page(offer.page), activate: true)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
      if sender == nil || sender?.draggingSequenceNumber == offer?.sequence { clear() }
    }

    override func draggingEnded(_ sender: NSDraggingInfo) { draggingExited(sender) }

    func clear() {
      guard offer != nil else { return }
      offer = nil
      highlight?(false)
    }
  }
}
