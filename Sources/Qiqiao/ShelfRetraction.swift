import AppKit

// Owned by one floating window. An old drag or deadline cannot dismiss its replacement.
@MainActor final class ShelfRetraction {
  struct State: Equatable {
    let pinned: Bool
    let files: [URL]
    let missing: Set<URL>
    let afterCopy: Bool
    let delay: Int

    @MainActor init(_ page: ShelfDeck.Page, _ settings: ShelfAutoHide) {
      pinned = page.pinned
      files = page.shelf.urls
      missing = page.shelf.missing
      afterCopy = settings.afterCopy
      delay = settings.delay
    }
  }

  private var state: State?
  private var deadline: Task<Void, Never>?
  private var outgoing = false
  private var copyEligible = false
  private var over = false
  private var incoming = false
  private var offered = false
  var busy: () -> Bool = { false }
  var hide: () -> Void = {}
  private let wait: @Sendable (Int) async throws -> Void

  init(
    wait: @escaping @Sendable (Int) async throws -> Void = {
      try await Task.sleep(for: .seconds($0))
    }
  ) {
    self.wait = wait
  }

  func update(_ newState: State) {
    guard newState != state else { return }
    state = newState
    copyEligible = false
    restart()
  }

  func invalidate() {
    state = nil
    copyEligible = false
    deadline?.cancel()
    deadline = nil
    hide = {}
    busy = { false }
  }

  func pointer(_ inside: Bool) {
    over = inside
    restart()
  }

  func receiving(_ active: Bool) {
    incoming = active
    restart()
  }

  func present(temporary: Bool) {
    offered = temporary
    copyEligible = false
    restart()
  }

  func drag(_ began: Bool, _ operation: NSDragOperation) {
    guard began != outgoing else { return }
    outgoing = began
    if began {
      copyEligible = state?.afterCopy == true && state?.pinned == false && !offered
    } else {
      let shouldHide = copyEligible && operation == .copy && !incoming && !offered
      copyEligible = false
      if shouldHide {
        deadline?.cancel()
        hide()
        return
      }
    }
    restart()
  }

  private func restart() {
    deadline?.cancel()
    deadline = nil
    guard let state, state.delay > 0, !state.pinned, !over, !outgoing, !incoming, !offered else {
      return
    }
    deadline = Task { [weak self, wait, delay = state.delay] in
      do { try await wait(delay) } catch { return }
      guard !Task.isCancelled, let self else { return }
      if busy() { restart() } else { hide() }
    }
  }
}
