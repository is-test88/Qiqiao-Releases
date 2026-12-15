import AppKit
import Testing
import UniformTypeIdentifiers

@testable import Qiqiao

private let rgba: [[UInt8]] = [
  [1, 8, 77, 100], [2, 1, 3, 0], [3, 4, 5, 255],
  [4, 255, 8, 55], [5, 4, 3, 255], [6, 8, 10, 255],
]

private func imageFixture() throws -> CGImage {
  let data = Data(rgba.flatMap { $0 })
  let provider = try #require(CGDataProvider(data: data as CFData))
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
  let image = CGImage(
    width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
    bytesPerRow: 12, space: space, bitmapInfo: info, provider: provider, decode: nil,
    shouldInterpolate: false, intent: .defaultIntent)
  return try #require(image)
}

private func encodedClip(_ type: UTType, orientation: Int, frames: Int = 1) throws -> Clip {
  let buffer = NSMutableData()
  let target = CGImageDestinationCreateWithData(buffer, type.identifier as CFString, frames, nil)
  let dest = try #require(target)
  let image = try imageFixture()
  for _ in 0..<frames {
    CGImageDestinationAddImage(
      dest, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
  }
  guard CGImageDestinationFinalize(dest) else { throw ClipImage.Failure.encoding }
  return Clip(
    parts: [[type.identifier: buffer as Data]], title: "示例", source: "synthetic",
    size: buffer.length)
}

private func verifyPixels(_ image: CGImage, _ order: [Int], width: Int) throws {
  let bytes = try #require(image.dataProvider?.data)
  #expect(image.width == width && image.height == 6 / width)
  #expect(bytes as Data == Data(order.flatMap { rgba[$0 - 1] }))
}

@Test func clipImageCorrectsAllEightOrientationsAndKeepsAlpha() async throws {
  let orders = [
    [1, 2, 3, 4, 5, 6], [3, 2, 1, 6, 5, 4], [6, 5, 4, 3, 2, 1], [4, 5, 6, 1, 2, 3],
    [1, 4, 2, 5, 3, 6], [4, 1, 5, 2, 6, 3], [6, 3, 5, 2, 4, 1], [3, 6, 2, 5, 1, 4],
  ]
  for type in [UTType.png, .tiff] {
    for orientation in 1...8 {
      var item = try encodedClip(type, orientation: orientation)
      item.pinned = true
      let original = item.parts
      let image = try await ClipImage.render(item)
      let width = orientation < 5 ? 3 : 2
      try verifyPixels(image, orders[orientation - 1], width: width)
      let output = try await ClipImage.output(image)
      #expect(item.pinned && item.parts == original && !output.pinned && item.id != output.id)
      #expect(output.parts.first?.count == 1 && output.parts.first?[UTType.png.identifier] != nil)
      let reread = try await ClipImage.render(output)
      try verifyPixels(reread, orders[orientation - 1], width: width)
    }
  }
}

@Test func clipImageActionsUseDisplayedCoordinates() async throws {
  let image = try imageFixture()
  var t = ClipImage.Transform()
  t.apply(.right)
  try verifyPixels(try await ClipImage.render(image, transform: t), [4, 1, 5, 2, 6, 3], width: 2)
  t.apply(.horizontal)
  try verifyPixels(try await ClipImage.render(image, transform: t), [1, 4, 2, 5, 3, 6], width: 2)
  t.apply(.left)
  try verifyPixels(try await ClipImage.render(image, transform: t), [4, 5, 6, 1, 2, 3], width: 3)
  t.apply(.vertical)
  #expect(t == ClipImage.Transform())
  t.apply(.horizontal)
  let oriented = try encodedClip(.tiff, orientation: 6)
  try verifyPixels(
    try await ClipImage.render(oriented, transform: t), [1, 4, 2, 5, 3, 6], width: 2)
  for _ in 0..<4 { t.apply(.right) }
  try verifyPixels(try await ClipImage.render(image, transform: t), [3, 2, 1, 6, 5, 4], width: 3)
}

@Test func clipImageRejectsUnsafeInputs() async throws {
  for (w, h) in [(0, 1), (16385, 1), (1, 16385), (4000, 3001), (Int.max, Int.max)] {
    #expect(throws: ClipImage.Failure.self) { try ClipImage.checkSize(width: w, height: h) }
  }
  try ClipImage.checkSize(width: 4000, height: 3000)
  let original = try encodedClip(.png, orientation: 1)
  let file = [NSPasteboard.PasteboardType.fileURL.rawValue: Data("file:///tmp/example".utf8)]
  for parts in [original.parts + original.parts, [original.parts[0].merging(file) { a, _ in a }]] {
    let mixed = Clip(parts: parts, title: "", source: "", size: 0)
    #expect(!ClipImage.supports(mixed))
  }
  // Validate the real bytes, even if an imported entry understates its size.
  let oversized = Clip(
    parts: [[UTType.png.identifier: Data(count: 16 * 1024 * 1024 + 1)]],
    title: "", source: "", size: 0)
  await #expect(throws: ClipImage.Failure.limit) { try await ClipImage.render(oversized) }
  let multi = try encodedClip(.tiff, orientation: 1, frames: 2)
  await #expect(throws: ClipImage.Failure.unsupported) { try await ClipImage.render(multi) }
  let damaged = Clip(
    parts: [[UTType.png.identifier: Data([1, 2, 3])]], title: "", source: "", size: 3)
  await #expect(throws: ClipImage.Failure.corrupt) { try await ClipImage.render(damaged) }
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await ClipImage.render(original)
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test @MainActor func clipEditorImageResumeRendersCommittedTransformAndKeepsUndo() async throws {
  let model = Model()
  let item = try encodedClip(.png, orientation: 1)
  model.history.entries = [item]
  model.clipEditor = ClipEditor(copy: item)
  guard case .image(let image) = model.clipEditor else { Issue.record("未打开图片副本"); return }
  image.edits.change { $0.transform.apply(.right) }
  model.select(.awake)
  model.select(.paste)
  guard case .image(let restored) = model.clipEditor else { Issue.record("图片修改丢失"); return }
  #expect(model.clipEditor?.hasChanges == true)
  let rotated = try await ClipImage.render(restored.source, transform: restored.edits.current.transform)
  try verifyPixels(rotated, [4, 1, 5, 2, 6, 3], width: 2)
  restored.edits.undo()
  #expect(model.clipEditor?.hasChanges == false)
  #expect(restored.edits.canRedo)
  model.history.entries.removeAll()
  #expect(model.clipEditor == nil)
}
