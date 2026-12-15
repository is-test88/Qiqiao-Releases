import Foundation
import Testing

@testable import Qiqiao

@Test func floatingOfferCancelsOnlyItsOwnUncommittedPanel() {
  let target = UUID()
  var offer = ShelfOffer.idle
  #expect(offer.cancel() == nil)
  #expect(offer.begin(target, original: nil) == true)
  offer.finish(UUID())
  #expect(offer.cancel() == .remove(target))
  #expect(offer.cancel() == nil)
}

@Test func floatingOfferRestoresBorrowedFrameWithoutOverwritingItOnRepeat() {
  let target = UUID()
  let original = CGRect(x: -1740, y: -380, width: 188, height: 142)
  var offer = ShelfOffer.idle
  #expect(offer.begin(target, original: original) == true)
  #expect(offer.begin(target, original: .zero) == false)
  #expect(offer.begin(UUID(), original: nil) == false)
  #expect(offer.cancel() == .restore(target, original))
  #expect(offer.cancel() == nil)
}

@Test func floatingOfferFinishedByDropOrManualCloseStaysFinishedUntilDragEnds() {
  let target = UUID()
  for original in [nil, CGRect(x: 120, y: -780, width: 188, height: 142)] {
    var offer = ShelfOffer.idle
    #expect(offer.begin(target, original: original) == true)
    offer.finish(target)
    #expect(offer.begin(target, original: nil) == false)
    #expect(offer.begin(UUID(), original: nil) == false)
    #expect(offer.cancel() == nil)
    #expect(offer.begin(target, original: nil) == true)
    #expect(offer.cancel() == .remove(target))
  }
}

@Test func floatingOfferAvoidsEachTriggerCornerAndPointerOnOffsetScreens() throws {
  let bounds = CGRect(x: -1680, y: -960, width: 1680, height: 960)
  let visible = bounds.insetBy(dx: 4, dy: 10)
  for x in [bounds.minX, bounds.maxX - 24] {
    for y in [bounds.minY, bounds.maxY - 24] {
      let trigger = CGRect(x: x, y: y, width: 24, height: 24)
      let point = CGPoint(x: trigger.midX, y: trigger.midY)
      var occupied: [CGRect] = []
      for _ in 0..<4 {
        let frame = try #require(ShelfPlacement.landing(point, in: visible, avoiding: occupied))
        #expect(visible.contains(frame))
        #expect(!frame.intersects(trigger))
        #expect(!frame.insetBy(dx: -16, dy: -16).contains(point))
        #expect(!occupied.contains(where: { $0.intersects(frame) }))
        occupied.append(frame)
      }
    }
  }
}

@Test func floatingOfferDeclinesWhenNoSafePositionExists() {
  let bounds = CGRect(x: -320, y: 45, width: 320, height: 250)
  let center = CGPoint(x: bounds.midX, y: bounds.midY)
  #expect(ShelfPlacement.landing(center, in: bounds, avoiding: []) == nil)
  #expect(ShelfPlacement.landing(center, in: bounds, avoiding: [bounds]) == nil)
}
