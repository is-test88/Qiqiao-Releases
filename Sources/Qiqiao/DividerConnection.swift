import AppKit

/// Geometry alone cannot distinguish a replacement status window from its predecessor.
@MainActor struct DividerConnection: Equatable {
  private let button: ObjectIdentifier?
  private let window: ObjectIdentifier?
  private let anchor: ObjectIdentifier?
  private let anchorWindow: ObjectIdentifier?

  init(button: NSButton?, anchor: NSButton?) {
    self.button = button.map(ObjectIdentifier.init)
    window = button?.window.map(ObjectIdentifier.init)
    self.anchor = anchor.map(ObjectIdentifier.init)
    anchorWindow = anchor?.window.map(ObjectIdentifier.init)
  }

  enum Decision { case ready, repair, remove }

  func decision(previous: Self?, interactive: Bool, settled: Bool) -> Decision {
    // A temporarily hidden menu bar still owns its windows.
    guard button != nil, window != nil, anchor != nil, anchorWindow != nil, interactive
    else { return settled ? .remove : .repair }
    return self == previous ? .ready : .repair
  }
}

@MainActor final class DividerDwell {
  private var pending: Task<Void, Never>?

  func cancel() {
    pending?.cancel()
    pending = nil
  }

  func move(eligible: Bool, delay: Duration, fire: @escaping @MainActor () -> Void) {
    guard eligible else { cancel(); return }
    guard pending == nil else { return }
    pending = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard !Task.isCancelled, let self else { return }
      pending = nil
      fire()
    }
  }
}

/// A status button can be reparented without a move notification on its old window.
@MainActor final class DividerAttachment: NSView {
  var changed: (() -> Void)?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    changed?()
  }
}
