import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
import zlib

@testable import Qiqiao

private func withImageFile(_ data: Data, _ test: (URL) async throws -> Void) async throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  try data.write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  try await test(file)
}

@Test func scanlinesRoundTripPaddingAndHighEntropyAcrossBlocks() async throws {
  let width = 431, height = 191, stride = width * 4 + 19
  var source = Data(count: stride * height), expected = Data()
  source.withUnsafeMutableBytes { (b: UnsafeMutableRawBufferPointer) in
    var seed: UInt32 = 193
    for i in b.indices {
      seed = seed &* 1_664_525 &+ 1_013_904_223
      b[i] = UInt8(truncatingIfNeeded: seed >> 16)
    }
    for y in 0..<height {
      for x in 0..<width {
        let i = y * stride + x * 4
        let a = x == 0 ? 0 : x == 1 ? 1 : x == 2 ? 128 : 255
        b[i + 3] = UInt8(a)
        for k in 0..<3 {
          let channel = a == 0 ? 213 : Int(b[i+k]) * a / 255
          b[i+k] = UInt8(channel)
          expected.append(a == 0 ? 0 : UInt8((channel * 255 + a / 2) / a))
        }
        expected.append(UInt8(a))
      }
    }
  }
  let writer = try PNGScanlines(width: width, height: height)
  try source.withUnsafeBytes { bytes in
    try writer.append(UnsafeRawBufferPointer(rebasing: bytes[..<stride]), rowBytes: stride, rows: 1)
    try writer.append(UnsafeRawBufferPointer(rebasing: bytes[stride...]), rowBytes: stride, rows: height - 1)
  }
  let png = try writer.finish()
  try #require(png.count > 3 * 65_536)
  #expect(ExportRasterAudit.isCleanPNG(png))
  #expect(throws: (any Error).self) { try writer.finish() }
  try await withImageFile(png) { url in
    let image = try #require(try PNGStripSource(ShelfImageInput(url)))
    var decoded = Data()
    try image.readRows { decoded.append(contentsOf: $0) }
    #expect(decoded == expected)
    #expect(try image.sanitizedPNG() == png)
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let raster = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(raster.width == width && raster.height == height && raster.bitsPerComponent == 8)
    try png.write(to: url, options: .atomic)
    #expect(throws: ShelfImages.Failure.sourceChanged) { try image.readRows { _ in } }
  }
}

// A Data value may retain an unlinked file even after its last descriptor
// closes. Check the actual backing region, not just the directory contents.
private func fileBacked(_ data: Data) throws -> Bool {
  try data.withUnsafeBytes { raw in
    guard let p = raw.baseAddress else { throw CocoaError(.fileReadUnknown) }
    let start = mach_vm_address_t(UInt(bitPattern: p))
    var address = start, size: mach_vm_size_t = 0
    var depth: natural_t = 64, region = vm_region_submap_info_data_64_t()
    let n = MemoryLayout.size(ofValue: region) / MemoryLayout<integer_t>.size
    var count = mach_msg_type_number_t(n)
    let status = withUnsafeMutablePointer(to: &region) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: n) {
        mach_vm_region_recurse(mach_task_self_, &address, &size, &depth, $0, &count)
      }
    }
    guard status == KERN_SUCCESS, address <= start, start - address < size, region.is_submap == 0
    else { throw CocoaError(.fileReadUnknown) }
    return region.external_pager != 0
  }
}

private func noisyScreenshot(width: Int) throws -> CGImage {
  let height = 1_000
  var bytes = Data(count: width * height * 4)
  bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
    var state: UInt32 = 71
    for i in stride(from: 0, to: raw.count, by: 4) {
      state = state &* 1_664_525 &+ 1_013_904_223
      raw[i] = UInt8(truncatingIfNeeded: state >> 8)
      raw[i + 1] = UInt8(truncatingIfNeeded: state >> 16)
      raw[i + 2] = UInt8(truncatingIfNeeded: state >> 24)
      raw[i + 3] = 255
    }
  }
  let provider = try #require(CGDataProvider(data: bytes as CFData))
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
    bytesPerRow: width * 4, space: space,
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

