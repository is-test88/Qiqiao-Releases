import Foundation

enum CycleStyle: String, CaseIterable {
  case detail, title, icon

  func label(applications: Bool) -> String {
    switch self {
    case .detail: "完整列表"
    case .title: applications ? "仅应用名" : "仅标题"
    case .icon: "仅图标"
    }
  }
}

enum CycleSize: String, CaseIterable {
  case compact, regular, large

  var label: String {
    switch self {
    case .compact: "紧凑"
    case .regular: "标准"
    case .large: "大"
    }
  }
}

enum CycleTheme: String, CaseIterable {
  case clay, night, system

  var label: String {
    switch self {
    case .clay: "彩色软陶"
    case .night: "深色"
    case .system: "跟随系统"
    }
  }
}

enum CycleDelay: Int, CaseIterable {
  case instant = 0
  case short = 100
  case normal = 200
  case long = 400

  var label: String { self == .instant ? "立即显示" : "\(rawValue) 毫秒" }
}

struct CycleAppearance: Equatable {
  // Window filters are shared by every shortcut. The main shortcut alone
  // determines its own order labels, but cannot hide another shortcut's filters.
  func usesWindowFilters(authorized: Bool, bindings: [CycleBinding]) -> Bool {
    authorized && (!appsOnly || bindings.contains { !$0.appsOnly })
  }

  var style: CycleStyle = .detail
  var size: CycleSize = .regular
  var appsOnly = false
  var theme: CycleTheme = .system
  var delay: CycleDelay = .instant
  var animated = true
  var windowScope: WindowScope = .all
  var grouped = false
  var pointer: CyclePointerMode = .off
  var desktopScope: DesktopScope = .all

  private static let styleKey = "windowCycle.style.v1"
  private static let sizeKey = "windowCycle.size.v1"
  private static let appsKey = "windowCycle.appsOnly.v1"
  private static let themeKey = "windowCycle.theme.v1"
  private static let delayKey = "windowCycle.delay.v1"
  private static let animatedKey = "windowCycle.animated.v1"
  private static let scopeKey = "windowCycle.windowScope.v1"
  private static let groupedKey = "windowCycle.grouped.v1"
  private static let pointerKey = "windowCycle.pointer.v1"
  private static let desktopKey = "windowCycle.desktopScope.v1"
  static let keys = [
    styleKey, sizeKey, appsKey, themeKey, delayKey, animatedKey, scopeKey, groupedKey, pointerKey,
    desktopKey,
  ]

  static func load(_ defaults: UserDefaults = .standard) -> Self {
    read(defaults).value
  }

  static func checked(_ defaults: UserDefaults) throws -> Self {
    let result = read(defaults)
    guard result.valid else { throw CocoaError(.coderReadCorrupt) }
    return result.value
  }

  private static func read(_ defaults: UserDefaults) -> (value: Self, valid: Bool) {
    var valid = true
    // Old installations with partial profiles retain their original theme.
    var value = Self()
    if defaults.object(forKey: themeKey) == nil,
      keys.contains(where: { defaults.object(forKey: $0) != nil }) {
      value.theme = .clay
    }
    func field<T>(_ key: String, _ path: WritableKeyPath<Self, T>, _ decode: (Any) -> T?) {
      guard let raw = defaults.object(forKey: key) else { return }
      guard let parsed = decode(raw) else {
        valid = false
        return
      }
      value[keyPath: path] = parsed
    }
    func boolean(_ raw: Any) -> Bool? {
      guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
      else { return nil }
      return number.boolValue
    }
    field(styleKey, \.style) { ($0 as? String).flatMap(CycleStyle.init(rawValue:)) }
    field(sizeKey, \.size) { ($0 as? String).flatMap(CycleSize.init(rawValue:)) }
    field(appsKey, \.appsOnly, boolean)
    field(themeKey, \.theme) { ($0 as? String).flatMap(CycleTheme.init(rawValue:)) }
    field(delayKey, \.delay) { raw in
      guard let number = raw as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
        !CFNumberIsFloatType(number), let milliseconds = number as? Int
      else { return nil }
      return CycleDelay(rawValue: milliseconds)
    }
    field(animatedKey, \.animated, boolean)
    field(scopeKey, \.windowScope) { ($0 as? String).flatMap(WindowScope.init(rawValue:)) }
    field(groupedKey, \.grouped, boolean)
    field(pointerKey, \.pointer) { ($0 as? String).flatMap(CyclePointerMode.init(rawValue:)) }
    field(desktopKey, \.desktopScope) { ($0 as? String).flatMap(DesktopScope.init(rawValue:)) }
    return (value, valid)
  }

