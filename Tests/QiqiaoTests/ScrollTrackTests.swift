import Foundation
import Testing

@testable import Qiqiao

@Test func pinZoomUsesTheViewportAfterBothRailsAppear() {
  let available = CGSize(width: 640, height: 412)
  let size = CGSize(width: 917, height: 824)
  let rails = ScrollRails([.horizontal, .vertical], available: available, extent: size)
  #expect(rails.viewport == CGSize(width: 626, height: 398))
  for width: CGFloat in [458.5, 459] {
    let before = CGRect(x: -90, y: 0, width: 640, height: 412)
    #expect(rails.zoomOrigin(from: CGSize(width: width, height: 412), visible: before, to: size)
      == CGPoint(x: 145.5, y: 213))
  }
  let panned = CGRect(x: 291, y: 426, width: 626, height: 398)
  #expect(rails.zoomOrigin(from: size, visible: panned, to: CGSize(width: 1834, height: 1648))
    == CGPoint(x: 895, y: 1051))
  #expect(rails.zoomOrigin(from: size, visible: panned, to: size) == nil)
  let fit = ScrollRails([.horizontal, .vertical], available: available, extent: available)
  #expect(fit.zoomOrigin(from: size, visible: panned, to: available) == nil)
}

@Test func scrollThumbGeometry() {
  for length: CGFloat in [0, 15, 90, 440] {
    for offset: CGFloat in [-42, 0, 330, 900, 1000] {
      let track = ScrollTrack(content: 1000, viewport: 100, offset: offset, length: length)
      #expect(track.origin >= 0 && track.origin + track.thumb <= length + 0.001)
      if track.travel > 0 {
        #expect(abs(track.offset(at: track.origin) - max(0, min(900, offset))) < 0.001)
        #expect(track.offset(at: -100) == 0)
        #expect(track.offset(at: length) == 900)
      }
    }
  }
  let fit = ScrollTrack(content: 80, viewport: 100, offset: 0, length: 100)
  #expect(fit.travel == 0 && fit.offset(at: 50) == 0)
}

@Test func scrollNearFitStillHasUsableTravel() {
  for length: CGFloat in [18, 90, 192] {
    let track = ScrollTrack(content: 201, viewport: 200, offset: 1, length: length)
    #expect(track.travel >= min(8, length / 3))
    #expect(track.origin == track.travel)
    #expect(track.offset(at: track.travel / 2) == 0.5)
  }
}

@Test func scrollGrabRetainsPointInsideThumbAndCentersTrackClicks() {
  let track = ScrollTrack(content: 1000, viewport: 100, offset: 450, length: 100)
  #expect(track.anchor(at: track.origin + 3) == 3)
  #expect(track.anchor(at: 0) == track.thumb / 2)
  #expect(track.progress == 0.5)
  let end = ScrollTrack(content: 201, viewport: 200, offset: 1, length: 2)
  #expect(end.progress == 1)
}
