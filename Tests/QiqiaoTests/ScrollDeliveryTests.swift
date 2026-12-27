import CoreGraphics
import Foundation
import ImageIO
import Testing
import zlib

@testable import Qiqiao

// A full-resolution solid image made from repeated immutable strips.
private func scrollDeliverySample(_ width: Int, _ height: Int) throws -> CGImage {
  let stride = width * 4
  let rows = (256 << 10) / stride
  let tile = Data(repeating: 255, count: rows * stride)
  let blocks = Swift.stride(from: 0, to: height, by: rows).map { y in
    let length = min(rows, height - y) * stride
    return ScrollArchive.Block(count: length, data: tile.prefix(length))
  }
  return try ScrollDocument.image(width: width, height: height, blocks: blocks)
}

private func scrollDeliveryChunk(_ tag: String, payload: Data = Data()) -> Data {
  let body = Data(tag.utf8) + payload
  let crc = body.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
  func number(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
  return number(UInt32(payload.count)) + body + number(UInt32(crc))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_LONG_LARGE"] == "1"))
func scrollPinRequiresOriginalIdentityAndRebuildsEveryRow() async throws {
  let image = try scrollDeliverySample(1024, 50_000)
  let png = try await EditorExport.encode(image, marks: [], options: ShelfImages(), isScroll: true)
  let pin = try await PinImage.make(png, isScroll: true)
  #expect(pin.preview.width == 42 && pin.preview.height == 2048)
  #expect(try PNGStripSource(bytes: png) == nil)
  await #expect(throws: CocoaError.self) { try await PinImage.make(png) }
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
    attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("pin.png")
  let original = try PinCacheFile.store(pin.png, at: file)
  let saved = try JSONDecoder().decode(PinCacheFile.self, from: JSONEncoder().encode(original))
  let restored = try await PinCacheFile.restore(file, expected: saved)
  #expect(restored.image.png == png && restored.file == original)
  #expect(restored.image.preview.width == 42 && restored.image.preview.height == 2048)
  await #expect(throws: CocoaError.self) { try await PinCacheFile.restore(file, expected: nil) }
  try png.write(to: file, options: .atomic)
  await #expect(throws: CocoaError.self) { try await PinCacheFile.restore(file, expected: original) }

  // A valid but differently chunked file must be regenerated and restamped.
  var different = png
  let start = PNGScanlines.header(width: image.width, height: image.height).count
  different.insert(contentsOf: scrollDeliveryChunk("IDAT"), at: start)
  let modified = try PinCacheFile.store(different, at: file)
  let rebuilt = try await PinCacheFile.restore(file, expected: modified)
  #expect(rebuilt.image.png == png && rebuilt.file == nil)
  #expect(try Data(contentsOf: file) == different)

  // Identity alone cannot authorize a hidden copy after the last scanline.
  var poisoned = png
  poisoned.insert(contentsOf: scrollDeliveryChunk("qpQa", payload: png), at: png.count - 12)
  let matching = try PinCacheFile.store(poisoned, at: file)
  await #expect(throws: PNGStripSource.Failure.unsupported) {
    try await PinCacheFile.restore(file, expected: matching)
  }
  #expect(try Data(contentsOf: file) == poisoned)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["QQ_LONG_LARGE"] == "1"))
func scrollDeliveryChecksImageIOAndAcceptsACroppedRetry() async throws {
  let image = try scrollDeliverySample(96, 200_001)
  let bytes = try await Flatten.png(image, marks: [], isScroll: true)
  let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
  let options = [kCGImageSourceShouldCache: false] as CFDictionary
  // ImageIO's maximum edge is OS-dependent. Test actual readability rather
  // than hard-coding a platform limit into the encoder.
  if CGImageSourceCreateImageAtIndex(source, 0, options) == nil {
    await #expect(throws: ScrollDelivery.Unreadable.self) {
      try await EditorExport.encode(image, marks: [], options: ShelfImages(), isScroll: true)
    }
  } else {
    try ScrollDelivery.verify(bytes, width: image.width, height: image.height)
  }
  let crop = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: 96, height: 200_000)))
  let retry = try await EditorExport.encode(crop, marks: [], options: ShelfImages(), isScroll: true)
  try ScrollDelivery.verify(retry, width: crop.width, height: crop.height)
  #expect(throws: ScrollDelivery.Unreadable.self) {
    try ScrollDelivery.verify(retry, width: image.width, height: image.height)
  }
}
