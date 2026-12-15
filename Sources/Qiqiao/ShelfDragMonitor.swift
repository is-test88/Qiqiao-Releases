import AppKit

@MainActor final class ShelfDragMonitor {
  private weak var host: Host?
  private var events: Any?
  private var baseline: Int?
  private var timer: Timer?
  private var cleanup: Task<Void, Never>?
  private var session: ShelfDragSession?
  private var intent = ShelfDragIntent()
  private lazy var board = NSPasteboard(name: .drag)

  func configure(_ host: Host) {
    stop()
    guard host.model.shelfTriggers.enabled else { return }
    self.host = host
    events = NSEvent.addGlobalMonitorForEvents(matching: [
      .leftMouseDown, .leftMouseDragged, .leftMouseUp,
    ]) {
      [weak self] event in
      MainActor.assumeIsolated { self?.receive(event.type) }
    }
    if events == nil { host.model.say("无法观察拖动，可从架名菜单手动悬浮") }
  }

  func stop() {
    if let events { NSEvent.removeMonitor(events) }
    events = nil
    cancel()
    host = nil
  }

  func cancel() {
    baseline = nil
    timer?.invalidate()
    timer = nil
    session = nil
    intent = ShelfDragIntent()
    cleanup?.cancel()
    cleanup = nil
    host?.floats.cancelOffer()
  }

  private func allowsFrontmost(_ host: Host) -> Bool {
    host.model.shelfTriggers.permitsSource(
      NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
  }

  private func receive(_ type: NSEvent.EventType) {
    guard let host else { return }
    switch type {
    case .leftMouseDown:
      cancel()
      guard host.model.acceptsShelfFiles, !host.switcher.isCycling, allowsFrontmost(host) else {
        return
      }
      baseline = board.changeCount
    case .leftMouseDragged:
      guard let baseline, timer == nil else { return }
      self.baseline = nil
      // A click in a background window can activate its owner after mouse-down.
      guard allowsFrontmost(host) else { return }
      session = ShelfDragSession(
        baseline: baseline, page: host.model.deck.selected,
        start: ProcessInfo.processInfo.systemUptime)
      let ticker = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.tick() }
      }
      timer = ticker
      RunLoop.main.add(ticker, forMode: .common)
      tick()
    case .leftMouseUp: finish()
    default: break
    }
  }

  private func finish() {
    baseline = nil
    guard let drag = session else { return }
    timer?.invalidate()
    timer = nil
    session = nil
    intent = ShelfDragIntent()
    guard drag.offered else { return }
    // The global mouse-up can be delivered before the destination's drop callback.
    cleanup = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled else { return }
      // Let the receiver finish explaining a refused drop before restoring its frame.
      await self?.host?.floats.rejectionFeedback?.value
      guard !Task.isCancelled else { return }
      self?.host?.floats.cancelOffer()
    }
  }

  private func tick() {
    guard let host, let drag = session else { return }
    let model = host.model
    let settings = model.shelfTriggers
    let now = ProcessInfo.processInfo.systemUptime
    let pressed = NSEvent.pressedMouseButtons & 1 != 0
    guard pressed else {
      finish()
      return
    }
    let revision = board.changeCount
    let eligible =
      model.acceptsShelfFiles && !host.switcher.isCycling && NSApp.modalWindow == nil
      && model.deck.selected == drag.page && settings.enabled
    switch session?.step(revision: revision, time: now, pressed: pressed, eligible: eligible) {
    case .finish:
      cancel()
      return
    case .wait, nil: return
    case .inspect:
      guard ShelfDragGate.accepts(board, since: drag.baseline), board.changeCount == revision else {
        return
      }
      session?.validate(revision)
    case .sample: break
    }
    let point = NSEvent.mouseLocation
    let screens = NSScreen.screens
    guard
      intent.sample(
        point: point, frames: screens.map(\.frame),
        modifiers: NSEvent.modifierFlags, time: now, settings: settings,
        areas: { frame in
          guard let screen = screens.first(where: { $0.frame == frame }) else { return (nil, nil) }
          return (screen.auxiliaryTopLeftArea, screen.auxiliaryTopRightArea)
        })
    else { return }
    if host.floats.offer(drag.page, host: host, at: point) {
      session?.didOffer()
    } else {
      intent = ShelfDragIntent()
    }
  }
}

// One continuous motion must stay on the same display and outside switcher chords.
struct ShelfDragIntent {
  private var gesture = ShelfGesture()
  private var notch = ShelfNotch()
  private var corner = ShelfCorner()
  private var screen: CGRect?

  @MainActor mutating func sample(
    point: CGPoint, frames: [CGRect], modifiers: NSEvent.ModifierFlags,
    time: TimeInterval, settings: ShelfTriggerSettings,
    areas: (CGRect) -> (CGRect?, CGRect?) = { _ in (nil, nil) }
  ) -> Bool {
    let flags = modifiers.intersection([.shift, .control, .option, .command])
    guard flags.isEmpty || flags == .shift,
      let frame = frames.first(where: { $0.contains(point) })
        ?? frames.first(where: { $0.insetBy(dx: -0.5, dy: -0.5).contains(point) })
    else {
      self = Self()
      return false
    }
    if screen != frame {
      self = Self()
      screen = frame
    }
    let trigger = gesture.sample(
      point: point, time: time, shiftOnly: flags == .shift,
      sensitivity: settings.sensitivity, allowShift: settings.shift, allowShake: settings.shake)
    let inCorner = corner.sample(point, screen: frame, corner: settings.corner, time: time)
    if settings.notch {
      let (left, right) = areas(frame)
      if notch.sample(point, frame: frame, left: left, right: right, time: time) { return true }
    }
    return trigger != nil || inCorner
  }
}