@Test func optInPinRebuildUsesVerifiedSnapshotWithoutChangingFreshPinPolicy() async throws {
  let image = try noisyScreenshot(width: 3_200)
  let legacy = try Flatten.encodePNG(image)
  try #require(legacy.count >= LargeImageBuffer.threshold)
  let reference = try await Flatten.png(image, marks: [])
  try #require(legacy != reference)
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appendingPathComponent("opt-in.png")
  let identity = try PinCacheFile.store(legacy, at: url)
  let result = try await PinCacheFile.restore(url, expected: identity)
  try FileManager.default.removeItem(at: url)
  #expect(result.file == nil)
  #expect(result.image.png == reference)
  #expect(try !fileBacked(reference))
  if try ImageWriteStream.withAnonymousFile({
    LocalStorage.hasSpace(on: $0.fileDescriptor, for: 2 * reference.count, localOnly: true) == true
  }) == true {
    #expect(try fileBacked(result.image.png))
  }
}

@Test(arguments: [1_200, 1_600])
func screenshotAndEditorKeepPinsOffDisk(width: Int) async throws {
  let image = try noisyScreenshot(width: width)
  let capture = try await Flatten.png(image, marks: [])
  let edited = try await EditorExport.encode(image, marks: [], options: ShelfImages())
  let delivered = try await Flatten.png(image, marks: [], storage: .delivery)
  try #require(delivered.count > 1 << 20 && (delivered.count > 4 << 20) == (width == 1_600))
  // The delivery path legitimately falls back to RAM on a full volume.
  if try ImageWriteStream.withAnonymousFile({
    LocalStorage.hasSpace(on: $0.fileDescriptor, for: 2 * delivered.count, localOnly: true) == true
  }) == true {
    #expect(try fileBacked(delivered))
  }
  let pin = try await PinImage.render(image, marks: [])
  #expect(try !fileBacked(capture))
  #expect(try !fileBacked(edited))
  #expect(try !fileBacked(pin.png))
  #expect(capture == delivered && edited == delivered && pin.png == delivered)
}

@Test func largeRenderedPNGSurvivesScratchCloseAndRetriesOnlyStorageErrors() async throws {
  let width = 1_301, height = 1_024, stride = width * 4
  var pixels = Data(count: stride * height)
  pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
    var seed: UInt32 = 781
    for i in bytes.indices {
      seed = seed &* 1_664_525 &+ 1_013_904_223
      bytes[i] = UInt8(truncatingIfNeeded: seed >> 24)
    }
  }
  var passes = 0
  func draw(_ writer: PNGScanlines) throws {
    passes += 1
    try pixels.withUnsafeBytes {
      try writer.append($0, rowBytes: stride, rows: height, premultiplied: false)
    }
  }
  let reference = try PNGScanlines(width: width, height: height, profile: .displayP3)
  try draw(reference)
  let original = try reference.finish()
  try #require(original.count > 4 << 20)
  let result = try PNGScanlines.rendered(width: width, height: height, profile: .displayP3,
                                        storage: .delivery, draw: draw)
  #expect(passes == 2 && original == result)
  // Run out of space after writing the first blocks. The input is immutable
  // and must be replayed exactly once without a partial image escaping.
  let available = try ImageWriteStream.withAnonymousFile { _ in true } == true
  let retry = try PNGScanlines.rendered(width: width, height: height, profile: .displayP3,
                                       storage: .delivery, scratchBudget: 4 << 20, draw: draw)
  #expect(passes == (available ? 4 : 3) && result == retry)
  let beforeFallback = passes
  let fallback = try PNGScanlines.rendered(width: width, height: height, profile: .displayP3,
                                          storage: .delivery, scratchBudget: 0, draw: draw)
  #expect(passes == beforeFallback + 1 && result == fallback)
  enum InputError: Error { case unavailable }
  #expect(throws: InputError.unavailable) {
    try PNGScanlines.rendered(width: width, height: height, storage: .delivery) { writer in
      try draw(writer)
      throw InputError.unavailable
    }
  }
  #expect(passes == beforeFallback + 2)
  try await withImageFile(result) { url in
    let batch = ShotBatchDelivery(files: [ShelfImageInput(url)])
    let copied = try await batch.originals()
    let retried = try await batch.originals(scratchBudget: 4 << 20)
    let unavailable = try await batch.originals(scratchBudget: 0)
    #expect(copied == retried && copied == unavailable && copied.count == 1)
    #expect(ExportRasterAudit.isCleanPNG(try #require(copied.first)))
  }
  let source = try #require(CGImageSourceCreateWithData(result as CFData, nil))
  let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(image.width == width && image.height == height && image.colorSpace?.name == CGColorSpace.displayP3)
  #expect(CGImageSourceGetCount(source) == 1 && CGImageSourceGetStatus(source) == .statusComplete)
}

