import AppKit
import Carbon
import Observation
import SwiftUI

enum QuickAction: Int, CaseIterable {
  case panel = 1
  case bar, paste, area, ocr, color, shelf, awake, mouse, windows, toggleAwake, findBar
  // IDs are persisted and shared with the Carbon dispatcher. Append only.
  case pasteList, shotWindow, shotWindows, shotScreen, shotLong, shotQR, pasteStack, newShelf, clipboardShelf, advanceStack
  private var command: (String, String) {
    switch self {
    case .panel: ("显示或隐藏七巧", "K")
    case .bar: ("菜单栏图标", "B")
    case .paste: ("剪贴板管理", "V")
    case .area: ("区域截图", "A")
    case .ocr: ("提取文字", "O")
    case .color: ("屏幕取色", "C")
    case .shelf: ("悬浮当前架", "S")
    case .newShelf: ("新建空浮架", "N")
    case .clipboardShelf: ("剪贴板新建浮架", "V")
    case .awake: ("唤醒时长", "W")
    case .mouse: ("鼠标增强", "M")
    case .windows: ("查找窗口", "J")
    case .toggleAwake: ("开关保持唤醒", "U")
    case .findBar: ("查找菜单栏应用", "F")
    case .pasteList: ("剪贴板历史", "V")
    case .advanceStack: ("确认并复制下一条", "V")
    case .pasteStack: ("连续粘贴", "C")
    case .shotWindow: ("窗口截图", "D")
    case .shotWindows: ("多窗口截图", "G")
    case .shotScreen: ("主屏幕截图", "H")
    case .shotLong: ("长截图", "L")
    case .shotQR: ("识别二维码", "R")
    }
  }
  var title: String { command.0 }
  var suggestion: Chord {
    if self == .advanceStack { return Chord(modifier: "⌃⇧", letter: "V") }
    if self == .clipboardShelf { return Chord(modifier: "⌃⌥", letter: "V") }
    if self == .pasteList { return .pasteMigration }
    if self == .pasteStack { return Chord(modifier: "⇧⌘", letter: "C") }
    return Chord(modifier: self == .area ? "⌥" : "⌥⌘", letter: command.1)
  }
  static let menuOrder: [Self] = [
    .pasteList, .pasteStack, .advanceStack, .paste, .area, .shotWindow, .shotWindows, .shotScreen, .shotLong, .ocr, .shotQR, .color,
    .panel, .bar, .findBar, .shelf, .newShelf, .clipboardShelf, .awake, .toggleAwake, .mouse, .windows,
  ]
}
struct Chord: Codable, Equatable {
  static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init)
  static let codes: [UInt32] = [
    0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,
  ]
  static let modifiers = ["⌥⌘", "⌥", "⌃⌥", "⌃⇧", "⌃⌘", "⇧⌥⌘", "⇧⌘"]
  static let pasteMigration = Chord(modifier: "⇧⌘", letter: "V")
  var modifier: String
  var letter: String
  var code: UInt32? { Self.letters.firstIndex(of: letter).map { Self.codes[$0] } }
  var flags: UInt32? {
    guard Self.modifiers.contains(modifier) else { return nil }
    var value = 0
    if modifier.contains("⌃") { value |= controlKey }
    if modifier.contains("⌥") { value |= optionKey }
    if modifier.contains("⌘") { value |= cmdKey }
    if modifier.contains("⇧") { value |= shiftKey }
    return UInt32(value)
  }
  var label: String { modifier + letter }
}

struct ReservedShortcut: Hashable {
  let code: UInt32
  let flags: UInt32
  @MainActor static func system() -> Set<Self>? {
    var raw: Unmanaged<CFArray>?
    guard CopySymbolicHotKeys(&raw) == noErr,
      let entries = raw?.takeRetainedValue() as? [[String: Any]]
    else { return nil }
    return Set(
      entries.compactMap { row in
        guard row[kHISymbolicHotKeyEnabled as String] as? Bool == true,
          let code = row[kHISymbolicHotKeyCode as String] as? UInt32,
          let flags = row[kHISymbolicHotKeyModifiers as String] as? UInt32
        else { return nil }
        return Self(code: code, flags: flags)
      })
  }
}

