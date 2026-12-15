import AppKit
import Testing

@testable import Qiqiao

@Test func mouseShortcutPresetsHaveUniqueLabelsAndRoundTrip() throws {
  let presets = MouseShortcut.presets
  #expect(Set(presets.map(\.title)).count == presets.count)
  #expect(Set(presets.map { $0.shortcut.label }).count == presets.count)
  #expect(presets.allSatisfy { $0.shortcut.valid })
  let byName = Dictionary(uniqueKeysWithValues: presets.map { ($0.title, $0.shortcut) })
  #expect(byName["复制"] == MouseShortcut.copy)
  #expect(MouseShortcut.copy.code == 8 && MouseShortcut.copy.flags == .maskCommand)
  #expect(byName["复制"]?.label == "⌘C")
  #expect(byName["撤销"]?.label == "⌘Z")
  #expect(byName["后退"]?.label == "⌘[")
  #expect(byName["前进"]?.label == "⌘]")
  #expect(byName["新建标签页"]?.label == "⌘T")
  #expect(byName["上一个标签页"]?.label == "⌃⇧Tab")
  #expect(byName["下一个标签页"]?.label == "⌃Tab")
  #expect(byName["切换窗口"]?.label == "⌘`")
  let values = [MouseBinding.system] + presets.map { MouseBinding.shortcut($0.shortcut) }
  let bytes = try JSONEncoder().encode(values)
  #expect(try JSONDecoder().decode([MouseBinding].self, from: bytes) == values)
}

@Test func mouseShortcutRejectsBareKeysDangerousSystemChordsAndUnknownBits() {
  let command = CGEventFlags.maskCommand.rawValue
  for code: UInt16 in [36, 48, 51, 53, 55, 57, 63, 76, 117, 122, 127, .max] {
    #expect(!MouseShortcut(code: code, modifiers: command).valid)
  }
  for flags: CGEventFlags in [[], .maskShift, .maskAlphaShift, [.maskCommand, .maskSecondaryFn]] {
    #expect(!MouseShortcut(code: 8, modifiers: flags.rawValue).valid)
  }
  for flags: CGEventFlags in [.maskCommand, [.maskCommand, .maskShift],
    [.maskCommand, .maskAlternate, .maskShift], [.maskCommand, .maskControl]]
  {
    #expect(!MouseShortcut(code: 12, modifiers: flags.rawValue).valid)
  }
  let unknown = MouseShortcut(code: 8, modifiers: command | (UInt64(1) << 63))
  #expect(!unknown.valid && unknown.label == "无效快捷键")
}

@MainActor @Test func mouseShortcutCaptureUsesPhysicalPositionWithoutRetainingTypedText() throws {
  func capture(_ code: UInt16, _ flags: NSEvent.ModifierFlags,
               type: NSEvent.EventType = .keyDown, repeated: Bool = false) throws -> MouseShortcut? {
    let event = try #require(NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
      context: nil, characters: "文", charactersIgnoringModifiers: "文",
      isARepeat: repeated, keyCode: code))
    return MouseShortcut.capture(event)
  }
  #expect(try capture(8, [.command, .capsLock]) == MouseShortcut.copy)
  #expect(try capture(123, [.option, .numericPad, .function])?.label == "⌥←")
  #expect(try capture(40, [.command, .shift, .option, .control])?.label == "⌃⌥⇧⌘K")
  #expect(try capture(8, .command, type: .keyUp) == nil)
  #expect(try capture(8, .command, repeated: true) == nil)
  #expect(try capture(8, [.command, .function]) == nil)
  #expect(try capture(8, .shift) == nil)
  #expect(try capture(12, [.command, .shift]) == nil)
  #expect(try capture(53, [.command, .option]) == nil)
}
