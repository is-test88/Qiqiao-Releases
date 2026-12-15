import SwiftUI
import Testing
@testable import Qiqiao

@Test func clipCardBoundsAndPreferences() throws {
  let name = "layout." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  #expect(ClipNavigation.cards(defaults))
  ClipNavigation.save(cards: false, to: defaults)
  #expect(!ClipNavigation.cards(defaults))
  ClipNavigation.save(cards: true, to: defaults)
  #expect(ClipNavigation.cards(defaults))
  for n in [1, 3, 10000] {
    #expect(ClipNavigation.index(0, step: -1, count: n) == 0)
    #expect(ClipNavigation.index(n - 1, step: 1, count: n) == n - 1)
    #expect(ClipNavigation.index(n, step: -1, count: n) == nil)
  }
  #expect(ClipNavigation.index(0, step: 1, count: 0) == nil)
  #expect(ClipNavigation.index(2, step: 1, count: 8) == 3)
  #expect(ClipNavigation.index(2, step: -1, count: 8) == 1)
}

@Test func clipCardLongPreviewKeepsUnicode() {
  for n in 4092...4098 {
    let text = String(repeating: "x", count: n) + String(repeating: "七巧🧩𠮷\n", count: 2200)
    let bytes = Data(("padding" + text).utf8).dropFirst(7)
    let restored = (0..<ClipPreviewText.count(bytes)).map { ClipPreviewText.span(bytes, $0) }.joined()
    #expect(restored == text)
  }
  #expect(ClipPreviewText.count(Data()) == 0)
}

@MainActor @Test func clipCardPreviewExpiresOnRemoval() async throws {
  _ = NSApplication.shared
  let model = Model()
  model.select(.paste)
  let clips = (0..<12).map { i in
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data("text-\(i)".utf8)]],
         title: "text-\(i)", source: "fixture", size: 7)
  }
  model.history.entries = clips
  let window = Popup(contentRect: NSRect(x: 0, y: 0, width: 716, height: 466),
                     styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  let root = NSHostingView(rootView: Panel(model: model))
  window.contentView = root
  window.alphaValue = 0
  root.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(180))
  model.clipPreview = ClipVersion(clips[6])
  root.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(80))
  #expect(model.clipPreview?.matches(clips[6]) == true)
  model.history.entries.remove(at: 6)
  for _ in 0..<80 where model.clipPreview != nil {
    root.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(model.clipPreview == nil)
  model.clipPreview = ClipVersion(clips[8])
  model.select(.shelf)
  #expect(model.clipPreview == nil)
}

@MainActor @Test func clipCardNativeNavigation() async throws {
  _ = NSApplication.shared
  let model = Model()
  model.select(.paste)
  let clips = (0..<12).map { i in
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data("sample-\(i)".utf8)]],
         title: "sample-\(i)", source: "sample", size: 8)
  }
  model.history.entries = clips
  let window = Popup(contentRect: NSRect(x: 0, y: 0, width: 716, height: 466),
                     styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  let root = NSHostingView(rootView: Panel(model: model))
  window.contentView = root
  window.alphaValue = 0
  root.layoutSubtreeIfNeeded()
  // Search runs asynchronously. Sending keys to the empty/loading state is
  // intentionally ignored, especially under concurrent test and archive builds.
  func ready(_ view: NSView) -> Bool {
    if let handle = view as? ClipDragHandle.Handle, handle.clip?.id == clips[1].id {
      let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: root.superview)
      return root.hitTest(point) === view
    }
    return view.subviews.contains { ready($0) }
  }
  let deadline = ContinuousClock.now + .seconds(5)
  while !ready(root), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
    root.layoutSubtreeIfNeeded()
  }
  try #require(ready(root))
  try #require(ClipNavigation.cards())
  func press(_ code: UInt16, _ value: String) async throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
      modifierFlags: code == 49 ? [] : [.function, .numericPad], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: value,
      charactersIgnoringModifiers: value, isARepeat: false, keyCode: code))
    window.sendEvent(event)
    root.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
  }
  try await press(124, "\u{F703}")
  try await press(49, " ")
  try #require(model.clipPreview?.id == clips[1].id)
  try await press(124, "\u{F703}")
  #expect(model.clipPreview?.id == clips[2].id)
  try await press(49, " ")
  #expect(model.clipPreview == nil)
  try await press(49, " ")
  #expect(model.clipPreview?.id == clips[2].id)
  for _ in 0..<3 { try await press(123, "\u{F702}") }
  #expect(model.clipPreview?.id == clips[0].id)
  window.closePreview = { [weak model] in
    guard let model, model.clipPreview != nil else { return false }
    model.clipPreview = nil
    return true
  }
  var dismissed = false
  window.dismissAction = { dismissed = true }
  window.cancelOperation(nil)
  #expect(model.clipPreview == nil && !dismissed)
  window.cancelOperation(nil)
  #expect(dismissed)
}
