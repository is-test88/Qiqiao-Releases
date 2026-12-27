import SwiftUI
import Testing

@testable import Qiqiao

@MainActor @Test func editorReselectBlocksReturnAndEscRestoresOriginal() async throws {
  _ = NSApplication.shared
  func sample(_ width: Int) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: 64, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    return try #require(context.makeImage())
  }
  let original = try sample(120)
  let next = try sample(200)
  let bounds = CGRect(x: 0, y: 0, width: 200, height: 64)
  let display = ShotDisplay(id: 0, frame: bounds, quartz: bounds, scale: 1)
  let area = try ShotArea(bounds, on: display)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  var requested = 0
  var attempts = 0
  var results: [ShotCompletion?] = []
  let editor = Editor(image: original, pins: PinBoard(), reading: EditorReading(), quick: QuickDestination(),
    copyBoard: { attempts += 1; return board },
    selection: EditorSelection(area: nil, shadow: false, request: { _, reply in
      requested += 1
      reply(.success((next, area)))
    }, accepted: { _ in Issue.record("未经确认就接受了新图") })) { result, _ in results.append(result) }
  let panel = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 620),
    styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
  panel.isReleasedWhenClosed = false
  defer { panel.close() }
  let view = NSHostingView(rootView: editor)
  panel.contentView = view
  panel.alphaValue = 0
  view.layoutSubtreeIfNeeded()
  func send(_ code: CGKeyCode, flags: CGEventFlags = []) throws -> Bool {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    key.flags = flags
    let event = try #require(NSEvent(cgEvent: key))
    return panel.performKeyEquivalent(with: event)
  }
  // Host layouts and the detached migration finish on different turns under load.
  // Stop at the first handled key so an Esc can never dismiss the restored editor.
  func dispatchWhenReady(_ code: CGKeyCode, flags: CGEventFlags = []) async throws -> Bool {
    for _ in 0..<100 {
      view.layoutSubtreeIfNeeded()
      if try send(code, flags: flags) { return true }
      try await Task.sleep(for: .milliseconds(30))
    }
    return false
  }
  try #require(try await dispatchWhenReady(15, flags: [.maskCommand, .maskShift]))
  try #require(requested == 1)
  // The original default button can still be registered until SwiftUI redraws.
  _ = try send(36)
  _ = try send(36, flags: .maskAlternate)
  try #require(attempts == 0 && results.isEmpty)
  try await Task.sleep(for: .milliseconds(200))
  _ = try send(36)
  _ = try send(36, flags: .maskAlternate)
  try #require(attempts == 0 && results.isEmpty)
  try #require(try await dispatchWhenReady(53))
  try await Task.sleep(for: .milliseconds(150))
  try #require(results.isEmpty)
  try #require(try await dispatchWhenReady(36))
  for _ in 0..<80 where results.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
  try #require(results == [.copied])
  #expect(attempts == 1)
  let bytes = try #require(board.data(forType: .png))
  let saved = try #require(NSBitmapImageRep(data: bytes))
  #expect(saved.pixelsWide == 120 && saved.pixelsHigh == 64)
}
