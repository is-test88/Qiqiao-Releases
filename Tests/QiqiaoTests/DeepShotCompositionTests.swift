import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Qiqiao

private func deepShotDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  return url
}

private struct DeepShot {
  let url: URL
  let image: CGImage
  let visible: Data

  init(_ directory: URL, _ name: CFString, depth: Int, width: Int = 4) throws {
    // Straight samples include dark linear light, fractional alpha, a hidden
    // color and a nonzero alpha too small to survive an 8-bit round trip.
    let words: [UInt16] = [
      118, 1_573, 801, .max, 0x4819, 0xbd2f, 0x394a, 0x8015,
      0xc289, 0x7f04, 0x3f8e, 0, 0x7137, 0x583f, 0x3251, depth == 16 ? 1 : 257,
      0x4c9f, 0x8c16, 0xc729, .max, 0xf12a, 0x1575, 0x0a95, .max,
    ]
    let samples = words.prefix(width * 4)
    var rgba = depth == 16 ? samples.map(\.bigEndian).withUnsafeBytes { Data($0) }
                           : Data(samples.map { UInt8($0 >> 8) })
    let order: CGBitmapInfo = depth == 16 ? .byteOrder16Big : .byteOrder32Big
    let space = try #require(CGColorSpace(name: name))
    let provider = try #require(CGDataProvider(data: rgba as CFData))
    let bitmap = try #require(CGImage(width: width, height: 1, bitsPerComponent: depth, bitsPerPixel: depth * 4,
      bytesPerRow: rgba.count, space: space,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | order.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let png = try Flatten.encodePNG(bitmap)
    try #require(png.range(of: Data("eXIf".utf8)) != nil)
    // Use the actual PNG as the rendering reference. Quartz can drop the
    // second pixel of a five-pixel big-endian CGImage when drawing at 8 bits.
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    url = directory.appendingPathComponent(UUID().uuidString + ".png")
    try png.write(to: url, options: .withoutOverwriting)
    let stride = depth / 2
    rgba.resetBytes(in: (2 * stride)..<(3 * stride))
    visible = rgba
  }
}

