import Foundation

struct CycleProfile: Equatable, Sendable {
  var appearance = CycleAppearance()
  var order = CycleOrder.front
  var rules = CycleRules()

  static let maxBytes = 256 * 1024

  enum Failure: LocalizedError {
    case invalid, newer, damaged, changed, write, rollback

    var errorDescription: String? {
      switch self {
      case .invalid: "配置格式或内容无效，请使用七巧导出的窗口切换配置原文件"
      case .newer: "配置由更高版本的七巧导出，请升级后再试"
      case .damaged: "本地窗口切换偏好无法读取，已保留原数据"
      case .changed: "窗口切换偏好已变化，请重新确认后再导入"
      case .write: "配置未能完整保存，已恢复原设置"
      case .rollback: "配置保存失败且无法确认原设置已恢复，请检查窗口切换偏好和例外"
      }
    }
  }

  // Only preferences and user-authored exceptions are portable. No live window,
  // activation, shortcut, or recent-app state is part of the document.
  private struct Document: Codable {
    let version: Int
    let style, size, theme, order: String
    let delay: Int
    let appsOnly, animated: Bool
    let rules: [CycleRule]
    let windowScope: String?
    let grouped: Bool?
    let pointer: String?
    let desktopScope: String?

    static func version(
      scope: WindowScope, grouped: Bool, order: CycleOrder, pointer: CyclePointerMode,
      desktopScope: DesktopScope
    ) -> Int {
      if desktopScope != .all { return 6 }
      if pointer != .off { return 5 }
      if order == .newest || order == .oldest { return 4 }
      if grouped { return 3 }
      return scope == .all ? 1 : 2
    }
  }

  static func read(_ defaults: UserDefaults) throws -> Self {
    var result = Self()
    result.appearance = try CycleAppearance.checked(defaults)
    if let raw = defaults.object(forKey: CycleOrder.key) {
      guard let value = raw as? String, let order = CycleOrder(rawValue: value) else {
        throw Failure.damaged
      }
      result.order = order
    }
    result.rules = try CycleRules.load(defaults)
    return result
  }

  func encoded() throws -> Data {
    // Export only user choices, never desktop or display identities. Omit defaults
    // so selecting all desktops preserves the exact earlier document format.
    let scope = appearance.windowScope == .all ? nil : appearance.windowScope.rawValue
    let document = Document(
      version: Document.version(
        scope: appearance.windowScope, grouped: appearance.grouped, order: order,
        pointer: appearance.pointer, desktopScope: appearance.desktopScope),
      style: appearance.style.rawValue, size: appearance.size.rawValue,
      theme: appearance.theme.rawValue, order: order.rawValue, delay: appearance.delay.rawValue,
      appsOnly: appearance.appsOnly, animated: appearance.animated, rules: rules.items,
      windowScope: scope, grouped: appearance.grouped ? true : nil,
      pointer: appearance.pointer == .off ? nil : appearance.pointer.rawValue,
      desktopScope: appearance.desktopScope == .all ? nil : appearance.desktopScope.rawValue)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let bytes = try encoder.encode(document)
    guard bytes.count <= Self.maxBytes else { throw Failure.invalid }
    return bytes
  }

  static func decode(_ data: Data) throws -> Self {
    guard data.count <= maxBytes,
      let document = try? JSONDecoder().decode(Document.self, from: data)
    else { throw Failure.invalid }
    guard document.version <= 6 else { throw Failure.newer }
    let grouped = document.grouped ?? false
    guard let scope = WindowScope(rawValue: document.windowScope ?? WindowScope.all.rawValue),
      let order = CycleOrder(rawValue: document.order),
      let pointer = CyclePointerMode(rawValue: document.pointer ?? CyclePointerMode.off.rawValue),
      let desktopScope = DesktopScope(rawValue: document.desktopScope ?? DesktopScope.all.rawValue),
      document.version == Document.version(
        scope: scope, grouped: grouped, order: order, pointer: pointer, desktopScope: desktopScope),
      document.rules.count <= 64,
      let style = CycleStyle(rawValue: document.style),
      let size = CycleSize(rawValue: document.size),
      let theme = CycleTheme(rawValue: document.theme),
      let delay = CycleDelay(rawValue: document.delay)
    else { throw Failure.invalid }
    var result = Self()
    result.appearance.style = style
    result.appearance.size = size
    result.appearance.appsOnly = document.appsOnly
    result.appearance.theme = theme
    result.appearance.delay = delay
    result.appearance.animated = document.animated
    result.appearance.windowScope = scope
    result.appearance.grouped = grouped
    result.appearance.pointer = pointer
    result.appearance.desktopScope = desktopScope
    result.order = order
    for rule in document.rules { try result.rules.add(rule) }
    // As with CycleRules, enforce the writer's exact representation. JSONDecoder
    // silently discards unknown and duplicate fields, even within a nested rule.
    guard try result.encoded() == data else { throw Failure.invalid }
    return result
  }

  func apply(replacing expected: Self, to defaults: UserDefaults) throws {
    _ = try encoded()
    let keys = CycleAppearance.keys + [CycleOrder.key, CycleRules.key]
    func snapshot() -> [NSObject?] {
      keys.map { defaults.object(forKey: $0) as? NSObject }
    }
    let original = snapshot()
    guard try Self.read(defaults) == expected, snapshot() == original else { throw Failure.changed }
    guard self != expected else { return }
    do {
      appearance.save(defaults)
      defaults.set(order.rawValue, forKey: CycleOrder.key)
      try rules.save(defaults)
      guard try Self.read(defaults) == self else { throw Failure.write }
    } catch {
      // Preserve absent keys as absent, including when installation has never
      // written any preferences. Do not touch unrelated defaults.
      for (key, old) in zip(keys, original) {
        if let old { defaults.set(old, forKey: key) } else { defaults.removeObject(forKey: key) }
      }
      guard snapshot() == original, (try? Self.read(defaults)) == expected else {
        throw Failure.rollback
      }
      throw Failure.write
    }
  }
}
