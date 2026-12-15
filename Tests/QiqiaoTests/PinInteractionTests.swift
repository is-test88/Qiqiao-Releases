import CoreGraphics
import Testing

@testable import Qiqiao

@Test func pinZoomFitsAndRestoresAfterResize() {
  var zoom = PinZoom()
  let portrait = CGSize(width: 400, height: 1600)
  let viewport = CGSize(width: 480, height: 240)
  #expect(zoom.size(image: portrait, viewport: viewport) == CGSize(width: 60, height: 240))
  zoom.set(zoom.scale * 1.25)
  #expect(zoom.size(image: portrait, viewport: viewport) == CGSize(width: 75, height: 300))
  zoom.set(1)
  let resized = CGSize(width: 380, height: 480)
  #expect(zoom.size(image: portrait, viewport: resized) == CGSize(width: 120, height: 480))
  let wide = CGSize(width: 1600, height: 400)
  #expect(zoom.size(image: wide, viewport: resized) == CGSize(width: 380, height: 95))
}

@Test func pinZoomBoundsInvalidAndExtremeInput() {
  var zoom = PinZoom()
  zoom.set(0)
  #expect(zoom.scale == 0.25)
  zoom.set(500)
  #expect(zoom.scale == 8)
  zoom.set(.nan)
  zoom.set(.infinity)
  #expect(zoom.scale == 8)
  let image = CGSize(width: 50, height: 50)
  #expect(zoom.size(image: image, viewport: .zero) == .zero)
  #expect(zoom.size(image: .zero, viewport: image) == .zero)
}
