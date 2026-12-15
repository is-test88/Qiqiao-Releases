import CoreGraphics
import Testing

@testable import Qiqiao

private let display = CGRect(x: -1600, y: -1000, width: 1440, height: 900)
private let leading = CGRect(x: -1600, y: -128, width: 620, height: 28)
private let trailing = CGRect(x: -680, y: -128, width: 520, height: 28)

private func button(_ end: CGFloat, width: CGFloat = 24) -> CGRect {
  CGRect(x: end - width, y: -132, width: width, height: 32)
}

private func layout(
  _ inner: CGRect, divider: CGRect = button(-430), anchor: CGRect = button(-390),
  screen: CGRect = display, left: CGRect? = leading, right: CGRect? = trailing
) -> PrivateDividerLayout {
  PrivateDividerLayout(
    inner: inner, outer: BarLayout(divider: divider, anchor: anchor, screen: screen),
    left: left, right: right)
}

@Test func privateDividerSeparatesVisibleAndHiddenWidths() {
  for width: CGFloat in [20, 23.5, 24, 24.5, display.width - 1, display.width, display.width + 128] {
    let sample = layout(button(-520, width: width))
    #expect(sample.valid(hidden: false) == (width == 24))
    #expect(sample.valid(hidden: true) == (width >= display.width))
  }
  #expect(layout(button(-850), left: nil, right: nil).valid(hidden: false))
  #expect(layout(button(-454)).valid(hidden: false))
  #expect(!layout(button(-520), divider: button(-430, width: 25)).valid(hidden: false))
  #expect(!layout(button(-520), divider: button(-430, width: display.width)).valid(hidden: false))
}

@Test func privateDividerRejectsOverlapWrongOrderAndMissingControls() {
  for hidden in [false, true] {
    let width = hidden ? display.width : 24
    let inner = button(-520, width: width)
    for sample in [
      layout(button(-453.5, width: width)), layout(button(-380, width: width)),
      layout(inner, anchor: button(-406.5)), layout(inner, anchor: button(-490)),
      layout(inner, anchor: button(-390, width: 1)),
      layout(inner, left: nil), layout(inner, right: nil), layout(inner, left: trailing, right: leading),
      layout(inner.offsetBy(dx: -display.width, dy: 0)),
      layout(inner.offsetBy(dx: 0, dy: -display.height)),
      layout(inner.offsetBy(dx: 0, dy: -4)), layout(inner.offsetBy(dx: 0, dy: 0.5)),
      layout(inner, divider: button(-430).offsetBy(dx: 0, dy: -display.height)),
      layout(inner, anchor: button(-390).offsetBy(dx: display.width, dy: 0)),
      layout(inner, screen: display.offsetBy(dx: display.width, dy: 0)),
      layout(inner, left: leading.offsetBy(dx: -display.width, dy: 0)),
    ] {
      #expect(!sample.valid(hidden: hidden))
    }
  }
}

@Test func privateDividerChecksNotchForEachControl() {
  for hidden in [false, true] {
    let width = hidden ? display.width : 24
    let inner = button(leading.maxX, width: width)
    #expect(layout(inner).valid(hidden: hidden))
    #expect(!layout(inner.offsetBy(dx: 0.5, dy: 0)).valid(hidden: hidden))
    #expect(!layout(inner, divider: button(trailing.minX + 23.5)).valid(hidden: hidden))
    #expect(!layout(button(-1100, width: width), divider: button(-1020),
      anchor: button(trailing.minX + 23.5)).valid(hidden: hidden))
    let edge = button(trailing.minX + (hidden ? 20 : 24), width: width)
    #expect(layout(edge).valid(hidden: hidden))
    #expect(!layout(edge.offsetBy(dx: -0.5, dy: 0)).valid(hidden: hidden))
  }
}

@Test func privateDividerRejectsInvalidGeometry() {
  for rect in [
    CGRect.zero, .null, .infinite, CGRect(x: CGFloat.nan, y: -132, width: 24, height: 32),
    CGRect(x: -520, y: -132, width: CGFloat.infinity, height: 32),
    CGRect(x: -520, y: -132, width: -24, height: 32),
    CGRect(x: -544, y: -100, width: 24, height: -32),
  ] {
    for hidden in [false, true] {
      let inner = button(-520, width: hidden ? display.width : 24)
      for sample in [
        layout(rect), layout(inner, divider: rect), layout(inner, anchor: rect),
        layout(inner, screen: rect), layout(inner, right: rect),
      ] {
        #expect(!sample.valid(hidden: hidden))
      }
    }
  }
}