@Test func scanlinesRejectMissingRowsShortWritesAndSurplusData() async throws {
  enum Fault: Error { case disk }
  let part = try PNGScanlines(width: 10, height: 3)
  #expect(throws: (any Error).self) { try part.finish() }
  #expect(throws: (any Error).self) {
    try Data(count: 39).withUnsafeBytes { try part.append($0, rowBytes: 40, rows: 1) }
  }
  #expect(throws: (any Error).self) { try PNGScanlines(width: Int.max, height: 20) }
  let fault = try PNGScanlines(width: 10, height: 3) { block in
    if !block.starts(with: [137, 80, 78, 71]) { throw Fault.disk }
  }
  try Data(count: 120).withUnsafeBytes { try fault.append($0, rowBytes: 40, rows: 3) }
  #expect(throws: Fault.disk) { try fault.finish() }
  #expect(throws: (any Error).self) { try fault.finish() }

  let writer = try PNGScanlines(width: 10, height: 3)
  try Data(repeating: 255, count: 120).withUnsafeBytes { try writer.append($0, rowBytes: 40, rows: 3) }
  let clean = try writer.finish()
  var wrongCRC = clean
  wrongCRC[wrongCRC.count - 13] ^= 7
  var surplus = clean
  let idat = try #require(clean.range(of: Data("IDAT".utf8)))
  surplus.insert(contentsOf: clean[(idat.lowerBound-4)..<(clean.endIndex-12)], at: clean.endIndex - 12)
  for bad in [wrongCRC, surplus, clean + clean, Data(clean.dropLast())] {
    try await withImageFile(bad) { url in
      #expect(throws: (any Error).self) {
        guard let image = try PNGStripSource(ShelfImageInput(url)) else { throw PNGStripSource.Failure.corrupt }
        try image.readRows { _ in }
      }
    }
  }
}

@Test func scanlinesCleanHiddenColorWithoutChangingNextRowPredictor() async throws {
  let prefix = PNGScanlines.header(width: 1, height: 2)
  var deflated = Data()
  let blocks = try DeflateBlocks { deflated.append($0) }
  // Row 1 (hidden) = 30,40,50,0. Row 2 (visible) = 31,42,53,255.
  try blocks.append(Data([2, 30,40,50,0, 2, 1,2,3,255]))
  try blocks.finish()
  func number(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
  let chunk = Data("IDAT".utf8) + deflated
  let crc = chunk.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
  var image = prefix + number(deflated.count) + chunk + number(Int(crc))
  image.append(contentsOf: [0,0,0,0,73,69,78,68,174,66,96,130])
  try await withImageFile(image) { url in
    let source = try #require(try PNGStripSource(ShelfImageInput(url)))
    var bytes = Data()
    try source.readRows { bytes.append(contentsOf: $0) }
    #expect(bytes == Data([0,0,0,0,31,42,53,255]))
    let safe = try source.sanitizedPNG()
    #expect(safe != image && ExportRasterAudit.isCleanPNG(safe))
  }
}

@Test func scanlineMarksAndOpaqueMasksMatchFullResolutionAcrossEverySeam() async throws {
  let w = 1163, h = 789, stride = w * 4
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
    bytesPerRow: stride, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.setFillColor(red: 0.95, green: 0.91, blue: 0.8, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: w, height: h))
  c.clear(CGRect(x: 0, y: 0, width: 47, height: h))
  let marks = [
    Mark(ink: .box, points: [.init(x: 0.2, y: 0.1), .init(x: 0.9, y: 0.91)]),
    Mark(ink: .line, points: [.zero, .init(x: 0.94, y: 0.92), .init(x: 0.14, y: 0.1)]),
    Mark(ink: .number, points: [.init(x: 0.29, y: 0.57)], weight: 2, caption: "13"),
    Mark(ink: .mosaic, points: [.init(x: 0.34, y: 0.05), .init(x: 0.62, y: 0.93)]),
    Mark(ink: .redact, points: [.init(x: 0.58, y: 0.47), .init(x: 0.78, y: 0.88)]),
  ]
  let base = try #require(c.makeImage())
  let raster = try #require(Flatten.image(base, marks: marks))
  let payload = try #require(raster.dataProvider?.data) as Data
  let full = try PNGScanlines(width: w, height: h)
  try payload.withUnsafeBytes { try full.append($0, rowBytes: raster.bytesPerRow, rows: h) }
  let bytes = try await Flatten.png(base, marks: marks)
  #expect(try full.finish() == bytes)
  c.setFillColor(red: 0.01, green: 0, blue: 0, alpha: 1)
  c.fill(CGRect(x: 462, y: 91, width: 182, height: h - 178))
  let variant = try #require(c.makeImage())
  #expect(try await Flatten.png(variant, marks: marks) == bytes)
}