  func save(_ defaults: UserDefaults = .standard) {
    defaults.set(style.rawValue, forKey: Self.styleKey)
    defaults.set(size.rawValue, forKey: Self.sizeKey)
    defaults.set(theme.rawValue, forKey: Self.themeKey)
    defaults.set(windowScope.rawValue, forKey: Self.scopeKey)
    defaults.set(pointer.rawValue, forKey: Self.pointerKey)
    defaults.set(desktopScope.rawValue, forKey: Self.desktopKey)
    // UserDefaults may treat false, 0 and 0.0 as equal. Repair the type on explicit save.
    func number(_ key: String, _ next: NSNumber) {
      if let previous = defaults.object(forKey: key) as? NSNumber,
        CFGetTypeID(previous) != CFGetTypeID(next)
          || (CFGetTypeID(previous) == CFNumberGetTypeID() && CFNumberIsFloatType(previous))
      {
        defaults.removeObject(forKey: key)
      }
      defaults.set(next, forKey: key)
    }
    number(Self.appsKey, NSNumber(value: appsOnly))
    number(Self.delayKey, NSNumber(value: delay.rawValue))
    number(Self.animatedKey, NSNumber(value: animated))
    number(Self.groupedKey, NSNumber(value: grouped))
  }
}

struct CycleLayout {
  let size: CGSize
  let capacity: Int
  let rowHeight: CGFloat
  let iconSize: CGFloat
  let fontSize: CGFloat

  let cards: Bool

  init(appearance: CycleAppearance, available: CGSize, previews: Bool = false) {
    let preferred: (width: CGFloat, row: CGFloat, tile: CGFloat, font: CGFloat)
    switch appearance.size {
    case .compact: preferred = (440, 32, 48, 12)
    case .regular: preferred = (500, 38, 60, 13)
    case .large: preferred = (600, 48, 74, 16)
    }

    let icons = appearance.style == .icon
    let spacing: CGFloat = 6
    let padding: CGFloat = 32
    // Reserve the header and outer clearances before fitting whole tiles.
    let overhead = padding + 24 + 2 * spacing + 2
    cards = previews && appearance.style == .detail && !appearance.appsOnly
      && available.width >= 410 && available.height >= 230
    if icons || cards {
      let slot = cards ? preferred.tile * 3 : preferred.tile + 40
      let limit = cards ? 5 : 7
      let width = min(max(0, available.width), padding + slot * CGFloat(limit) + spacing * CGFloat(limit - 1))
      let inner = max(0, width - padding)
      capacity = max(1, Int((inner + spacing) / (slot + spacing)))
      rowHeight = min(max(0, available.height - overhead), cards ? preferred.tile * 2.6 : preferred.tile + 40)
      iconSize = min(preferred.tile, inner, max(0, rowHeight - 12))
      fontSize = preferred.font
      size = CGSize(width: width, height: min(max(0, available.height), overhead + rowHeight))
      return
    }
    let width = min(preferred.width, max(0, available.width))
    let height = min(overhead + 5 * preferred.row + 4 * spacing, max(0, available.height))
    let innerWidth = max(0, width - padding)
    let innerHeight = max(0, height - overhead)
    let extent = min(preferred.row, innerHeight)
    capacity = extent > 0 ? min(5, max(1, Int((innerHeight + spacing) / (extent + spacing)))) : 1
    rowHeight = extent
    iconSize = max(0, min(extent - 8, innerWidth))
    fontSize = preferred.font
    size = CGSize(width: width, height: min(height, overhead + CGFloat(capacity) * (extent + spacing) - spacing))
  }
}
