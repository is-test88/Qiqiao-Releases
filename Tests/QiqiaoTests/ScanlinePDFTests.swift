import CoreGraphics
import Foundation
import Testing

@testable import Qiqiao

private struct PDFStripSample {
  let url: URL
  let width: Int
  let height: Int
  let rgba: Data

  init(_ directory: URL, width: Int, height: Int, seed: Int) throws {
    self.width = width
    self.height = height
    url = directory.appendingPathComponent("fixture-\(seed).png")
    var input = Data()
    let alphas: [UInt8] = [0, 1, 17, 63, 127, 128, 192, 254, 255]
    for y in 0..<height {
      for x in 0..<width {
        let a = alphas[(x + y + seed) % alphas.count]
        let values = [x * 53 + seed, y * 97 + seed * 3, x + y * 19 + seed * 7]
        for value in values { input.append(a == 0 ? 0 : UInt8(truncatingIfNeeded: value)) }
        input.append(a)
      }
    }
    rgba = input
    let writer = try PNGScanlines(width: width, height: height)
    try input.withUnsafeBytes {
      try writer.append($0, rowBytes: width * 4, rows: height, premultiplied: false)
    }
    try writer.finish().write(to: url, options: .withoutOverwriting)
  }

  func check(_ page: CGPDFPage, transparent: Bool, paper: CGSize? = nil) throws {
    let box = page.getBoxRect(.mediaBox)
    let nativeSize = CGSize(width: width, height: height)
    try #require(box == CGRect(origin: .zero, size: paper ?? nativeSize))
    // Compare the only embedded image and its real soft mask. Rendering over
    // white alone would conceal alpha errors and unpainted second images.
    let dictionary = try #require(page.dictionary)
    var resources: CGPDFDictionaryRef?
    var objects: CGPDFDictionaryRef?
    try #require(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources))
    let available = try #require(resources)
    try #require(CGPDFDictionaryGetDictionary(available, "XObject", &objects))
    let images = try #require(objects)
    try #require(CGPDFDictionaryGetCount(images) == 1)
    var image: CGPDFStreamRef?
    try #require(CGPDFDictionaryGetStream(images, "Im", &image))
    let color = try #require(image)
    let fields = try #require(CGPDFStreamGetDictionary(color))
    var mask: CGPDFStreamRef?
    try #require(CGPDFDictionaryGetStream(fields, "SMask", &mask) == transparent)

    var raw = Data(), alpha = Data(), rendered = Data()
    for i in stride(from: 0, to: rgba.count, by: 4) {
      let a = rgba[i + 3]
      alpha.append(a)
      for channel in i..<(i + 3) {
        let component = rgba[channel]
        let premultiplied = UInt8((Double(component) * Double(a) / 255).rounded())
        let white = 255 - a + premultiplied
        raw.append(transparent ? component : white)
        rendered.append(transparent ? premultiplied : white)
      }
      rendered.append(transparent ? a : 255)
    }
    var format = CGPDFDataFormat.raw
    let pixels = try #require(CGPDFStreamCopyData(color, &format) as Data?)
    #expect(pixels == raw)
    if let mask { #expect(CGPDFStreamCopyData(mask, &format) as Data? == alpha) }
    // Only unscaled pages can also match the source after rasterization.
    guard box.size == nativeSize else { return }
    let c = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.clear(box)
    c.drawPDFPage(page)
    let raster = Data(bytes: try #require(c.data), count: rendered.count)
    let delta = zip(rendered, raster).map { abs(Int($0) - Int($1)) }.max() ?? 0
    #expect(delta <= 1)
  }
}

@Test(arguments: [false, true])
func scanlinePDFKeepsOrderPixelsAndSoftMasks(transparent: Bool) async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let inputs = [
    try PDFStripSample(directory, width: 29, height: 13, seed: 3),
    try PDFStripSample(directory, width: 7, height: 35, seed: 1),
    try PDFStripSample(directory, width: 19, height: 12, seed: 2),
  ]
  let composition = ShelfComposition(output: .pdf, preservesTransparency: transparent)
  let url = try await composition.export(inputs.map(\.url), to: directory)
  let document = try #require(CGPDFDocument(url as CFURL))
  try #require(document.numberOfPages == inputs.count)
  for (index, input) in inputs.enumerated() {
    try input.check(#require(document.page(at: index + 1)), transparent: transparent)
  }
}

@Test func scanlinePDFAbortsOnWriteErrorAndCancellation() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let source = try PDFStripSample(directory, width: 71, height: 43, seed: 5).url
  let input = try #require(try PNGStripSource(ShelfImageInput(source)))
  let empty = directory.appendingPathComponent("read-only")
  try Data().write(to: empty, options: .withoutOverwriting)
  let readOnly = try FileHandle(forReadingFrom: empty)
  defer { try? readOnly.close() }
  await #expect(throws: CocoaError.self) {
    try await ScanlinePDF.write([input], pages: [CGSize(width: 71, height: 43)], into: ImageWriteStream(readOnly)) { _ in }
  }
  #expect(try Data(contentsOf: empty).isEmpty)
  let composition = ShelfComposition(output: .pdf, preservesTransparency: true)
  for stop in [1, 2] {
    let work = Task {
      try await composition.export([source, source], to: directory) { done in
        if done == stop { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    await #expect(throws: CancellationError.self) { try await work.value }
  }
  let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
  #expect(Set(remaining) == [empty.lastPathComponent, source.lastPathComponent])
}

@Test func scanlinePDFRejectsLateCorruptionAndRetriesCleanly() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let first = try PDFStripSample(directory, width: 31, height: 19, seed: 1)
  let last = try PDFStripSample(directory, width: 51, height: 17, seed: 2)
  let inputs = [first.url, last.url]
  let composition = ShelfComposition(output: .pdf, preservesTransparency: true)
  let clean = try Data(contentsOf: last.url)
  // The PNG header and every pixel are valid. Extra data following IEND must
  // still invalidate both the last page and the already staged first page.
  try (clean + Data("private".utf8)).write(to: last.url, options: .atomic)
  await #expect(throws: PNGStripSource.Failure.corrupt) {
    try await composition.export(inputs, to: directory)
  }
  let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
  #expect(Set(remaining) == Set(inputs.map(\.lastPathComponent)))
  try clean.write(to: last.url, options: .atomic)
  let url = try await composition.export(inputs, to: directory)
  let document = try #require(CGPDFDocument(url as CFURL))
  try #require(document.numberOfPages == 2)
  try last.check(#require(document.page(at: 2)), transparent: true)
}

@Test func scanlinePDFTallPagePreservesAllSourceRows() async throws {
  // 16,653 × (14,400 / 16,653) rounds one ULP above the paper limit.
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let source = try PDFStripSample(directory, width: 1, height: 16_653, seed: 7)
  let composition = ShelfComposition(output: .pdf, preservesTransparency: true)
  let url = try await composition.export([source.url], to: directory)
  let doc = try #require(CGPDFDocument(url as CFURL))
  let page = try #require(doc.page(at: 1))
  try source.check(page, transparent: true, paper: CGSize(width: 1, height: 14_400))
}
