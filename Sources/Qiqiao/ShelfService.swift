import AppKit

enum ShelfService {
  case current, new

  func target(selected: UUID) -> ShelfTarget {
    self == .new ? .new : .page(selected)
  }

  @MainActor func perform(model: Model, board: NSPasteboard, show: () -> Void) -> String? {
    let selected = model.deck.selected
    return perform(
      selected: selected, restoring: model.shelfStorage.restoring, busy: !model.acceptsShelfFiles,
      read: {
        let (_, files) = try model.withShelfDestination(target(selected: selected)) {
          try ShelfIntake.files(from: board)
        }
        return files
      },
      add: { model.add($0, to: $1) ? nil : model.note }, show: show)
  }

  // Finder needs a result before the service method returns. Never retain the
  // caller's pasteboard or queue changes against a partially restored deck.
  @MainActor func perform(
    selected: UUID, restoring: Bool, busy: Bool,
    read: () throws -> [URL], add: ([URL], ShelfTarget) -> String?, show: () -> Void
  ) -> String? {
    guard !restoring else { return "正在恢复暂存架，请稍后重试" }
    guard !busy else { return ShelfIntakeError.busy.rawValue }
    do {
      let files = try read()
      if let error = add(files, target(selected: selected)) { return error }
      show()
      return nil
    } catch let error as ShelfIntakeError {
      return error.rawValue
    } catch let error as ShelfDeck.Failure {
      return error.rawValue
    } catch {
      return ShelfIntakeError.unavailable.rawValue
    }
  }
}
