import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

@Test func largePreviewSurvivesFileRemovalAndFullScratchWithoutStagingPins() throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  defer { try? FileManager.default.removeItem(at: file) }
  let side = 512
  let encoder = try PNGScanlines(width: side, height: side, profile: .displayP3)
  var pixels = Data(capacity: side * side * 4)
  for y in 0..<side {
    for x in 0..<side {
      pixels.append(contentsOf: [UInt8(truncatingIfNeeded: x), UInt8(truncatingIfNeeded: y), 43, 127])
    }
  }
  try pixels.withUnsafeBytes { try encoder.append($0, rowBytes: side * 4, rows: side, premultiplied: false) }
  let png = try encoder.finish()
  try png.write(to: file, options: .withoutOverwriting)
  let source = try #require(try PNGStripSource(ShelfImageInput(file)))
  let memory = try #require(try PNGStripSource(bytes: png))
  let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  var draws = 0
  func read(_ source: PNGStripSource, budget: UInt64) throws -> CGImage {
    try source.preview(width: side, height: side, alpha: .last, space: space, scratchBudget: budget) { emit in
      draws += 1
      try source.readRows(convertedTo: .displayP3, emit)
    }
  }
  let fromMemory = try read(memory, budget: 4096)
  #expect(draws == 1)
  let fromFile = try read(source, budget: .max)
  let fallback = try read(source, budget: 4096)
  #expect(throws: PNGStripSource.Failure.corrupt) {
    try source.preview(width: side, height: side, alpha: .last, space: CGColorSpaceCreateDeviceCMYK()) { _ in
      Issue.record("An invalid color space should be rejected before decoding.")
    }
  }
  #expect(throws: PNGStripSource.Failure.corrupt) {
    try source.preview(width: side, height: side, alpha: .last, space: space) { _ in }
  }
  #expect(throws: CancellationError.self) {
    try source.preview(width: side, height: side, alpha: .last, space: space) { _ in throw CancellationError() }
  }
  try FileManager.default.removeItem(at: file)
  for image in [fromMemory, fromFile, fallback] {
    let actual = try #require(image.dataProvider?.data) as Data
    #expect(image.colorSpace?.name == CGColorSpace.displayP3 && image.alphaInfo == .last)
    #expect(actual == pixels)
  }
}

@Test func shotBatchDetailSectionsPreserveEdgesAlphaAndRevision() async throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  let w = 1759, h = 911
  let encoder = try PNGScanlines(width: w, height: h, profile: .displayP3)
  var rows = Data(repeating: 0, count: w * 4)
  for y in 0..<h {
    rows.withUnsafeMutableBytes { (row: UnsafeMutableRawBufferPointer) in
      for x in 0..<w {
        row[4*x] = UInt8(truncatingIfNeeded: x)
        row[4*x + 1] = UInt8(truncatingIfNeeded: y)
        row[4*x + 2] = 66
        row[4*x + 3] = [0, 127, 255][x % 3]
      }
    }
    try rows.withUnsafeBytes { try encoder.append($0, rowBytes: w * 4, rows: 1, premultiplied: false) }
  }
  let body = try encoder.finish()
  try body.write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  let input = ShelfImageInput(file), reader = ShotBatchPreviewReader.shared
  let wide = try await reader.read(input, mode: .fit, fitEdge: 2048,
                                  viewport: CGSize(width: 1900, height: 250))
  let narrow = try await reader.read(input, mode: .automatic, fitEdge: 2048,
                                    viewport: CGSize(width: 340, height: 880))
  #expect(wide.image.width == 483 && wide.image.height == 250)
  #expect(narrow.image.width == 340 && narrow.image.height == 176)
  #expect(wide.original == CGSize(width: w, height: h) && !wide.detail && !narrow.detail)
  let detail = try await reader.read(input, mode: .detail, fitEdge: 640)
  #expect(detail.sections && detail.detail && detail.image.width == 640)
  #expect(detail.image.colorSpace?.name == CGColorSpace.displayP3)
  #expect(detail.image.alphaInfo == .premultipliedLast)
  for (x, y) in [(0,0), (129,156), (w - 127,h - 31)] {
    let box = CGRect(x: x, y: y, width: 127, height: 31)
    let image = try await reader.section(input, pixels: box)
    #expect(image.width == 127 && image.height == 31)
    #expect(image.colorSpace?.name == CGColorSpace.displayP3)
    #expect(image.alphaInfo == .last)
    let bytes = try #require(image.dataProvider?.data) as Data
    var expected = Data()
    for row in y..<(y+31) {
      for column in x..<(x+127) {
        let alpha: UInt8 = [0, 127, 255][column % 3]
        if alpha == 0 { expected.append(contentsOf: [0, 0, 0, 0]) }
        else {
          expected.append(contentsOf: [UInt8(truncatingIfNeeded: column), UInt8(truncatingIfNeeded: row), 66, alpha])
        }
      }
    }
    #expect(bytes == expected)
  }
  for invalid in [CGRect(x: -1, y: 0, width: 33, height: 1), .zero,
                  CGRect(x: 0.5, y: 0, width: 1, height: 2), CGRect(x: w, y: 0, width: 1, height: 2)] {
    await #expect(throws: ShelfImages.Failure.sourceChanged) { try await reader.section(input, pixels: invalid) }
  }
  // Even an intact first row must never be displayed after a late edit,
  // or accepted when a corrupt trailer is outside the visible range.
  let first = CGRect(x: 0, y: 0, width: 4, height: 1)
  try body.dropLast().write(to: file, options: .atomic)
  await #expect(throws: ShelfImages.Failure.sourceChanged) { try await reader.section(input, pixels: first) }
  await #expect(throws: (any Error).self) { try await reader.section(ShelfImageInput(file), pixels: first) }
}

