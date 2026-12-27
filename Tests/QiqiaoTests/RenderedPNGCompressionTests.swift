import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Qiqiao

private func compressionFixture(_ profile: CGColorSpace, _ depth: Int) throws -> Data {
  let width = 83, height = 29
  let order = depth == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0
  let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: depth,
    bytesPerRow: width * depth / 2, space: profile, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | order))
  context.clear(CGRect(x: 0, y: 0, width: width, height: height))
  let color = try #require(CGColor(colorSpace: profile, components: [0.47, 0.61, 0.28, 1]))
  context.setFillColor(color)
  context.fill(CGRect(x: 6, y: 0, width: 31, height: height))
  let dark = try #require(CGColor(colorSpace: profile, components: [0.0018, 0.024, 0.01, 1]))
  context.setFillColor(dark)
  context.fill(CGRect(x: 39, y: 0, width: 41, height: height))
  return try Flatten.encodePNG(#require(context.makeImage()))
}

private func colorSamples(_ png: Data) throws -> [Int] {
  let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
    bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setBlendMode(.copy)
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  let p = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
  return [1, 23, 60].flatMap { x in (0..<4).map { Int(p[x * 4 + $0]) } }
}

@Test(arguments: [8, 16])
func compressedCaptureChecksSystemColorAndIgnoresPrivateMetadata(depth: Int) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
    attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let url = folder.appendingPathComponent("sample.png")
  for name in [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.linearSRGB, CGColorSpace.adobeRGB1998] {
    let fixture = try compressionFixture(#require(CGColorSpace(name: name)), depth)
    let checked = try VerifiedShot(fixture).png
    try checked.write(to: url, options: .atomic)
    let input = ShelfImageInput(url)
    let strips = try #require(try PNGStripSource(rgbCapture: input))
    #expect(strips.profile.name == name)
    #expect(strips.width == 83 && strips.height == 29)
    var compressed = Data()
    try ShelfImages(format: .png).render(input, capture: true) { compressed.append($0) }
    let actual = try colorSamples(compressed)
    let reference = try colorSamples(checked)
    #expect(zip(actual, reference).allSatisfy { abs($0 - $1) <= 2 }, "\(name): \(actual) vs \(reference)")
    #expect(compressed.range(of: Data("eXIf".utf8)) == nil)
    #expect(try Data(contentsOf: url) == checked)
    guard let icc = checked.range(of: Data("iCCP".utf8)) else { continue }
    var changed = checked
    let size = Int(checked[icc.lowerBound - 4..<icc.lowerBound].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    var payload = checked.subdata(in: icc.upperBound..<icc.upperBound + size)
    payload[payload.endIndex - 1] ^= 1
    changed.replaceSubrange(icc.lowerBound - 4..<icc.upperBound + size + 4, with: PNGScanlines.chunk("iCCP", payload))
    #expect(RenderedPNGHeader(changed, allowSystemRGB: true) == nil)
  }
}
