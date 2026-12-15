import CoreGraphics

struct PrivateDividerLayout {
  let inner: CGRect
  let outer: BarLayout
  let left: CGRect?
  let right: CGRect?

  func valid(hidden: Bool) -> Bool {
    // Check adjacent pairs. Using the ordinary divider as the second anchor
    // requires its entire button to fit, even beside a notch.
    let pair = BarLayout(divider: inner, anchor: outer.divider, screen: outer.screen)
    guard outer.reachable(left: left, right: right),
      pair.reachable(left: left, right: right),
      outer.divider.width == 24, outer.anchor.width >= 20,
      inner.maxX <= outer.divider.minX, outer.divider.maxX <= outer.anchor.minX
    else { return false }

    if hidden {
      // Only the trailing restore target remains interactive in this state.
      return inner.width >= outer.screen.width && inner.minX < outer.screen.minX
    }
    guard inner.width == 24, outer.screen.contains(inner) else { return false }
    guard let left, let right else { return true } // reachable rejected partial pairs.
    return (inner.minX >= left.minX && inner.maxX <= left.maxX)
      || (inner.minX >= right.minX && inner.maxX <= right.maxX)
  }
}