// Render both the input and the actual document through Quartz, independent
// of the strip converter. Raw plane checks below also cover invisible colors.
private func p3Raster(_ width: Int, _ height: Int, draw: (CGContext) -> Void) throws -> Data {
  let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
    bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  bitmap.clear(CGRect(x: 0, y: 0, width: width, height: height))
  draw(bitmap)
  return Data(bytes: try #require(bitmap.data), count: width * height * 4)
}

@Test func deepShotVerticalUnionsDepthAndGamutAndKeepsPaddingClear() async throws {
  let directory = try deepShotDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let wide = try DeepShot(directory, CGColorSpace.adobeRGB1998, depth: 8, width: 6)
  let deep = try DeepShot(directory, CGColorSpace.linearSRGB, depth: 16)
  let native = try DeepShot(directory, CGColorSpace.displayP3, depth: 16)
  let job = ShelfComposition(output: .collage, gap: 1, preservesTransparency: true)
  for bottom in [deep, native] {
    let output = try await job.export([wide.url, bottom.url], to: directory)
    let png = try Data(contentsOf: output)
    #expect(png.range(of: Data("eXIf".utf8)) == nil)
    #expect(ExportRasterAudit.isCleanPNG(png))
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    try #require(image.width == 6 && image.height == 3 && image.bitsPerComponent == 16)
    #expect(image.colorSpace?.name == CGColorSpace.displayP3)
    let actual = try p3Raster(6, 3) { $0.draw(image, in: CGRect(x: 0, y: 0, width: 6, height: 3)) }
    let reference = try p3Raster(6, 3) {
      $0.draw(wide.image, in: CGRect(x: 0, y: 2, width: 6, height: 1))
      $0.draw(bottom.image, in: CGRect(x: 1, y: 0, width: 4, height: 1))
    }
    #expect(zip(actual, reference).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    // Inspect ImageIO's straight samples directly. A reader which scrubs
    // alpha-zero pixels itself could conceal leaks in the encoded result.
    try #require(image.alphaInfo == .last && image.bytesPerRow >= 48)
    var pixels = try #require(image.dataProvider?.data as Data?)
    try #require(pixels.count >= image.bytesPerRow * image.height)
    if image.bitmapInfo.contains(.byteOrder16Little) {
      for i in stride(from: 0, to: pixels.count, by: 2) { pixels.swapAt(i, i + 1) }
    }
    func row(_ y: Int, _ range: Range<Int>) -> Data {
      let start = y * image.bytesPerRow + range.lowerBound * 8
      return pixels[start..<(start + range.count * 8)]
    }
    #expect(row(0, 1..<2).suffix(2) == Data([0x80, 0x80]))
    #expect(row(0, 2..<3) == Data(count: 8))
    #expect(row(1, 0..<6) == Data(count: 48))
    for x in [0, 3, 5] { #expect(row(2, x..<(x + 1)) == Data(count: 8)) }
    #expect(row(2, 2..<3).suffix(2) == Data([0x80, 0x15]))
    #expect(row(2, 4..<5).suffix(2) == Data([0, 1]))
    if bottom.url == native.url { #expect(row(2, 1..<5) == native.visible) }
  }
}

@Test(arguments: [ShelfComposition.Output.collage, .pdf])
func deepShotCompositionRollsBackReplacedCancelledAndCorruptBatches(_ output: ShelfComposition.Output) async throws {
  let directory = try deepShotDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let first = try DeepShot(directory, CGColorSpace.sRGB, depth: 8).url
  let last = try DeepShot(directory, CGColorSpace.linearSRGB, depth: 16).url
  let job = ShelfComposition(output: output, preservesTransparency: true)
  let bytes = try Data(contentsOf: last)
  await #expect(throws: ShelfImages.Failure.sourceChanged) {
    try await job.export([first, last], to: directory) { done in
      if done == 1 { try? bytes.write(to: last, options: .atomic) }
    }
  }
  let cancelled = Task {
    try await job.export([first, last], to: directory) { done in
      if done == 2 { withUnsafeCurrentTask { $0?.cancel() } }
    }
  }
  await #expect(throws: CancellationError.self) { try await cancelled.value }
  try (bytes + Data([1])).write(to: last, options: .atomic)
  await #expect(throws: PNGStripSource.Failure.corrupt) {
    try await job.export([first, last], to: directory)
  }
  let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
  #expect(Set(names) == [first.lastPathComponent, last.lastPathComponent])
}

@Test func deepShotPDFRetainsPerPageColorDepthAndSanitizedSoftMasks() async throws {
  let directory = try deepShotDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let wide = try DeepShot(directory, CGColorSpace.adobeRGB1998, depth: 8, width: 6)
  let linear = try DeepShot(directory, CGColorSpace.linearSRGB, depth: 16)
  let p3 = try DeepShot(directory, CGColorSpace.displayP3, depth: 16, width: 5)
  let inputs = [linear, wide, p3, linear]
  let job = ShelfComposition(output: .pdf, preservesTransparency: true)
  let output = try await job.export(inputs.map(\.url), to: directory)
  let doc = try #require(CGPDFDocument(output as CFURL))
  try #require(doc.numberOfPages == inputs.count)
  for (i, input) in inputs.enumerated() {
    let width = input.image.width, depth = input.image.bitsPerComponent
    let page = try #require(doc.page(at: i + 1))
    let rect = CGRect(x: 0, y: 0, width: width, height: 1)
    #expect(page.getBoxRect(.mediaBox) == rect)
    let reference = try p3Raster(width, 1) { $0.draw(input.image, in: rect) }
    let actual = try p3Raster(width, 1) { $0.drawPDFPage(page) }
    #expect(zip(actual, reference).allSatisfy { abs(Int($0) - Int($1)) <= 2 },
            "Page \(i + 1): \(Array(actual)) vs \(Array(reference))")

    var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
    var image: CGPDFStreamRef?, mask: CGPDFStreamRef?
    let dictionary = try #require(page.dictionary)
    try #require(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources))
    let available = try #require(resources)
    try #require(CGPDFDictionaryGetDictionary(available, "XObject", &objects))
    let images = try #require(objects)
    #expect(CGPDFDictionaryGetCount(images) == 1)
    try #require(CGPDFDictionaryGetStream(images, "Im", &image))
    let rgb = try #require(image)
    let fields = try #require(CGPDFStreamGetDictionary(rgb))
    try #require(CGPDFDictionaryGetStream(fields, "SMask", &mask))
    let alpha = try #require(mask)
    for (plane, channels) in [(rgb, 0..<3), (alpha, 3..<4)] {
      let info = try #require(CGPDFStreamGetDictionary(plane))
      var bits: CGPDFInteger = 0
      try #require(CGPDFDictionaryGetInteger(info, "BitsPerComponent", &bits))
      #expect(bits == depth)
      var expected = Data(), format = CGPDFDataFormat.raw
      for x in 0..<width {
        let start = (4 * x + channels.lowerBound) * (depth / 8)
        expected.append(input.visible[start..<(start + channels.count * (depth / 8))])
      }
      #expect(CGPDFStreamCopyData(plane, &format) as Data? == expected)
    }
  }
}
