import CoreGraphics
import Testing

@testable import Qiqiao

// The layout repeats every 58 rows. Only shades in the leading column
// distinguish the cards, and an animated badge obscures part of that column.
private func badgeList(
  offset: Int, unique: Bool = true, badgeWidth: Int = 5, body: Bool = true
) throws -> CGImage {
  let width = 288, height = 464
  let context = try #require(CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
  let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
  for y in 0..<height {
    let row = (y + offset) % 58
    let card = unique ? (y + offset) / 58 : 0
    for x in 0..<width {
      let column = x / 6
      var shade = 249
      if (6...51).contains(row), column < 5 {
        shade = 35 + (17 * row + 37 * card + column * 3) % 147
      } else if body && column > 7 && (row / 7 + column) % 3 != 0 {
        shade = 60 + (row * 5 + column) % 90
      }
      if column < badgeWidth && (12...24).contains(row) { shade = offset == 0 ? 75 : 209 }
      pixels[y * width + x] = UInt8(shade)
    }
  }
  return try #require(context.makeImage())
}

@Test(arguments: [58, 159, 235])
func animatedBadgeKeepsSignedDisplacement(distance: Int) throws {
  let first = try badgeList(offset: 0), second = try badgeList(offset: distance)
  let a = try ScanLines(first), b = try ScanLines(second)
  #expect(try a.distinctRowOffset(to: b) == distance)
  #expect(try b.distinctRowOffset(to: a) == -distance)
  var canvas = ScrollCanvas()
  try canvas.append(second)
  try canvas.append(first)
  #expect(canvas.position == 0 && canvas.height == first.height + distance)
  try canvas.append(second)
  #expect(canvas.position == distance && canvas.height == first.height + distance)
}

@Test func badgeCannotDetermineMotionOnItsOwn() throws {
  let a = try ScanLines(badgeList(offset: 0))
  let wide = try ScanLines(badgeList(offset: 59, badgeWidth: 24))
  #expect(try a.distinctRowOffset(to: wide) == nil)
  let narrow = try ScanLines(badgeList(offset: 0, body: false))
  let moving = try ScanLines(badgeList(offset: 59, body: false))
  #expect(try narrow.distinctRowOffset(to: moving) == nil)
  let repeated = try badgeList(offset: 0, unique: false)
  let next = try badgeList(offset: 59, unique: false)
  var canvas = ScrollCanvas()
  try canvas.append(repeated)
  #expect(throws: StitchError.ambiguous) { try canvas.append(next) }
  #expect(canvas.height == repeated.height && canvas.last === repeated)
}
