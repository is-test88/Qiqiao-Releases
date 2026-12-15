import AppKit

extension DividerClick {
  // Use the release event in the original window, not the live pointer. A hover
  // expansion or a replaced status window can invalidate a queued mouse-up.
  @MainActor static func resolve(
    _ event: NSEvent?, window: NSWindow?, mode: DividerMode, blank: DividerBlankAction,
    layout: BarLayout?, left: CGRect?, right: CGRect?, lastHover: TimeInterval?
  ) -> Self {
    let base = route(event?.type, flags: event?.modifierFlags ?? [])
    guard let event else { return base }
    guard let window, event.window === window else { return .ignore }
    guard base == .toggle, event.type == .leftMouseUp else { return base }
    // A dwell and the immediately following release are one request to reveal.
    if mode == .expanded, let lastHover, event.timestamp <= lastHover + 0.25 { return .ignore }
    let point = window.convertPoint(toScreen: event.locationInWindow)
    let frame = window.frame
    guard point.x >= frame.minX, point.x < frame.maxX, point.y >= frame.minY, point.y <= frame.maxY
    else { return .ignore }
    if mode == .expanded { return .toggle }
    guard mode == .collapsed else { return .ignore }
    // Always preserve the arrow as a way back, even while a layout is settling.
    if point.x >= frame.maxX - 24 { return .toggle }
    guard let layout, layout.divider == frame, layout.containsBlank(point, left: left, right: right)
    else { return .ignore }
    switch blank {
    case .expand: return .toggle
    case .hold: return .hold
    case .ignore: return .ignore
    }
  }
}