@MainActor @Observable final class Shortcut {
  typealias RegisterKey = @MainActor (UInt32, UInt32, UInt32) -> (@MainActor () -> Void)?
  private let foreground: @MainActor () -> String?
  private let registerCycleKey: RegisterKey?
  private let registerQuickKey: RegisterKey?
  var mouseConflict: @MainActor (Chord) -> Bool = { _ in false }
  private let defaults: UserDefaults
  private let cycleCode: UInt32
  private let reserved: @MainActor () -> Set<ReservedShortcut>?
  init(
    defaults: UserDefaults = .standard, cycleCode: UInt32 = UInt32(kVK_Tab),
    reserved: @escaping @MainActor () -> Set<ReservedShortcut>? = ReservedShortcut.system,
    foreground: @escaping @MainActor () -> String? = {
      NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    },
    registerQuickKey: RegisterKey? = nil, registerCycleKey: RegisterKey? = nil
  ) {
    self.foreground = foreground
    self.registerQuickKey = registerQuickKey
    self.registerCycleKey = registerCycleKey
    self.reserved = reserved
    self.defaults = defaults
    self.cycleCode = cycleCode
  }
  private var handler: EventHandlerRef?
  private var keys: [QuickAction: @MainActor () -> Void] = [:]
  private(set) var bindings: [QuickAction: Chord] = [:]
  private(set) var conflicts: [QuickAction: Chord] = [:]
  func activeLabel(for action: QuickAction) -> String? {
    conflicts[action] == nil ? bindings[action]?.label : nil
  }
  var enabled: Bool { !pairs.isEmpty || !keys.isEmpty }
  var invoke: ((QuickAction) -> Void)?
  private struct Pair {
    let base: UInt32
    let releases: [@MainActor () -> Void]
    func contains(_ id: UInt32) -> Bool { id == base || id == base + 1 }
  }
  // The empty key represents the original Option-Tab pair. Letter groups are opt-in.
  private var pairs: [String: Pair] = [:]
  private(set) var cycleBindings: [CycleBinding] = []
  private(set) var bindingConflicts: Set<String> = []
  private(set) var bindingsDamaged = false
  var activeBindingCount: Int { pairs.count - (cycling ? 1 : 0) }
  var bindingCycle: ((CycleBinding, Int) -> Void)?
  var bindingsChanged: (([CycleBinding]) -> Void)?
  var hasCycleConflict: Bool { cycleConflict || !bindingConflicts.isEmpty }
  private var wantsCycles: Bool { cycleRequested || !cycleBindings.isEmpty }

  @discardableResult
  func updateCycleBindings(_ values: [CycleBinding]) -> String? {
    do { try CycleBinding.save(values, to: defaults) }
    catch { return error.localizedDescription }
    applyBindings(values)
    return nil
  }

  func resetCycleBindings() {
    CycleBinding.reset(defaults)
    guard defaults.object(forKey: CycleBinding.key) == nil else { return }
    applyBindings([])
  }

  private func applyBindings(_ values: [CycleBinding]) {
    let retired = cycleBindings.filter { !values.contains($0) }.map(\.letter)
    releaseCycleKeys(retired)
    cycleBindings = values
    bindingsDamaged = false
    configureCycling(cycleRequested)
    bindingsChanged?(values)
  }
  @ObservationIgnored private var cycleObservers: [NSObjectProtocol] = []
  private(set) var cycleRules: CycleRules?
  @ObservationIgnored private var nextCycleID: UInt32 = 100
  private(set) var cycleBaseID: UInt32 = 100
  var cycle: ((Int) -> Void)?
  var cycleSuspended: (() -> Void)?
  var cycling: Bool { pairs[""] != nil }
  private(set) var cycleRequested = false
  private(set) var cycleConflict = false
  private(set) var cyclePaused = false
  private(set) var cycleRulesDamaged = false

