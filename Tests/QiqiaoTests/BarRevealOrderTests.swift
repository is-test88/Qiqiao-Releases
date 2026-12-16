import AppKit
import Testing
@testable import Qiqiao

private func revealFrames(_ ids: [String]) -> [BarPlacement] {
  ids.enumerated().map { index, id in
    BarPlacement(bundle: id, pid: pid_t(index + 1),
      frame: CGRect(x: index * 32, y: 0, width: 28, height: 26))
  }
}

@Test func compactRevealMovesShorterRunAndPreservesBothSides() throws {
  for pinnedCount in 1...5 {
    for ordinaryCount in 1...8 {
      let pinned = ["owner"] + (1..<pinnedCount).map { "pin\($0)" }
      let revealed = (0..<ordinaryCount).map { "app\($0)" }
      let rules = BarRules([
        "arrOfAlwaysDisplay": (["left"] + pinned + ["right"]).map { "\($0) >>> \($0)" },
        "arrOfNormalHidden": revealed.map { "\($0) >>> \($0)" },
      ])
      var order = ["left"] + pinned + revealed + ["right"]
      let expected = ["left"] + revealed + pinned + ["right"]
      for _ in 0..<min(pinnedCount, ordinaryCount) {
        let items = revealFrames(order)
        let goal = BarPlacement.ordered(items, rules: rules, owner: "owner").map(\.bundle)
        #expect(goal == expected)
        let step = try #require(BarPlacement.step(items, desired: goal))
        let moved = order.remove(at: Int(step.source) - 1)
        order.insert(moved, at: Int(step.move.neighbor) - 1)
        #expect(order.filter { revealed.contains($0) } == revealed)
        #expect(order.filter { pinned.contains($0) } == pinned)
      }
      #expect(order == expected)
    }
  }
}

@Test func compactRevealStaleReadsHaveABoundedGracePeriod() {
  var samples = BarPlacementSamples()
  let original = ["owner", "a", "b"]
  #expect(samples.readback(original) == .ready)
  samples.moved(from: original)
  for _ in 0..<3 {
    #expect(samples.readback(original) == .wait)
  }
  #expect(samples.readback(original) == .unchanged)
  let moved = ["a", "b", "owner"]
  #expect(samples.readback(moved) == .ready)
  samples.moved(from: moved)
  #expect(samples.readback(moved) == .wait)
  #expect(samples.readback(original) == .ready)
}
