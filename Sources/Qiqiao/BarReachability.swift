import CoreGraphics

extension BarLayout {
  func reachable(left: CGRect?, right: CGRect?) -> Bool {
    func valid(_ rect: CGRect) -> Bool {
      !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite
        && rect.size.width.isFinite && rect.size.height.isFinite
        && rect.size.width > 0 && rect.size.height > 0
        && rect.maxX.isFinite && rect.maxY.isFinite
        && rect.minX < rect.maxX && rect.minY < rect.maxY
    }

    guard valid(screen), valid(anchor), valid(divider), safe, divider.width >= 20 else {
      return false
    }
    // Collapsing deliberately stretches the divider beyond the display. Only its
    // trailing edge contains the restore control; that whole target must survive.
    let restore = CGRect(
      x: divider.maxX - 20, y: divider.minY, width: 20, height: divider.height)
    guard valid(restore), screen.contains(restore), restore.maxY >= screen.maxY - restore.height
    else { return false }
    if left == nil && right == nil { return true }
    guard let left, let right, valid(left), valid(right),
      screen.contains(left), screen.contains(right),
      left.maxY == screen.maxY, right.maxY == screen.maxY,
      left.minY == right.minY, left.minY > screen.minY, left.maxX < right.minX
    else { return false }

    // Menu windows may be taller than the unobscured strips above the safe area.
    // Each control must fit one strip horizontally, even when they straddle the gap.
    func unobscured(_ rect: CGRect) -> Bool {
      (left.minX <= rect.minX && rect.maxX <= left.maxX)
        || (right.minX <= rect.minX && rect.maxX <= right.maxX)
    }
    return unobscured(anchor) && unobscured(restore)
  }

  /// Whether the status row has only left the display since this layout was
  /// last verified. macOS takes the whole menu bar off the display when it
  /// auto-hides and in full-screen Spaces: the row rises as one piece, or its
  /// windows are ordered out where they were. A display that has not returned
  /// after sleep leaves the same frames with no screen. None of these move one
  /// control against another, so the verified geometry still applies once back.
  func takenOffDisplay(
    anchor: CGRect, divider: CGRect, anchorVisible: Bool, dividerVisible: Bool,
    screen: CGRect?
  ) -> Bool {
    func same(_ current: CGFloat, _ verified: CGFloat) -> Bool { abs(current - verified) <= 0.5 }
    // A single missing control or a new display layout requires fresh validation,
    // even when both frames happen to have moved by the same vertical offset.
    guard anchorVisible == dividerVisible, screen == nil || screen == self.screen else {
      return false
    }
    // Only a shared rise: never a change of width, order or horizontal place.
    guard same(anchor.minX, self.anchor.minX), same(anchor.width, self.anchor.width),
      same(anchor.height, self.anchor.height),
      same(divider.minX, self.divider.minX), same(divider.width, self.divider.width),
      same(divider.height, self.divider.height)
    else { return false }
    let rise = anchor.minY - self.anchor.minY
    guard rise >= -0.5, same(divider.minY - self.divider.minY, rise) else { return false }
    if rise > 0.5 { return rise <= Self.offDisplayRise }
    // Unmoved: only windows ordered out in place, or no display left under them.
    return screen == nil || (!anchorVisible && !dividerVisible)
  }

  // Far above the tallest menu bar, yet well inside any display's height.
  private static let offDisplayRise: CGFloat = 256
}
