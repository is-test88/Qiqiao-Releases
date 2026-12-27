import AppKit
import Foundation
import Testing
import zlib
@testable import Qiqiao

private func chunk(_ name: String, _ data: Data) -> Data {
  func word(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).bigEndian) { Data($0) } }
  let body = Data(name.utf8) + data
  let crc = body.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
  return word(data.count) + body + word(Int(crc))
}

private func filteredPNG(_ type: UInt8, missing: Bool = false, padding: Bool = false) throws -> Data {
  let width = 11, height = 9
  var raw = Data(), previous = [UInt8](repeating: 0, count: width * 4)
  for y in 0..<(missing ? 1 : height) {
    var line = [UInt8](repeating: 0, count: width * 4)
    for i in line.indices {
      line[i] = UInt8(truncatingIfNeeded: (i + y * 113) * 13)
      if i % 4 == 3 { line[i] = (y + i) % 5 == 0 ? 0 : 255 }
    }
    raw.append(type)
    for i in line.indices {
      let left = i >= 4 ? Int(line[i - 4]) : 0
      let up = Int(previous[i]), corner = i >= 4 ? Int(previous[i - 4]) : 0
      let paeth = left + up - corner
      let nearest = [left, up, corner].min { abs(paeth - $0) < abs(paeth - $1) }!
      let predict = [0, left, up, (left + up) / 2, nearest]
      raw.append(line[i] &- UInt8(predict[Int(type % 5)]))
    }
    previous = line
  }
  var compressed = Data()
  let writer = try DeflateBlocks { compressed.append($0) }
  try writer.append(raw)
  try writer.finish()
  var png = PNGScanlines.header(width: width, height: height)
  if padding { png.append(chunk("IDAT", Data())) }
  png.append(chunk("IDAT", compressed.prefix(1)))
  png.append(chunk("IDAT", compressed.dropFirst()))
  if padding { png.append(chunk("IDAT", Data())) }
  png.append(chunk("IEND", Data()))
  return png
}

@Test func scanlineAcceptsAllFiltersWithSplitAndEmptyChunks() throws {
  let expected = try ExportRasterAudit.cleanPNG(filteredPNG(2))
  for filter in UInt8(0)...4 {
    let png = try filteredPNG(filter, padding: true)
    let rebuilt = try ExportRasterAudit.cleanPNG(png)
    #expect(rebuilt == expected)
    #expect(ExportRasterAudit.isCleanPNG(png))
  }
}

@MainActor @Test func shotBatchRejectsPartialRowsBadFiltersAndMissingTrailersBeforeCounting() async throws {
  let model = Model(), directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  let good = try filteredPNG(0)
  var badEnd = good
  badEnd[badEnd.count - 1] ^= 1
  try await batch.receive(good, ticket: batch.begin())
  let valid = batch.files
  let staged = try Data(contentsOf: #require(valid.first).url)
  // This otherwise valid sample contains nonzero RGB under alpha zero.
  let clean = try ExportRasterAudit.cleanPNG(good)
  #expect(staged != good && staged == clean)
  let file = directory.appendingPathComponent("broken.png")
  let invalid = try [filteredPNG(0, missing: true), filteredPNG(5), filteredPNG(2, missing: true),
                     Data(good.dropLast(12)), badEnd]
  func withMetadata(_ png: Data) -> Data {
    png.prefix(33) + chunk("tEXt", Data("fixture\0old".utf8)) + png.dropFirst(33)
  }
  let imported = withMetadata(good)
  #expect(try ExportRasterAudit.readablePNG(.bytes(imported)))
  #expect(!ExportRasterAudit.isCleanPNG(imported))
  #expect(try ExportRasterAudit.isCleanPNG(ExportRasterAudit.cleanPNG(imported)))
  for bad in invalid + invalid.map(withMetadata) {
    #expect(!ExportRasterAudit.isCleanPNG(bad))
    #expect(try !ExportRasterAudit.readablePNG(.bytes(bad)))
    #expect(throws: (any Error).self) { try ExportRasterAudit.cleanPNG(bad) }
    await #expect(throws: ShotBatch.Failure.invalid) { try await batch.receive(bad, ticket: batch.begin()) }
    #expect(batch.files == valid && batch.count == 1 && batch.pending == nil)
    try bad.write(to: file, options: .atomic)
    for output in [ShelfComposition.Output.pdf, .collage] {
      await #expect(throws: (any Error).self) {
        try await ShelfComposition(output: output, preservesTransparency: true).export([file], to: directory)
      }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["broken.png"])
  }
}

