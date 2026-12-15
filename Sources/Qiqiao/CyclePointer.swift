import AppKit

enum CyclePointerMode: String, CaseIterable, Sendable {
  case off, acrossDisplays, always

  var label: String {
    switch self {
    case .off: "不移动"
    case .acrossDisplays: "仅跨屏"
    case .always: "每次切换"
    }
  }
}

// Read only the front of the visible stack. Never infer a window from its title,
// or use the switcher's (possibly stale) cached preview geometry.
struct CyclePointerSample: Equatable, Sendable {
  let surface: WindowSurface
  let destination: CGPoint

  static func resolve(
    rows: [[String: Any]], pid: pid_t, focused: CGRect?, displays: [CGRect],
    pointer: CGPoint, mode: CyclePointerMode
  ) -> Self? {
    var overlays: [CGRect] = []
    for row in rows {
      guard let layer = row[kCGWindowLayer as String] as? Int,
        let alpha = row[kCGWindowAlpha as String] as? Double, alpha.isFinite
      else { return nil }
      if alpha <= 0 || layer < 0 { continue }
      guard let dict = row[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: dict), !frame.isNull, !frame.isInfinite
      else { return nil }
      if frame.isEmpty { continue }
      if layer > 0 {
        // A floating inspector on a second display may itself have the focus.
        if focused == nil, row[kCGWindowOwnerPID as String] as? pid_t == pid { return nil }
        overlays.append(frame)
        continue
      }
      guard pid > 0, row[kCGWindowOwnerPID as String] as? pid_t == pid,
        let number = row[kCGWindowNumber as String] as? CGWindowID, number != kCGNullWindowID,
        focused == nil || focused == frame,
        let point = CyclePointerGeometry.destination(
          window: frame, displays: displays, pointer: pointer, mode: mode),
        !overlays.contains(where: { $0.contains(point) })
      else { return nil }
      return Self(surface: WindowSurface(number: number, pid: pid, bounds: frame), destination: point)
    }
    return nil
  }
}

@MainActor struct CyclePointer {
  private(set) static var revision = UUID()

  private let token: UUID
  private let mode: CyclePointerMode
  private let origin: CGPoint
  private let initialApp: pid_t?
  private let events: [UInt32]

  // Aggregate counters detect a click or a move away and back between samples.
  // No input monitor or event contents are needed.
  private static var counts: [UInt32] {
    let types: [CGEventType] = [
      .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
      .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
    ]
    return types.map { CGEventSource.counterForEventType(.combinedSessionState, eventType: $0) }
  }
  private let deadline: ContinuousClock.Instant

  // A restore can still be polling when a new selection starts. Cancel the
  // actual operation so it cannot issue a delayed AXRaise for the old window.
  private static var pendingWindow: Task<Void, Never>?

  static func track(_ task: Task<Void, Never>, selection: UUID) {
    guard selection == revision else { task.cancel(); return }
    pendingWindow = task
  }

  static func cancel() {
    revision = UUID()
    pendingWindow?.cancel()
    pendingWindow = nil
  }

  static func begin(bar: Bool) -> Self? {
    cancel()
    guard !bar else { return nil }
    let mode = CycleAppearance.load().pointer
    guard mode != .off, NSEvent.pressedMouseButtons == 0 else { return nil }
    return Self(
      token: revision, mode: mode, origin: position,
      initialApp: NSWorkspace.shared.frontmostApplication?.processIdentifier,
      events: counts, deadline: .now.advanced(by: .milliseconds(600)))
  }

  private static var position: CGPoint {
    quartz(NSEvent.mouseLocation)
  }

  private static func quartz(_ point: CGPoint) -> CGPoint {
    CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
  }

  private var current: Bool {
    !Task.isCancelled && token == Self.revision && ContinuousClock.now < deadline
      && NSEvent.pressedMouseButtons == 0 && Self.position == origin && Self.counts == events
  }

  func follow(_ row: Target, application: Bool, desktop: Desktop) async {
    guard let launch = row.launched else { return }
    var previous: CyclePointerSample?
    var arrived = false
    for _ in 0..<8 {
      try? await Task.sleep(for: .milliseconds(40))
      guard current, let front = NSWorkspace.shared.frontmostApplication else { return }
      if front.processIdentifier != row.pid {
        guard !arrived, front.processIdentifier == initialApp else { return }
        continue
      }
      arrived = true
      let focus = application ? nil : await desktop.focusedFrame(row)
      if !application && focus == nil {
        guard previous == nil else { return }
        continue
      }
      guard current,
        let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == row.pid,
        app.processStartDate == launch, !app.isTerminated, !app.isHidden,
        (app.bundleIdentifier ?? "") == row.bundle,
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
          as? [[String: Any]]
      else { return }
      let displays = NSScreen.screens.map { screen in
        let rect = screen.visibleFrame
        return CGRect(origin: Self.quartz(CGPoint(x: rect.minX, y: rect.maxY)), size: rect.size)
      }
      guard let sample = CyclePointerSample.resolve(
        rows: rows, pid: row.pid, focused: focus, displays: displays, pointer: origin, mode: mode)
      else { return }
      if sample == previous {
        guard CycleAppearance.load().pointer == mode, app.isActive, current else { return }
        Self.cancel()
        _ = CGWarpMouseCursorPosition(sample.destination)
        return
      }
      previous = sample
    }
  }
}
