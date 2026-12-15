import AppKit
import Testing

@testable import Qiqiao

private func previewSample() throws -> CGImage {
  let c = try #require(
    CGContext(
      data: nil, width: 128, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  c.setFillColor(gray: 1, alpha: 1)
  c.fill(CGRect(x: 0, y: 0, width: 128, height: 64))
  return try #require(c.makeImage())
}

@MainActor @Test func previewHandsOffPrivateFlattenedCopy() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? fm.removeItem(at: root) }
  let service = EditorPreview(directory: root)
  let sample = try previewSample()
  let region = [CGPoint.zero, CGPoint(x: 0.5, y: 1)]
  let marks = [Mark(ink: .redact, points: region), Mark(ink: .highlight, points: region)]
  var opened: URL?
  try await service.handoff(sample, marks: marks) { url in
    opened = url
    let folder = try fm.attributesOfItem(atPath: root.path)
    let file = try fm.attributesOfItem(atPath: url.path)
    #expect(folder[.posixPermissions] as? Int == 0o700)
    #expect(file[.posixPermissions] as? Int == 0o400)
    let image = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
    #expect(image.pixelsWide == 128 && image.pixelsHigh == 64)
    #expect(image.colorAt(x: 32, y: 32)?.redComponent == 0)
    #expect(image.colorAt(x: 96, y: 32)?.redComponent == 1)
  }
  let url = try #require(opened)
  #expect(fm.fileExists(atPath: url.path))
  #expect(NSBitmapImageRep(cgImage: sample).colorAt(x: 32, y: 32)?.redComponent == 1)
  service.close()
  #expect(!fm.fileExists(atPath: url.path))
}

@MainActor @Test func previewFailureAndCancellationLeaveNoCopy() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? fm.removeItem(at: root) }
  let service = EditorPreview(directory: root)
  let source = try previewSample()
  do {
    try await service.handoff(source, marks: []) { _ in throw CocoaError(.fileReadUnknown) }
    Issue.record("应返回打开失败")
  } catch let error as CocoaError { #expect(error.code == .fileReadUnknown) }
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    try await service.handoff(source, marks: []) { _ in Issue.record("取消后不应交接文件") }
  }
  do {
    try await task.value
    Issue.record("应返回取消")
  } catch is CancellationError {}
  let leftover = try fm.contentsOfDirectory(atPath: root.path)
  #expect(leftover.isEmpty)
}

@MainActor @Test func previewExpiryAndRecoveryAvoidUnrelatedFiles() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? fm.removeItem(at: root) }
  let sample = try previewSample()
  let service = EditorPreview(directory: root, lifetime: 0.05)
  try await service.handoff(sample, marks: []) { _ in }
  for _ in 0..<100 {
    if try fm.contentsOfDirectory(atPath: root.path).isEmpty { break }
    try await Task.sleep(for: .milliseconds(10))
  }
  let remaining = try fm.contentsOfDirectory(atPath: root.path)
  #expect(remaining.isEmpty)
  let sentinel = root.appendingPathComponent("keep.png")
  try Data([7]).write(to: sentinel)
  let pending = EditorPreview(directory: root)
  try await pending.handoff(sample, marks: []) { _ in }
  let relaunched = EditorPreview(directory: root)
  relaunched.recover(now: Date().addingTimeInterval(601))
  let names = try fm.contentsOfDirectory(atPath: root.path)
  #expect(names == ["keep.png"])
  relaunched.close()
  pending.close()
}