private actor Tamper {
  private(set) var modified = false
  func alter(_ directory: URL, append: Bool) throws {
    let manager = FileManager.default
    guard let stage = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .first(where: { $0.lastPathComponent.hasPrefix(".七巧-") }),
      let url = try manager.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil).first
    else { throw CocoaError(.fileNoSuchFile) }
    let handle = try FileHandle(forUpdating: url)
    defer { try? handle.close() }
    let offset: UInt64 = append ? 1 << 20 : 10
    try handle.seek(toOffset: offset)
    // An equal-length edit, or a tail past the last pending encoder write.
    try handle.write(contentsOf: Data([0x7e]))
    try handle.synchronize()
    modified = true
  }
}

@Test(arguments: [true, false]) func scanlineMustNotPublishModifiedOutput(append: Bool) async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let sample = directory.appendingPathComponent("input.png")
  try filteredPNG(2).write(to: sample)
  for output in [ShelfComposition.Output.collage, .pdf] {
    let attempt = Tamper()
    let job = ShelfComposition(output: output, preservesTransparency: true)
    await #expect(throws: ShelfImages.Failure.changed) {
      try await job.export([sample, sample], to: directory) { done in
        if done == 2 { try? await attempt.alter(directory, append: append) }
      }
    }
    #expect(await attempt.modified)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["input.png"])
  }
}

@MainActor @Test func shotBatchCaptureKeepsReviewUndoAndRedoIndependent() async throws {
  let model = Model(), batch = ShotBatch(model)
  model.shotBatch = batch
  defer { batch.shutdown(discard: true) }
  for i in UInt8(0)...2 { try await batch.receive(filteredPNG(i), ticket: batch.begin()) }
  batch.review()
  let first = batch.files
  batch.remove(first[1].url)
  try await batch.receive(filteredPNG(3), ticket: batch.begin())
  batch.review()
  let added = try #require(batch.files.last)
  #expect(batch.canUndo)
  batch.undo()
  #expect(batch.files == first + [added])
  try await batch.receive(filteredPNG(4), ticket: batch.begin())
  batch.review()
  let last = try #require(batch.files.last)
  #expect(batch.canRedo)
  batch.redo()
  #expect(batch.files == [first[0], first[2], added, last])
  #expect(model.deck.pages.last?.shelf.urls == batch.files.map(\.url))
  batch.undo()
  #expect(batch.files == first + [added, last])
}

@MainActor @Test func shotBatchLargeClipboardSurvivesSourceRemovalAndPreservesOrder() async throws {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  var expected = [Data](), files = [ShelfImageInput]()
  var seed: UInt32 = 4109
  for i in 0..<2 {
    let url = root.appendingPathComponent("\(i).png")
    let writer = try PNGScanlines(width: 768, height: 384)
    var row = [UInt8](repeating: 255, count: 768 * 4)
    for _ in 0..<384 {
      for x in row.indices where x % 4 != 3 {
        seed = seed &* 1664525 &+ 1013904223
        row[x] = UInt8(truncatingIfNeeded: seed >> 24)
      }
      try row.withUnsafeBytes { try writer.append($0, rowBytes: 768 * 4, rows: 1, premultiplied: false) }
    }
    let png = try writer.finish()
    try #require(png.count > 512 * 1024)
    try png.write(to: url, options: .withoutOverwriting)
    files.append(ShelfImageInput(url))
    expected.append(png)
  }
  try await ShotBatchDelivery(files: files).copyOriginals(to: board, original: board.changeCount)
  for file in files { try FileManager.default.removeItem(at: file.url) }
  try await Task.sleep(for: .milliseconds(25))
  let entries = try #require(board.pasteboardItems)
  #expect(entries.count == 2 && entries.allSatisfy { !$0.types.contains(.fileURL) })
  #expect(entries.compactMap { $0.data(forType: .png) } == expected)
}

