import AppKit

struct ScrollTarget: Equatable {
  let pid: pid_t
  let window: CGWindowID
  let bounds: CGRect

  @MainActor static func at(_ point: CGPoint, ignoring overlays: Set<CGWindowID>) -> Self? {
    guard point.x.isFinite, point.y.isFinite else { return nil }
    let location = CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
    // Screen-wide compositor and Dock layers can cover every pixel without
    // receiving any clicks. Ask AppKit which window actually accepts input.
    var hit = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
    for _ in overlays {
      guard let id = CGWindowID(exactly: hit), overlays.contains(id),
        NSApp.window(withWindowNumber: hit)?.ignoresMouseEvents == true else { break }
      hit = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: hit)
    }
    guard let id = CGWindowID(exactly: hit), id != 0, !overlays.contains(id),
      let list = CGWindowListCopyWindowInfo([.optionIncludingWindow, .excludeDesktopElements], id)
        as? [[String: Any]] else { return nil }
    return resolve(at: point, hit: id, in: list)
  }

  static func resolve(at point: CGPoint, hit: CGWindowID, in list: [[String: Any]]) -> Self? {
    // An unrecognized hit must stop the driver, never fall through to the
    // next window. Recheck the window ID, owner and bounds on every pulse.
    guard hit != 0, let row = list.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == hit }),
      row[kCGWindowIsOnscreen as String] as? Bool == true,
      row[kCGWindowLayer as String] as? Int == 0,
      let opacity = row[kCGWindowAlpha as String] as? Double, opacity > 0,
      let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid > 0, pid != getpid(),
      let dict = row[kCGWindowBounds as String] as? NSDictionary,
      let frame = CGRect(dictionaryRepresentation: dict), frame.contains(point)
    else { return nil }
    return Self(pid: pid, window: hit, bounds: frame)
  }
}

// Only for new output events. Input timestamps identify physical devices and must stay intact.
enum PixelScrollEvent {
  static func make(vertical: Int32, horizontal: Int32? = nil) -> CGEvent? {
    guard let event = CGEvent(
      scrollWheelEvent2Source: nil, units: .pixel, wheelCount: horizontal == nil ? 1 : 2,
      wheel1: vertical, wheel2: horizontal ?? 0, wheel3: 0)
    else { return nil }
    // Zero timestamps keep successive pulses in the same axis-locked SwiftUI gesture.
    event.timestamp = DispatchTime.now().uptimeNanoseconds
    return event
  }
}

struct ScrollDriver {
  enum Action { case advance, wait, stop }
  private var unchanged = 0
  private var sent = false
  private var confirmed = false
  private(set) var lineMode = false
  mutating func next(moved: Bool) -> Action {
    if !sent || moved {
      if sent && moved { confirmed = true }
      sent = true
      unchanged = 0
      return .advance
    }
    unchanged += 1
    // Some embedded chat views ignore precise wheel events. Try one
    // small, targeted notch only before any motion is confirmed. Never
    // repeat the probe at the end of a page or across a broken seam.
    if unchanged == 2 && !confirmed && !lineMode {
      lineMode = true
      unchanged = 0
      return .advance
    }
    return unchanged >= 3 ? .stop : .wait
  }
  static let tag: Int64 = 0x5149_5343_524C

  /// AppKit discards wheel events sent directly to a PID with windowNumber 0.
  /// Let WindowServer assign the window at the verified point. Recheck the
  /// original hit in the same main-actor turn as the post.
  @MainActor static func post(_ event: CGEvent, to target: ScrollTarget,
                             current: () -> ScrollTarget?) -> Bool {
    let point = event.location
    guard event.type == .scrollWheel, target.bounds.contains(point),
      event.getIntegerValueField(.eventTargetUnixProcessID) == Int64(target.pid),
      event.getIntegerValueField(.eventSourceUserData) == tag,
      NSEvent.pressedMouseButtons == 0, let origin = CGEvent(source: nil)?.location,
      current() == target else { return false }
    let moves = CGEventSource.counterForEventType(.hidSystemState, eventType: .mouseMoved)
    event.post(tap: .cgSessionEventTap)
    guard origin != point else { return true }
    // Delivery can also relocate the pointer. Restore it only if the posted
    // pulse moved it to this point and the user has not touched the mouse.
    // A cancelled capture must still let the last pulse settle.
    Task { @MainActor in
      let deadline = ContinuousClock.now + .milliseconds(40)
      while ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(2))
        guard ContinuousClock.now < deadline, NSEvent.pressedMouseButtons == 0,
          CGEventSource.counterForEventType(.hidSystemState, eventType: .mouseMoved) == moves,
          let location = CGEvent(source: nil)?.location else { return }
        if location == origin { continue }
        if location == point { CGWarpMouseCursorPosition(origin) }
        return
      }
    }
    return true
  }

  static func event(center: CGPoint, height: CGFloat, upward: Bool = false,
                    target: ScrollTarget? = nil, lineMode: Bool = false) -> CGEvent? {
    guard height.isFinite, height > 0, center.x.isFinite, center.y.isFinite else { return nil }
    let direction: Int32 = upward ? 1 : -1
    let wheel = lineMode
      ? CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                wheel1: direction, wheel2: 0, wheel3: 0)
      : PixelScrollEvent.make(vertical: direction * Int32(min(240, max(16, height / 4))))
    guard let event = wheel else { return nil }
    if lineMode { event.timestamp = DispatchTime.now().uptimeNanoseconds }
    event.flags = []
    event.location = center
    if let target {
      // Mouse-only window fields do not route scroll events.
      guard target.pid > 0, target.window != 0, target.bounds.contains(center) else { return nil }
      event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(target.pid))
    }
    event.setIntegerValueField(.eventSourceUserData, value: tag)
    return event
  }
}