@Test func shotBatchOverviewDownsamplesPremultipliedColor() async throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  let encoder = try PNGScanlines(width: 4, height: 2)
  let pixels: [UInt8] = [255,0,0,255, 0,0,255,0, 0,255,0,128, 0,0,0,0]
  try (pixels + pixels).withUnsafeBytes { try encoder.append($0, rowBytes: 16, rows: 2, premultiplied: false) }
  try encoder.finish().write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  let reduced = try await ShotBatchPreviewReader.shared.read(ShelfImageInput(file), mode: .fit, fitEdge: 2)
  #expect(!reduced.sections && reduced.image.width == 2 && reduced.image.height == 1)
  let data = try #require(reduced.image.dataProvider?.data) as Data
  #expect(data == Data([128,0,0,128, 0,64,0,64]))
}

@Test func shotBatchOversizeViewportKeepsCroppedCornersAndTransparentEdges() async throws {
  let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  let w = 3664, h = 2800, box = CGRect(x: 32, y: 50, width: 3600, height: 2700)
  let encoder = try PNGScanlines(width: w, height: h, profile: .displayP3)
  let blank = [UInt8](repeating: 0, count: 32 * 4)
  func half(_ color: [UInt8]) -> [UInt8] { Array(Array(repeating: color, count: 1800).joined()) }
  let top = blank + half([255, 0, 0, 255]) + half([0, 0, 255, 128]) + blank
  let bottom = blank + half([0, 255, 0, 255]) + half([49, 61, 87, 0]) + blank
  let margin = [UInt8](repeating: 255, count: w * 4)
  for y in 0..<h {
    let row = y < 50 || y >= 2750 ? margin : y < 1400 ? top : bottom
    try row.withUnsafeBytes { try encoder.append($0, rowBytes: w * 4, rows: 1, premultiplied: false) }
  }
  try encoder.finish().write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  let input = ShelfImageInput(file)
  let image = try await ShotBatchPreviewReader.shared.section(input, pixels: box)
  #expect(image.width * image.height <= 2_500_000 && image.width > 1700 && image.height > 1300)
  #expect(image.colorSpace?.name == CGColorSpace.displayP3 && image.alphaInfo == .premultipliedLast)
  let bytes = try #require(image.dataProvider?.data) as Data
  #expect(bytes.prefix(4).elementsEqual([255,0,0,255]))
  #expect(bytes.prefix(image.bytesPerRow).suffix(4).elementsEqual([0,0,128,128]))
  #expect(bytes.suffix(image.bytesPerRow).prefix(4).elementsEqual([0,255,0,255]))
  #expect(bytes.suffix(4).elementsEqual([0,0,0,0]))
  try input.verify()
}
