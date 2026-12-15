import AppKit

enum MouseBinding: Codable, Equatable, Sendable {
  case system
  case shortcut(MouseShortcut)
  case open(MouseOpenTarget)
}

struct MouseShortcut: Codable, Equatable, Sendable {
  let code: UInt16
  let modifiers: UInt64

  init(code: UInt16, modifiers: UInt64) {
    self.code = code
    self.modifiers = modifiers
  }

  var flags: CGEventFlags { CGEventFlags(rawValue: modifiers) }

  // Physical ANSI positions, independent of the current input method or typed text.
  private static let names: [UInt16: String] = [
    0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
    11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
    20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
    29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J",
    39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
    48: "Tab", 49: "空格", 50: "`", 123: "←", 124: "→", 125: "↓", 126: "↑",
  ]
  private static let required: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
  private static let allowed = required.union(.maskShift)

  var valid: Bool {
    guard Self.names[code] != nil, flags.isSubset(of: Self.allowed),
      !flags.isDisjoint(with: Self.required)
    else { return false }
    // All Command-Q variants, including quit, lock and logout. The allowlist
    // above also excludes power, Escape, Return and both Delete keys.
    return !flags.contains(.maskCommand) || (code != 12 && code != 48)
  }

  var label: String {
    guard valid, let key = Self.names[code] else { return "无效快捷键" }
    var prefix = ""
    if flags.contains(.maskControl) { prefix += "⌃" }
    if flags.contains(.maskAlternate) { prefix += "⌥" }
    if flags.contains(.maskShift) { prefix += "⇧" }
    if flags.contains(.maskCommand) { prefix += "⌘" }
    return prefix + key
  }

  static let copy = Self(code: 8, modifiers: CGEventFlags.maskCommand.rawValue)

  static var presets: [(title: String, shortcut: Self)] {
    func key(_ code: UInt16, _ flags: CGEventFlags = .maskCommand) -> Self {
      Self(code: code, modifiers: flags.rawValue)
    }
    return [
      ("复制", .copy), ("粘贴", key(9)), ("剪切", key(7)), ("全选", key(0)),
      ("撤销", key(6)), ("重做", key(6, [.maskShift, .maskCommand])),
      ("查找", key(3)), ("保存", key(1)),
      ("后退", key(33)), ("前进", key(30)), ("刷新", key(15)), ("定位地址栏", key(37)),
      ("新建标签页", key(17)), ("恢复关闭的标签页", key(17, [.maskShift, .maskCommand])),
      ("上一个标签页", key(48, [.maskShift, .maskControl])),
      ("下一个标签页", key(48, .maskControl)),
      ("切换窗口", key(50)), ("最小化窗口", key(46)),
      ("切换全屏", key(3, [.maskControl, .maskCommand])),
    ]
  }

  static func capture(_ event: NSEvent) -> Self? {
    guard event.type == .keyDown, !event.isARepeat else { return nil }
    let code = event.keyCode
    var held = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    held.remove(.capsLock)
    // AppKit marks ordinary arrow keys as both function and numeric-pad keys.
    if (123...126).contains(code) { held.subtract([.function, .numericPad]) }
    let value = Self(code: code, modifiers: UInt64(held.rawValue))
    return value.valid ? value : nil
  }
}
