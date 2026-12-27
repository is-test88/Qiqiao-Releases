import SwiftUI
import Testing
@testable import Qiqiao

@MainActor @Test func shotClipboardNeverReplacesNewerContents() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let transaction = ShotClipboard(board)
  board.clearContents()
  try #require(board.setString("另一份内容", forType: .string))
  let revision = board.changeCount
  #expect(transaction.commit(Data([1])) == .changed)
  #expect(ShotClipboard(board).commit(Data()) == .failed)
  #expect(board.changeCount == revision)
  #expect(board.string(forType: .string) == "另一份内容")
}

@MainActor @Test func shotEditorCopiesOnlyAfterSuccessfulEncoding() async throws {
  _ = NSApplication.shared
  let canvas = try #require(CGContext(data: nil, width: 120, height: 64, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let image = try #require(canvas.makeImage())
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  var results: [ShotCompletion] = []
  let panel = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 620),
    styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
  panel.isReleasedWhenClosed = false
  let delegate = EditorDelegate()
  var closed = false
  delegate.onClose = { closed = true }
  panel.delegate = delegate
  defer { withExtendedLifetime(delegate) {} }
  var attempts = 0
  let editor = Editor(image: image, pins: PinBoard(), reading: EditorReading(), quick: QuickDestination(),
    activity: panel.activity, copyBoard: { attempts += 1; return board }) { result, _ in
    if let result { results.append(result) }
  }
  defer { panel.close() }
  let view = NSHostingView(rootView: editor)
  panel.contentView = view
  panel.alphaValue = 0
  view.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(100))
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true))
  key.flags = []
  let event = try #require(NSEvent(cgEvent: key))
  try #require(panel.performKeyEquivalent(with: event))
  try #require(attempts == 1)
  panel.close()
  #expect(!closed)
  board.clearContents()
  try #require(board.setString("保留", forType: .string))
  for _ in 0..<80 where attempts < 2 {
    try await Task.sleep(for: .milliseconds(25))
    try #require(results.isEmpty && board.string(forType: .string) == "保留")
    _ = panel.performKeyEquivalent(with: event)
  }
  try #require(attempts == 2)
  for _ in 0..<80 where results.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
  #expect(results == [.copied])
  panel.close()
  #expect(closed)
  let bytes = try #require(board.data(forType: .png))
  let saved = try #require(NSBitmapImageRep(data: bytes))
  #expect(saved.pixelsWide == 120 && saved.pixelsHigh == 64)
}

@MainActor @Test(arguments: [0, 17])
func shotCopyKeepsExactBoundariesAfterSourceIsReleased(offset: Int) throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let page = Int(getpagesize())
  let count = page * 32 + 19
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let expected = Data(repeating: 42, count: count - 1) + Data([129])
  let source = Data(repeating: 231, count: offset) + expected + Data(repeating: 237, count: page)
  try source.write(to: file, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: file) }
  let stamp = board.clearContents()
  try autoreleasepool {
    let backing = try Data(contentsOf: file, options: .alwaysMapped)
    let value = backing[offset..<(offset + count)]
    try #require(ShotClipboard(board).commit(value) == .copied)
  }
  let writer = try FileHandle(forWritingTo: file)
  try writer.write(contentsOf: Data(repeating: 211, count: source.count))
  try writer.close()
  #expect(board.changeCount == stamp + 1)
  #expect(board.data(forType: .png) == expected)
}
