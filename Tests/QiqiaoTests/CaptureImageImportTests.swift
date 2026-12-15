import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Qiqiao

private func importedFixture(_ orientation: Int, frames: Int = 1, type: UTType = .tiff) throws
  -> Data
{
  let buffer = NSMutableData()
  let destination = try #require(
    CGImageDestinationCreateWithData(buffer, type.identifier as CFString, frames, nil))
  for frame in 0..<frames {
    let pixels = Data(
      (1...6).flatMap { i -> [UInt8] in [UInt8(i * 36), UInt8(frame * 128), 0, 255] })
    let provider = try #require(CGDataProvider(data: pixels as CFData))
    let color = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let image = try #require(
      CGImage(
        width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 12, space: color,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let properties: [CFString: Any] = [
      kCGImagePropertyOrientation: orientation,
      kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2],
    ]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
  }
  guard CGImageDestinationFinalize(destination) else { throw CaptureImageImport.Failure.invalid }
  return buffer as Data
}

@Test @MainActor func captureImportCorrectsOrientationAndRetainsFirstPage() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let orders = [
    [1, 2, 3, 4, 5, 6], [3, 2, 1, 6, 5, 4], [6, 5, 4, 3, 2, 1], [4, 5, 6, 1, 2, 3],
    [1, 4, 2, 5, 3, 6], [4, 1, 5, 2, 6, 3], [6, 3, 5, 2, 4, 1], [3, 6, 2, 5, 1, 4],
  ]
  for orientation in 1...8 {
    let bytes = try importedFixture(orientation, frames: orientation == 6 ? 2 : 1)
    board.clearContents()
    #expect(board.setData(bytes, forType: .tiff))
    let version = board.changeCount
    let result = try await CaptureImageImport(board: board).load()
    #expect(board.changeCount == version)
    #expect(result.image.width == (orientation < 5 ? 3 : 2))
    #expect(result.image.height == (orientation < 5 ? 2 : 3))
    let pixels = NSBitmapImageRep(cgImage: result.image)
    var reds: [Int] = []
    for y in 0..<pixels.pixelsHigh {
      for x in 0..<pixels.pixelsWide {
        let value = try #require(pixels.colorAt(x: x, y: y)?.redComponent)
        reds.append(Int((value * 255 / 36).rounded()))
      }
    }
    #expect(reds == orders[orientation - 1])
    #expect(result.frames == (orientation == 6 ? 2 : 1))
    #expect((result.title != nil) == (orientation == 6))
  }
}

@Test @MainActor func captureImportRejectsStaleProtectedAndDamagedContents() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let bytes = try importedFixture(1)
  #expect(board.setData(bytes, forType: .tiff))
  let captured = try CaptureImageImport(board: board)
  let cancelled = Task { @MainActor in
    withUnsafeCurrentTask { $0?.cancel() }
    return try await captured.load()
  }
  do {
    _ = try await cancelled.value
    throw CaptureImageImport.Failure.invalid
  } catch is CancellationError {}
  _ = try await captured.load()
  board.clearContents()
  #expect(board.setData(bytes, forType: .tiff))
  #expect(throws: CaptureImageImport.Failure.changed) { try captured.checkCurrent() }
  await #expect(throws: CaptureImageImport.Failure.changed) { try await captured.load() }
  board.clearContents()
  let secret = NSPasteboardItem()
  #expect(secret.setData(bytes, forType: .tiff))
  #expect(secret.setData(Data([1]), forType: .init("org.nspasteboard.ConcealedType")))
  #expect(board.writeObjects([secret]))
  #expect(throws: CaptureImageImport.Failure.protected) { try CaptureImageImport(board: board) }
  board.clearContents()
  #expect(board.setData(Data([1, 2, 3]), forType: .png))
  let broken = try CaptureImageImport(board: board)
  await #expect(throws: CaptureImageImport.Failure.invalid) { try await broken.load() }
  board.clearContents()
  #expect(board.setData(bytes, forType: .png))
  let mislabeled = try CaptureImageImport(board: board)
  await #expect(throws: CaptureImageImport.Failure.invalid) { try await mislabeled.load() }
}

@Test @MainActor func captureImportBoundsAndFileAccess() async throws {
  try CaptureImageImport.checkSize(width: 10_000, height: 5000)
  for (w, h) in [(10_000, 5001), (32768, 1), (1, 32768), (Int.max, Int.max)] {
    #expect(throws: CaptureImageImport.Failure.limit) {
      try CaptureImageImport.checkSize(width: w, height: h)
    }
  }
  let manager = FileManager.default
  let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try manager.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? manager.removeItem(at: root) }
  let file = root.appendingPathComponent("测试.tiff")
  try importedFixture(8).write(to: file)
  let request = CaptureImageImport(file: file)
  let result = try await request.load()
  #expect(result.image.width == 2 && result.image.height == 3)
  try importedFixture(1, frames: 2, type: .gif).write(to: file)
  let animated = try await request.load()
  #expect(animated.frames == 2 && animated.title != nil)
  try importedFixture(1, type: .jpeg).write(to: file)
  let photo = try await request.load()
  #expect(photo.image.width == 3 && photo.image.height == 2)
  let handle = try FileHandle(forWritingTo: file)
  try handle.truncate(atOffset: 128 * 1024 * 1024 + 1)
  try handle.close()
  await #expect(throws: CaptureImageImport.Failure.limit) { try await request.load() }
  try manager.removeItem(at: file)
  await #expect(throws: CaptureImageImport.Failure.unreadable) { try await request.load() }
}

@Test @MainActor func captureFileReferenceUsesOriginalAndRejectsMultipleItems() async throws {
  let manager = FileManager.default
  let file = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
  try importedFixture(6).write(to: file, options: .withoutOverwriting)
  defer { try? manager.removeItem(at: file) }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let entry = NSPasteboardItem()
  let thumbnail = try importedFixture(1)
  #expect(entry.setData(thumbnail, forType: .tiff))
  #expect(entry.setData(file.dataRepresentation, forType: .fileURL))
  #expect(board.writeObjects([entry]))
  let result = try await CaptureImageImport(board: board).load()
  #expect(result.image.width == 2 && result.image.height == 3)
  board.clearContents()
  let entries = [NSPasteboardItem(), NSPasteboardItem()]
  for item in entries { #expect(item.setData(thumbnail, forType: .tiff)) }
  #expect(board.writeObjects(entries))
  #expect(throws: CaptureImageImport.Failure.multiple) { try CaptureImageImport(board: board) }
}
