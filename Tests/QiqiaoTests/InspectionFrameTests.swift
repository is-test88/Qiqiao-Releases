import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

private func readerImage(secret: UInt8, surrounding: UInt8 = 237,
                         profile: CFString = CGColorSpace.sRGB) throws -> CGImage {
  let width = 37, height = 361, stride = width * 4 + 16
  var data = Data(repeating: 177, count: height * stride)
  for y in 0..<height {
    for x in 0..<width {
      let offset = y * stride + x * 4
      let value = (210..<287).contains(y) && (13..<23).contains(x) ? secret : surrounding
      data[offset] = value
      data[offset + 1] = value
      data[offset + 2] = value
      data[offset + 3] = x == 0 ? 0 : 255
    }
  }
  let provider = try #require(CGDataProvider(data: data as CFData))
  let space = try #require(CGColorSpace(name: profile))
  return try #require(CGImage(width: width, height: height, bitsPerComponent: 8,
    bitsPerPixel: 32, bytesPerRow: stride, space: space,
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

private func encoded(_ image: CGImage, marks: [Mark]) throws -> Data {
  let frame = try #require(InspectionFrame(image, marks: marks))
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data().write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let output = try FileHandle(forWritingTo: url)
  defer { try? output.close() }
  try frame.write(to: output)
  return try Data(contentsOf: url)
}

private func decoded(_ bytes: Data) throws -> CGImage {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try bytes.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let input = try FileHandle(forReadingFrom: url)
  defer { try? input.close() }
  let image = try InspectionFrame.read(from: input)
  #expect(try input.offset() == UInt64(bytes.count))
  return image
}

@Test func inspectionFrameCarriesOnlyFlattenedPixelsAcrossAStripBoundary() throws {
  let a = try readerImage(secret: 9), b = try readerImage(secret: 225)
  for ink in [Ink.mosaic, .redact] {
    let marks = [Mark(ink: ink, points: [CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.8, y: 0.85)])]
    let bytes = try encoded(a, marks: marks)
    #expect(bytes.count == 12 + 4 * a.width * a.height)
    #expect(try encoded(b, marks: marks) == bytes)
    #expect(try encoded(readerImage(secret: 9, surrounding: 50), marks: marks) != bytes)
    let expected = try #require(Flatten.image(a, marks: marks)?.dataProvider?.data) as Data
    let flat = try decoded(bytes)
    let pixels = try #require(flat.dataProvider?.data) as Data
    #expect(pixels == expected)
    #expect(pixels.prefix(4) == Data(repeating: 0, count: 4))
  }
}

@Test func inspectionFramePreservesP3AndRejectsTruncationAndUnknownHeaders() throws {
  let p3 = try readerImage(secret: 40, profile: CGColorSpace.displayP3)
  let frame = try encoded(p3, marks: [])
  let result = try decoded(frame)
  #expect(result.colorSpace?.name == CGColorSpace.displayP3)
  #expect(result.width == p3.width && result.height == p3.height)
  #expect(result.bytesPerRow == result.width * 4)
  for header: [UInt32] in [[0, 1, 0], [1, 0, 0], [1, 1, 2], [131073, 1, 0], [4000, 4001, 0]] {
    let bytes = header.map(\.bigEndian).withUnsafeBytes { Data($0) }
    #expect(throws: POSIXError(.EINVAL)) { try decoded(bytes) }
  }
  for count in [0, 11, 12, frame.count - 1] {
    #expect(throws: POSIXError(.EPIPE)) { try decoded(frame.prefix(count)) }
  }
}