@Test func scanlineChecksLegacyInterlacedRowsAndSplitFilterBytes() throws {
  // Indexed 8×8 Adam7 at 1 bit. All 15 non-empty scanlines fit in a
  // single packed byte. Split the compressed stream after every byte.
  let signature = Data([0x89,80,78,71,13,10,26,10])
  let header = Data([0,0,0,8, 0,0,0,8, 1,3,0,0,1])
  func encode(_ raw: Data) throws -> Data {
    var stream = Data()
    let blocks = try DeflateBlocks { stream.append($0) }
    try blocks.append(raw)
    try blocks.finish()
    var encoded = signature + chunk("IHDR", header) + chunk("PLTE", Data([0,0,0,255,255,255]))
    for byte in stream { encoded.append(chunk("IDAT", Data([byte]))) }
    encoded.append(chunk("IEND", Data()))
    return encoded
  }
  var rows = Data(repeating: 0, count: 30)
  let valid = try encode(rows)
  #expect(try ExportRasterAudit.readablePNG(.bytes(valid)))
  #expect(!ExportRasterAudit.isCleanPNG(valid))
  let rebuilt = try ExportRasterAudit.cleanPNG(valid)
  #expect(ExportRasterAudit.isCleanPNG(rebuilt))
  #expect(try !ExportRasterAudit.readablePNG(.bytes(encode(rows.dropLast(2)))))
  #expect(try !ExportRasterAudit.readablePNG(.bytes(encode(rows + Data([0])))))
  rows[28] = 5
  #expect(try !ExportRasterAudit.readablePNG(.bytes(encode(rows))))
}

@MainActor @Test func shotBatchRecoveryAndSingleStagingNeverExposeUncheckedBytes() async throws {
  let dirty = try filteredPNG(4)
  let note = Data("test\0private-batch-note".utf8)
  let tagged = dirty.prefix(33) + chunk("tEXt", note) + dirty.dropFirst(33)
  let tail = dirty.dropLast(12) + chunk("tEXt", note) + dirty.suffix(12)
  for raw in try [dirty, tagged, tail, filteredPNG(5), filteredPNG(3, missing: true)] {
    let model = Model(), batch = ShotBatch(model)
    model.shotBatch = batch
    defer { batch.shutdown(discard: true) }
    let ticket = try batch.begin()
    try model.deck.create()
    let invalid = !(try ExportRasterAudit.readablePNG(.bytes(raw)))
    if invalid {
      await #expect(throws: ShotBatch.Failure.invalid) { try await batch.receive(raw, ticket: ticket) }
      #expect(batch.pending == nil && batch.count == 0)
      await #expect(throws: (any Error).self) { try await Model.temporaryShot(raw) }
    } else {
      await #expect(throws: ShotBatch.Failure.stale) { try await batch.receive(raw, ticket: ticket) }
      let allowed = try #require(batch.pending)
      let staged = try await Model.temporaryShot(raw)
      let file = try #require(staged.urls.first)
      #expect(allowed != raw && ExportRasterAudit.isCleanPNG(allowed))
      #expect(allowed.range(of: note) == nil)
      #expect(try ExportRasterAudit.checkedNativePNG(allowed) == allowed)
      let stagedBytes = try withExtendedLifetime(staged) { try Data(contentsOf: file) }
      #expect(stagedBytes == allowed)
      try await batch.receive(allowed, ticket: batch.begin())
      #expect(batch.count == 1 && batch.pending == nil)
      #expect(try Data(contentsOf: #require(batch.files.first).url) == allowed)
    }
  }
}

private func indexedPNG(_ raw: [UInt8], width: Int = 2, height: Int = 1, depth: UInt8 = 8,
  interlaced: Bool = false, palette: Data? = Data([255,0,0,0,255,0]),
  extra: Data = Data(), tail: Data = Data()) throws -> Data {
  var stream = Data()
  let blocks = try DeflateBlocks { stream.append($0) }
  try blocks.append(Data(raw))
  try blocks.finish()
  let header = Data([0,0,0,UInt8(width), 0,0,0,UInt8(height), depth,3,0,0,interlaced ? 1 : 0])
  var png = Data([137,80,78,71,13,10,26,10]) + chunk("IHDR", header)
  if let palette { png.append(chunk("PLTE", palette)) }
  png.append(extra)
  for byte in stream { png.append(chunk("IDAT", Data([byte]))) }
  return png + tail + chunk("IEND", Data())
}

