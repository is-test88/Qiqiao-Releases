import AppKit

struct ScrollTarget: Equatable {
  let pid: pid_t
  let window: CGWindowID
  let bounds: CGRect

  static func at(_ point: CGPoint, ignoring overlay: CGWindowID? = nil) -> Self? {
    guard
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    for row in list {
      guard let dict = row[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: dict), frame.contains(point),
        let opacity = row[kCGWindowAlpha as String] as? Double, opacity > 0
      else { continue }
      if let overlay, row[kCGWindowNumber as String] as? CGWindowID == overlay,
        row[kCGWindowOwnerPID as String] as? pid_t == getpid() { continue }
      guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
        let number = row[kCGWindowNumber as String] as? CGWindowID,
        row[kCGWindowLayer as String] as? Int == 0
      else { return nil }
      return Self(pid: pid, window: number, bounds: frame)
    }
    return nil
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
  mutating func next(moved: Bool) -> Action {
    if !sent || moved {
      sent = true
      unchanged = 0
      return .advance
    }
    unchanged += 1
    return unchanged >= 3 ? .stop : .wait
  }
  static let tag: Int64 = 0x5149_5343_524C
  static func event(center: CGPoint, height: CGFloat, upward: Bool = false) -> CGEvent? {
    guard let event = PixelScrollEvent.make(vertical: (upward ? 1 : -1) * Int32(min(240, max(16, height / 4))))
    else { return nil }
    event.flags = []
    event.location = center
    event.setIntegerValueField(.eventSourceUserData, value: tag)
    return event
  }
}
