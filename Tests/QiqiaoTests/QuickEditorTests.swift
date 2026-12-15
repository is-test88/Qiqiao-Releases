import SwiftUI
import Testing
@testable import Qiqiao

@MainActor @Test(arguments: [false, true], [false, true])
func quickEditorShortcutSavesCompositedPNG(lateCancel: Bool, optionHeld: Bool) async throws {
  _ = NSApplication.shared
  let id = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: id))
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer {
    try? FileManager.default.removeItem(at: root)
    defaults.removePersistentDomain(forName: id)
  }
  let quick = QuickDestination(defaults: defaults, read: { Issue.record("unexpected keychain read"); return nil },
                               replace: { _ in Issue.record("unexpected keychain write") })
  try await quick.set(QuickLocation(name: "测试", bookmark: QuickFolder.bookmark(root)), remember: false)
  let canvas = try #require(CGContext(data: nil, width: 256, height: 128, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  canvas.setFillColor(red: 1, green: 0.5, blue: 0, alpha: 1)
  canvas.fill(CGRect(x: 0, y: 0, width: 256, height: 128))
  let image = try #require(canvas.makeImage())
  var result = ""
  var completion: [ShotCompletion] = []
  let panel = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 620),
    styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
  var editor = Editor(image: image, pins: PinBoard(), reading: EditorReading(), quick: quick, activity: panel.activity) { action, note in
    if let action { completion.append(action) }
    result = note
  }
  defaults.set("快速保存测试", forKey: EditorFilename.preferenceKey)
  editor.filenameDefaults = defaults
  editor.optionHeld = { optionHeld }
  if lateCancel {
    editor.writePNG = { data, bookmark, stem in
      let url = try await QuickFolder.save(data, bookmark: bookmark, stem: stem, suffix: "png")
      withUnsafeCurrentTask { $0?.cancel() }
      return url
    }
  }
  let delegate = EditorDelegate()
  var closed = false
  delegate.onClose = { closed = true }
  panel.delegate = delegate
  defer { withExtendedLifetime(delegate) {} }
  panel.isReleasedWhenClosed = false
  defer { panel.close() }
  let view = NSHostingView(rootView: editor)
  panel.contentView = view
  panel.alphaValue = 0
  view.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(100))
  // Use the local keyboard layout and AppKit translation. Never post to the user's session.
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: true))
  key.flags = [.maskCommand, .maskShift]
  let event = try #require(NSEvent(cgEvent: key))
  try #require(panel.performKeyEquivalent(with: event))
  if !lateCancel {
    panel.performClose(nil)
    #expect(!closed)
  }
  let deadline = ContinuousClock.now + .seconds(3)
  while result.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
  let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
  try #require(files.count == 1, "files=\(files.count) progress=\(panel.activity.progress ?? "nil") result=\(result)")
  #expect(files[0].lastPathComponent == "快速保存测试.png")
  #expect(completion == [.saved])
  #expect(result == "已保存 " + files[0].lastPathComponent)
  let bytes = try Data(contentsOf: files[0])
  #expect(bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
  let output = try #require(NSBitmapImageRep(data: bytes))
  panel.performClose(nil)
  #expect(closed)
  #expect(output.pixelsWide == 256 && output.pixelsHigh == 128)
}