@Test func scanlinePaletteChecksReconstructedIndicesAndChunkOrder() async throws {
  let basic: [UInt8] = [0,0,1]
  let colors = Data([0,0,0,255,255,255])
  let palette = chunk("PLTE", colors)
  let transparent = chunk("tRNS", Data([0,255]))
  let good = try indexedPNG(basic, extra: transparent)
  #expect(try ExportRasterAudit.readablePNG(.bytes(good)))
  #expect(try ExportRasterAudit.isCleanPNG(ExportRasterAudit.cleanPNG(good)))
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  let url = folder.appendingPathComponent("palette.png")
  let invalid = try [
    indexedPNG([0,5,3]), indexedPNG(basic, palette: nil),
    indexedPNG(basic, palette: Data()), indexedPNG(basic, palette: Data([1,2])),
    indexedPNG(basic, extra: palette), indexedPNG(basic, tail: palette),
    indexedPNG(basic, extra: transparent + transparent),
    indexedPNG(basic, extra: chunk("tRNS", Data([0,255,1]))),
    indexedPNG(basic, palette: nil, extra: transparent + palette),
    indexedPNG([0,0], depth: 1, palette: colors + Data([0,0,0])),
    indexedPNG([0,0x30], depth: 2), indexedPNG([0,0x02], depth: 4)
  ]
  for png in invalid {
    #expect(try !ExportRasterAudit.readablePNG(.bytes(png)))
    #expect(throws: (any Error).self) { try ExportRasterAudit.cleanPNG(png) }
    try png.write(to: url, options: .atomic)
    #expect(throws: (any Error).self) { try ShelfImages.inspect(ShelfImageInput(url)) }
  }
  for output in [ShelfComposition.Output.collage, .pdf] {
    await #expect(throws: (any Error).self) {
      try await ShelfComposition(output: output, preservesTransparency: true).export([url, url], to: folder)
    }
  }
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["palette.png"])
}

@Test func scanlinePaletteChecksFiltersPackingPaddingAndAdam7Reset() throws {
  // Each packed row represents two indices. Ignore nonzero low padding bits.
  for (bits, value) in [(2, 0x1f), (4, 0x10)] {
    #expect(try ExportRasterAudit.readablePNG(.bytes(indexedPNG([0,UInt8(value)], depth: UInt8(bits)))))
  }
  // The reconstructed rows are 1,1. Sample all five predictors, including
  // a Sub byte of 255 for a legal 1 -> 0 transition.
  for (kind, line) in [[1,1],[1,0],[0,0],[1,0],[0,0]].enumerated() {
    let raw: [UInt8] = [0,1,1,UInt8(kind),UInt8(line[0]),UInt8(line[1])]
    #expect(try ExportRasterAudit.readablePNG(.bytes(indexedPNG(raw, height: 2))))
    var bad = raw
    bad[5] &+= 1
    #expect(try !ExportRasterAudit.readablePNG(.bytes(indexedPNG(bad, height: 2))))
  }
  #expect(try ExportRasterAudit.readablePNG(.bytes(indexedPNG([1,1,255]))))
  // 2×2 Adam7 has three nonempty passes, comprising 1, 1 and 2 pixels.
  let rows: [UInt8] = [0,1,2,1,4,1,0]
  #expect(try ExportRasterAudit.readablePNG(.bytes(indexedPNG(rows, height: 2, interlaced: true))))
  var invalid = rows
  invalid[6] = 1
  #expect(try !ExportRasterAudit.readablePNG(.bytes(indexedPNG(invalid, height: 2, interlaced: true))))
}

@MainActor @Test func captureImportChecksAllPNGScanlinesBeforeOpeningTheEditor() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  let location = folder.appendingPathComponent("input.png")
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for raw in try [filteredPNG(0, missing: true), filteredPNG(5), indexedPNG([0, 7, 1])] {
    try raw.write(to: location, options: .atomic)
    board.clearContents()
    try #require(board.setData(raw, forType: .png))
    let before = board.changeCount
    for input in try [CaptureImageImport(file: location), CaptureImageImport(board: board)] {
      await #expect(throws: CaptureImageImport.Failure.invalid) { try await input.load() }
    }
    #expect(board.changeCount == before && board.data(forType: .png) == raw)
  }
  let valid = try indexedPNG([0, 1, 0], extra: chunk("tRNS", Data([0,255])))
  try valid.write(to: location, options: .atomic)
  let result = try await CaptureImageImport(file: location).load()
  #expect(result.frames == 1 && result.image.width == 2 && result.image.height == 1)
}

