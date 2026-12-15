import Testing

@testable import Qiqiao

@Test func cycleQuickReleaseNeverRevealsDelayedPanel() {
  for delay in CycleDelay.allCases {
    var presentation = CyclePresentation(delay: delay, animated: true, reduced: false)
    if delay != .instant {
      let early = presentation.frame(
        elapsed: .milliseconds(delay.rawValue - 1), held: true, searching: false)
      #expect(!early.visible && early.opacity == 0)
    }
    for time in [delay.rawValue, 850] {
      let released = presentation.frame(elapsed: .milliseconds(time), held: false, searching: false)
      #expect(!released.visible && released.opacity == 0)
    }
  }
}

@Test func cycleFadeStartsAfterDelayAndPreservesVisibleFrameOnRelease() {
  for delay in CycleDelay.allCases {
    var presentation = CyclePresentation(delay: delay, animated: true, reduced: false)
    let start = Duration.milliseconds(delay.rawValue)
    let initial = presentation.frame(elapsed: start, held: true, searching: false)
    #expect(initial.visible && initial.opacity > 0 && initial.opacity < 1)
    let mid = presentation.frame(elapsed: start + .milliseconds(45), held: true, searching: false)
    #expect(mid.visible && mid.opacity > initial.opacity && mid.opacity < 1)
    var waiting = presentation
    let released = waiting.frame(elapsed: .seconds(1), held: false, searching: false)
    #expect(released.visible && released.opacity == mid.opacity)
    let final = presentation.frame(elapsed: start + .milliseconds(90), held: true, searching: false)
    #expect(final.visible && final.opacity == 1)
  }
}

@Test func cycleSearchIsImmediateAndDoesNotFadeAgain() {
  var presentation = CyclePresentation(delay: .long, animated: true, reduced: false)
  let search = presentation.frame(elapsed: .zero, held: false, searching: true)
  #expect(search.visible && search.opacity == 1)
  let resumed = presentation.frame(elapsed: .milliseconds(410), held: true, searching: false)
  #expect(resumed.visible && resumed.opacity == 1)
}

@Test func cycleMotionPreferencesKeepDelayButSkipFade() {
  for (animated, reduced) in [(true, true), (false, true), (false, false)] {
    var presentation = CyclePresentation(delay: .normal, animated: animated, reduced: reduced)
    let early = presentation.frame(elapsed: .milliseconds(199), held: true, searching: false)
    #expect(!early.visible && early.opacity == 0)
    let shown = presentation.frame(elapsed: .milliseconds(200), held: true, searching: false)
    #expect(shown.visible && shown.opacity == 1)
  }
}
