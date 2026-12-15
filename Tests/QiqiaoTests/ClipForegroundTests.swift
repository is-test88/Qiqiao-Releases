import CoreImage
import Testing

@testable import Qiqiao

private func foregroundSource() throws -> CGImage {
  let c = try #require(
    CGContext(
      data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.clear(CGRect(x: 0, y: 0, width: 4, height: 2))
  c.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
  c.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
  return try #require(c.makeImage())
}

private func foregroundMask(_ rows: [[Float]]) throws -> CVPixelBuffer {
  var raw: CVPixelBuffer?
  let status = CVPixelBufferCreate(
    nil, rows[0].count, rows.count,
    kCVPixelFormatType_OneComponent32Float, nil, &raw)
  #expect(status == kCVReturnSuccess)
  let mask = try #require(raw)
  CVPixelBufferLockBaseAddress(mask, [])
  defer { CVPixelBufferUnlockBaseAddress(mask, []) }
  let pixels = try #require(CVPixelBufferGetBaseAddress(mask))
  for (y, row) in rows.enumerated() {
    let base = pixels.advanced(by: y * CVPixelBufferGetBytesPerRow(mask)).assumingMemoryBound(
      to: Float.self)
    for (x, value) in row.enumerated() { base[x] = value }
  }
  return mask
}

private func foregroundRGBA(_ image: CGImage) throws -> [UInt8] {
  let c = try #require(
    CGContext(
      data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ))
  c.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 2))
  let data = try #require(c.data)
  return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 32))
}

@Test func foregroundMultipliesAlphaAndKeepsSource() throws {
  let source = try foregroundSource()
  let before = try foregroundRGBA(source)
  let mask = try foregroundMask([[0, 0.5, 1, 1], [1, 1, 1, 1]])
  let result = try ClipForeground.apply(mask, to: source)
  #expect(result.width == source.width && result.height == source.height)
  let after = try foregroundRGBA(result)
  #expect(Array(after[0..<4]) == [0, 0, 0, 0])
  #expect(abs(Int(after[7]) - 64) <= 1)
  #expect(abs(Int(after[4]) - 64) <= 1)
  #expect(abs(Int(after[11]) - 128) <= 1)
  #expect(after[15] == 0)
  #expect(abs(Int(after[19]) - 128) <= 1)
  let original = try foregroundRGBA(source)
  #expect(original == before)
}

@Test func foregroundRejectsEmptyOrMisalignedMask() throws {
  let source = try foregroundSource()
  for (rows, expected): ([[Float]], ClipForeground.Failure) in [
    ([[0, 0, 0, 1], [0, 0, 0, 1]], .noSubject), ([[1]], .processing),
  ] {
    let mask = try foregroundMask(rows)
    do {
      _ = try ClipForeground.apply(mask, to: source)
      Issue.record("应拒绝空白或尺寸不符的前景")
    } catch let failure as ClipForeground.Failure {
      #expect(failure == expected)
    }
  }
}

@Test func foregroundHonorsCancellationBeforeVision() async throws {
  let source = try foregroundSource()
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await ClipForeground.removeBackground(source)
  }
  do {
    _ = try await task.value
    Issue.record("已取消的任务不应返回图像")
  } catch is CancellationError {}
}