private func animationPNG(frames: Int, poster: Bool = false, missing: Bool = false,
                          firstFilter: UInt8 = 0, partial: Bool = false, shortSecond: Bool = false) throws -> Data {
  func word(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).bigEndian) { Data($0) } }
  func frame(_ bad: Bool, filter: UInt8 = 0, index: Int = -1) throws -> Data {
    var data = Data()
    let writer = try DeflateBlocks { data.append($0) }
    let small = index == 0 && partial
    let color: [UInt8] = index < 0 ? [0, 0, 255, 255] : index == 0 ? [255, 0, 0, 255] : [0, 255, 0, 255]
    var row = Data([filter])
    for _ in 0..<(small ? 7 : 11) { row.append(contentsOf: color) }
    for _ in 0..<(bad ? 1 : small ? 5 : 9) {
      try writer.append(row)
    }
    try writer.finish()
    return data
  }
  var png = PNGScanlines.header(width: 11, height: 9)
  png.append(chunk("acTL", word(frames) + word(0)))
  var n = 0
  if poster { png.append(chunk("IDAT", try frame(false))) }
  for index in 0..<frames {
    let small = index == 0 && partial
    var control = word(n) + word(small ? 7 : 11) + word(small ? 5 : 9)
    control.append(word(small ? 3 : 0) + word(small ? 1 : 0))
    control.append(Data([0, 1, 0, 10, 0, 0]))
    png.append(chunk("fcTL", control))
    n += 1
    let bytes = try frame((index == 0 && missing) || (index == 1 && shortSecond),
                          filter: index == 0 ? firstFilter : 0, index: index)
    if index == 0 && !poster {
      png.append(chunk("IDAT", bytes))
    } else {
      for piece in [bytes.prefix(2), bytes.dropFirst(2)] {
        png.append(chunk("fdAT", word(n) + piece))
        n += 1
      }
    }
  }
  png.append(chunk("IEND", Data()))
  return png
}

@MainActor @Test(arguments: [false, true])
func captureImportSkipsAPNGPosterAndNeverSubstitutesALaterFrame(partial: Bool) async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(CGContext(data: nil, width: 11, height: 9, bitsPerComponent: 8, bytesPerRow: 44,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setBlendMode(.copy)
  for frames in 1...4 {
    for truncated in [false, true] {
      let png = try animationPNG(frames: frames, poster: true, partial: partial, shortSecond: truncated)
      board.clearContents()
      try #require(board.setData(png, forType: .png))
      let result = try await CaptureImageImport(board: board).load()
      #expect(result.frames == frames && result.image.width == 11 && result.image.height == 9)
      let output = try await EditorExport.encode(result.image, marks: [], options: ShelfImages())
      let rgb = try #require(NSBitmapImageRep(data: output)?.cgImage)
      context.draw(rgb, in: CGRect(x: 0, y: 0, width: 11, height: 9))
      let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
      for i in 0..<99 {
        let isRed = !partial || ((3..<10).contains(i % 11) && (1..<6).contains(i / 11))
        let offset = i * 4, value: UInt8 = isRed ? 255 : 0
        #expect(pixels[offset] == value && pixels[offset + 1] == 0 &&
                pixels[offset + 2] == 0 && pixels[offset + 3] == value)
      }
    }
  }
}

@MainActor @Test(arguments: [1, 2, 3])
func captureImportValidatesFirstAPNGFrameWithoutAllowingAnimatedDeliveries(frames: Int) async throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: file) }
  for poster in [false, true] {
    let valid = try animationPNG(frames: frames, poster: poster)
    #expect(try ExportRasterAudit.readableFirstFrame(valid))
    #expect(try !ExportRasterAudit.readablePNG(.bytes(valid)))
    #expect(!ExportRasterAudit.isCleanPNG(valid))
    try valid.write(to: file, options: .atomic)
    let selected = try await CaptureImageImport(file: file).load()
    #expect(selected.image.width == 11 && selected.image.height == 9)
    for raw in try [animationPNG(frames: frames, poster: poster, missing: true),
                    animationPNG(frames: frames, poster: poster, firstFilter: 5)] {
      #expect(try !ExportRasterAudit.readableFirstFrame(raw))
      try raw.write(to: file, options: .atomic)
      board.clearContents()
      try #require(board.setData(raw, forType: .png))
      let before = board.changeCount
      for input in try [CaptureImageImport(file: file), CaptureImageImport(board: board)] {
        await #expect(throws: CaptureImageImport.Failure.invalid) { try await input.load() }
      }
      #expect(board.changeCount == before && board.data(forType: .png) == raw)
    }
  }
}
