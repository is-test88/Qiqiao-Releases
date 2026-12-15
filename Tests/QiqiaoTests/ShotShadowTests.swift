import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

private func shadowFixture(depth: Int = 8) throws -> CGImage {
  let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  var flags = CGImageAlphaInfo.premultipliedLast.rawValue
  if depth == 16 { flags |= CGBitmapInfo.byteOrder16Little.rawValue }
  let c = try #require(
    CGContext(
      data: nil, width: 96, height: 64, bitsPerComponent: depth,
      bytesPerRow: 0, space: space, bitmapInfo: flags))
  c.setFillColor(red: 1, green: 0.2, blue: 0, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
  c.clear(CGRect(x: 10, y: 8, width: 20, height: 32))
  c.setFillColor(red: 0, green: 1, blue: 0, alpha: 0.5)
  c.fill(CGRect(x: 10, y: 8, width: 8, height: 12))
  return try #require(c.makeImage())
}

@Test func shotShadowPreservesSourcePixelsAndProfile() async throws {
  for depth in [8, 16] {
    let source = try shadowFixture(depth: depth)
    let output = try await ShotShadow.render(source)
    #expect(output.width == 176 && output.height == 144)
    #expect(output.colorSpace == source.colorSpace)
    #expect(output.bitsPerComponent == depth)
    let original = try #require(source.dataProvider?.data) as Data
    let rendered = try #require(output.dataProvider?.data) as Data
    let stride = depth / 8 * 4
    for row in 0..<source.height {
      let start = row * source.bytesPerRow
      let dest = (row + 40) * output.bytesPerRow + 40 * stride
      let length = source.width * stride
      #expect(original[start..<(start + length)] == rendered[dest..<(dest + length)])
    }
  }
}

@Test func shotShadowFallsBelowAndFadesToTransparentEdges() async throws {
  let source = try shadowFixture()
  let output = try await ShotShadow.render(source)
  let rendered = try #require(output.dataProvider?.data) as Data
  func alpha(_ x: Int, _ y: Int) -> UInt8 { rendered[y * output.bytesPerRow + x * 4 + 3] }
  #expect(alpha(88, 104) > alpha(88, 39))
  #expect(alpha(88, 104) > alpha(88, 112))
  #expect(alpha(88, 112) > 0)
  #expect((0..<176).allSatisfy { alpha($0, 0) == 0 && alpha($0, 143) == 0 })
  #expect((0..<144).allSatisfy { alpha(0, $0) == 0 && alpha(175, $0) == 0 })
}

@Test func shotShadowBudgetIncludesPadding() throws {
  let exact = try ShotShadow.canvas(width: 9920, height: 4920)
  #expect(exact.width * exact.height == 50_000_000)
  #expect(throws: ShotError.size) { try ShotShadow.canvas(width: 9921, height: 4920) }
  #expect(throws: ShotError.size) { try ShotShadow.canvas(width: Int.max, height: 1) }
  #expect(throws: ShotError.size) { try ShotShadow.canvas(width: 1, height: 0) }
}

@Test func shotShadowTransparentInputCastsNoShadow() async throws {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let c = try #require(
    CGContext(
      data: nil, width: 32, height: 32, bitsPerComponent: 8,
      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.clear(CGRect(x: 0, y: 0, width: 32, height: 32))
  let source = try #require(c.makeImage())
  let output = try await ShotShadow.render(source)
  let rendered = try #require(output.dataProvider?.data) as Data
  #expect(rendered.allSatisfy { $0 == 0 })
}

@Test func shotShadowCancellationDoesNotDeliverAnImage() async throws {
  let source = try shadowFixture()
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await ShotShadow.render(source)
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}
