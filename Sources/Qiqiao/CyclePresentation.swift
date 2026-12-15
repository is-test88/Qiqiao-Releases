import CoreGraphics

/// One instance per switching session. Repeated Tab presses do not restart the delay.
struct CyclePresentation {
  private let delay: Duration
  private let fades: Bool
  private var opacity: CGFloat = 0

  init(delay: CycleDelay, animated: Bool, reduced: Bool) {
    self.delay = .milliseconds(delay.rawValue)
    fades = animated && !reduced
  }

  mutating func frame(
    elapsed: Duration, held: Bool, searching: Bool
  ) -> (visible: Bool, opacity: CGFloat) {
    if searching {
      opacity = 1
    } else if held && elapsed >= delay && opacity < 1 {
      // Start with a visible frame even when a tick lands exactly on the threshold.
      let progress = min(1, (elapsed - delay) / Duration.milliseconds(90))
      opacity = fades ? max(opacity, 0.12 + 0.88 * CGFloat(progress)) : 1
    }
    // While waiting for the catalog after release, preserve the last presented frame.
    return (opacity > 0, opacity)
  }
}