  func setCycling(_ on: Bool) {
    defaults.set(on, forKey: "windowCycle.v1")
    configureCycling(on)
  }

  private func configureCycling(_ on: Bool) {
    cycleRequested = on
    if !on { releaseCycleKeys([""]) }
    if !wantsCycles {
      for observer in cycleObservers {
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
      }
      cycleObservers.removeAll()
      bindingConflicts.removeAll()
      cycleConflict = false
      cyclePaused = false
      cycleRulesDamaged = false
      cycleRules = nil
      releaseCycleKeys()
      return
    }
    if cycleObservers.isEmpty, registerCycleKey == nil {
      for event in [
        NSWorkspace.didActivateApplicationNotification, NSWorkspace.sessionDidBecomeActiveNotification,
        NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
      ] {
        let token = NSWorkspace.shared.notificationCenter.addObserver(
          forName: event, object: nil, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.cycleForegroundChanged() }
        }
        cycleObservers.append(token)
      }
    }
    refreshCycleRules()
  }

  func refreshCycleRules() {
    guard wantsCycles else { return }
    cycleRules = try? CycleRules.load(defaults)
    cycleRulesDamaged = cycleRules == nil
    cycleConflict = false
    bindingConflicts.removeAll()
    cycleForegroundChanged()
  }

  private func releaseCycleKeys(_ names: [String]? = nil) {
    let removed = (names ?? Array(pairs.keys)).compactMap { pairs.removeValue(forKey: $0) }
    guard !removed.isEmpty else { return }
    for pair in removed { for release in pair.releases { release() } }
    cycleSuspended?()
  }

  func cycleForegroundChanged() {
    guard wantsCycles else { return }
    let paused = cycleRules?.pauses(foreground()) ?? true
    if cyclePaused != paused { cyclePaused = paused }
    if paused {
      cycleConflict = false
      bindingConflicts.removeAll()
      releaseCycleKeys()
      return
    }
    let attempted = pairs.count + bindingConflicts.count + (cycleConflict ? 1 : 0)
    guard attempted < cycleBindings.count + (cycleRequested ? 1 : 0) else { return }
    let system = reserved()
    if cycleRequested && !cycling && !cycleConflict {
      if let pair = registerPair(cycleCode, system: system) {
        cycleBaseID = pair.base
        pairs[""] = pair
      } else { cycleConflict = true }
    }
    for binding in cycleBindings {
      let name = binding.letter
      guard pairs[name] == nil, !bindingConflicts.contains(name) else { continue }
      let chord = Chord(modifier: "⌥", letter: name)
      guard let code = chord.code, !bindings.values.contains(chord),
        let pair = registerPair(code, system: system)
      else {
        bindingConflicts.insert(name)
        continue
      }
      pairs[name] = pair
    }
  }

  private func registerPair(_ code: UInt32, system: Set<ReservedShortcut>?) -> Pair? {
    let modifiers = [UInt32(optionKey), UInt32(optionKey | shiftKey)]
    guard let system,
      !modifiers.contains(where: { system.contains(ReservedShortcut(code: code, flags: $0)) }),
      registerCycleKey != nil || install()
    else { return nil }
    // Never reuse an event ID during this process, even after a partial failure.
    guard nextCycleID < UInt32.max - 1 else { return nil }
    let base = nextCycleID
    nextCycleID += 2
    var releases: [@MainActor () -> Void] = []
    for (index, flags) in modifiers.enumerated() {
      let id = base + UInt32(index)
      let release: (@MainActor () -> Void)?
      if let registerCycleKey {
        release = registerCycleKey(code, flags, id)
      } else if let handle = register(code, flags, id: id) {
        release = { _ = UnregisterEventHotKey(handle) }
      } else {
        release = nil
      }
      guard let release else {
        for undo in releases { undo() }
        return nil
      }
      releases.append(release)
    }
    return Pair(base: base, releases: releases)
  }

  func dispatchCycle(_ id: UInt32) {
    guard let (name, pair) = pairs.first(where: { $0.value.contains(id) }) else { return }
    cycleForegroundChanged()
    guard pairs[name]?.base == pair.base else { return }
    let step = id == pair.base ? 1 : -1
    if name.isEmpty { cycle?(step) }
    else if let binding = cycleBindings.first(where: { $0.letter == name }) {
      bindingCycle?(binding, step)
    }
  }
  private let preference = "quickActions.v1"
  private var advancing = false
  private func install() -> Bool {
    if handler != nil { return true }
    var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
    }
    return InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, context in
        guard let context, let event else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == 0x5149_514F
        else { return OSStatus(eventNotHandledErr) }
        MainActor.assumeIsolated {
          let owner = Unmanaged<Shortcut>.fromOpaque(context).takeUnretainedValue()
          // Holding the confirmation chord must never consume multiple entries.
          if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
            if id.id == UInt32(QuickAction.advanceStack.rawValue) { owner.advancing = false }
            return
          }
          if id.id >= 100 {
            owner.dispatchCycle(id.id)
          } else if let action = QuickAction(rawValue: Int(id.id)), owner.bindings[action] != nil {
            if action == .advanceStack {
              guard !owner.advancing else { return }
              owner.advancing = true
            }
            owner.invoke?(action)
          }
        }
        return noErr
      }, 2, &types, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
  }
  func restore(firstLaunchDefaults: Bool = false) {
    defer {
      let stored = try? CycleBinding.load(defaults)
      if cycleBindings != stored { releaseCycleKeys(cycleBindings.map(\.letter)) }
      cycleBindings = stored ?? []
      bindingsDamaged = stored == nil
      configureCycling(defaults.bool(forKey: "windowCycle.v1"))
      bindingsChanged?(cycleBindings)
    }
    // An explicit empty map means all shortcuts were removed. Never repopulate it.
    if firstLaunchDefaults && defaults.object(forKey: preference) == nil {
      if defaults.object(forKey: "windowCycle.v1") == nil && (try? CycleBinding.load(defaults))?.isEmpty == true {
        defaults.set(true, forKey: "windowCycle.v1")
      }
      for action in [QuickAction.pasteList, .pasteStack, .area, .bar] {
        if bind(action, action.suggestion, persist: false) != nil {
          conflicts[action] = action.suggestion
        }
      }
      save()
      return
    }
    guard let data = defaults.data(forKey: preference),
      let map = try? JSONDecoder().decode([Int: Chord].self, from: data)
    else { return }
    for action in QuickAction.allCases {
      if let chord = map[action.rawValue], bind(action, chord, persist: false) != nil {
        conflicts[action] = chord
      }
    }
  }
  private func save() {
    var map = [Int: Chord]()
    for (action, chord) in conflicts { map[action.rawValue] = chord }
    for (action, chord) in bindings { map[action.rawValue] = chord }
    defaults.set(try? JSONEncoder().encode(map), forKey: preference)
  }
  // A shared registration can succeed silently behind another app's exclusive key.
  // Test exclusivity briefly, then release it so we never keep shared clients muted.
  // This cannot detect nonexclusive peers or an owner arriving between the two calls.
  private func register(_ code: UInt32, _ flags: UInt32, id: UInt32) -> EventHotKeyRef? {
    let target = GetApplicationEventTarget()
    var probe: EventHotKeyRef?
    guard
      RegisterEventHotKey(
        code, flags, EventHotKeyID(signature: 0x5149_514F, id: 0), target,
        UInt32(kEventHotKeyExclusive), &probe) == noErr,
      let probe, UnregisterEventHotKey(probe) == noErr
    else { return nil }
    var handle: EventHotKeyRef?
    guard
      RegisterEventHotKey(
        code, flags, EventHotKeyID(signature: 0x5149_514F, id: id), target, 0, &handle) == noErr
    else { return nil }
    return handle
  }
  var firstConflict: QuickAction? { QuickAction.allCases.first { conflicts[$0] != nil } }
  func retry() {
    if hasCycleConflict { refreshCycleRules() }
    for action in QuickAction.allCases {
      if let chord = conflicts[action] { _ = bind(action, chord, persist: false) }
    }
  }
  #if PREVIEW_FIXTURES
    // Display synthetic states without registering keys on the user's desktop.
    func sampleBindings() {
      for action in [QuickAction.pasteList, .pasteStack, .area, .bar] {
        bindings[action] = action.suggestion
      }
    }
    func sampleConflict() {
      conflicts[.shelf] = QuickAction.shelf.suggestion
      cycleBindings = [CycleBinding(letter: "J", appsOnly: true, order: .recent)]
      bindingConflicts = ["J"]
      cycleConflict = true
    }
  #endif
  func bind(_ action: QuickAction, _ chord: Chord, persist: Bool = true) -> String? {
    if bindings[action] == chord { return nil }
    if chord.modifier == "⌥", cycleBindings.contains(where: { $0.letter == chord.letter }) {
      return chord.label + " 已用于窗口切换，请先移除该组"
    }
    if let old = bindings.first(where: { $0.value == chord }) { return "已用于" + old.key.title }
    guard let code = chord.code, let flags = chord.flags else { return "快捷键不可用" }
    if chord.modifier == "⇧⌘", chord.letter == "Q" { return "⇧⌘Q 用于退出登录，请更换组合" }
    if mouseConflict(chord) { return chord.label + " 已用于鼠标按键，请先更换鼠标映射" }
    guard let system = reserved() else { return "无法核对系统快捷键，请重试" }
    if system.contains(ReservedShortcut(code: code, flags: flags)) {
      return chord.label + " 已由 macOS 使用"
    }
    let id = UInt32(action.rawValue)
    let release: (@MainActor () -> Void)?
    if let registerQuickKey {
      release = registerQuickKey(code, flags, id)
    } else {
      guard install() else { return "快捷键不可用" }
      if let handle = register(code, flags, id: id) {
        release = { _ = UnregisterEventHotKey(handle) }
      } else {
        release = nil
      }
    }
    guard let release else { return chord.label + " 注册失败，可能已被占用" }
    if action == .advanceStack { advancing = false }
    keys.updateValue(release, forKey: action)?()
    bindings[action] = chord
    conflicts[action] = nil
    if persist { save() }
    return nil
  }
  func matchesAreaKey(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, let chord = bindings[.area],
          chord.code == UInt32(event.keyCode) else { return false }
    let held = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
    var expected: NSEvent.ModifierFlags = []
    if chord.modifier.contains("⌘") { expected.insert(.command) }
    if chord.modifier.contains("⌥") { expected.insert(.option) }
    if chord.modifier.contains("⌃") { expected.insert(.control) }
    if chord.modifier.contains("⇧") { expected.insert(.shift) }
    return held == expected
  }

  func remove(_ action: QuickAction) {
    if action == .advanceStack { advancing = false }
    keys.removeValue(forKey: action)?()
    bindings[action] = nil
    conflicts[action] = nil
    save()
  }
  func stop() {
    advancing = false
    cycleBindings = []
    bindingConflicts.removeAll()
    bindingsChanged?([])
    configureCycling(false)
    for release in keys.values { release() }
    keys = [:]
    bindings = [:]
    conflicts = [:]
    cycleConflict = false
    if let handler { RemoveEventHandler(handler) }
    handler = nil
  }
}

extension Chord {
  func overlapsMouseRules(_ rules: MouseButtonRules) -> Bool {
    guard let code, let flags, !rules.isEmpty else { return false }
    var mask: CGEventFlags = []
    if flags & UInt32(cmdKey) != 0 { mask.insert(.maskCommand) }
    if flags & UInt32(shiftKey) != 0 { mask.insert(.maskShift) }
    if flags & UInt32(optionKey) != 0 { mask.insert(.maskAlternate) }
    if flags & UInt32(controlKey) != 0 { mask.insert(.maskControl) }
    let binding = MouseBinding.shortcut(MouseShortcut(code: UInt16(code), modifiers: mask.rawValue))
    return ([nil] + rules.apps.map(Optional.some)).contains { app in
      rules.buttons(app: app).contains { rules.binding($0, app: app) == binding }
    }
  }
}
