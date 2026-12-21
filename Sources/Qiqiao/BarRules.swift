import Foundation

enum BarSection: String, CaseIterable {
  case always = "始终显示"
  case ordinary = "收起"
  case privateItems = "始终隐藏"
}

struct BarRules: Equatable, Sendable {
  static let ownerBundle = Bundle.main.bundleIdentifier ?? "io.github.is-test88.Qiqiao"

  static func isOwner(_ bundle: String) -> Bool {
    let id = bundle.lowercased()
    return id == ownerBundle.lowercased() || id == "io.github.is-test88.qiqiao"
  }

  static let maxBytes = 1_048_576
  private static let normalKey = "arrOfNormalHidden"
  private static let hiddenKey = "arrOfForEverHidden"
  private static let orderKey = "arrOfAlwaysDisplay"
  private static let keys = [normalKey, hiddenKey, orderKey]

  // Retain only the three rule arrays, including labels of linked icons and shared order entries.
  private let entries: [String: [String]]
  let normal: [String]
  let hidden: [String]
  private let ordered: [String]
  private let sections: [String: BarSection]
  private let rank: [String: Int]
  private let groupIndex: [String: Int]
  private let counts: [BarSection: Int]
  private let labels: [String: String]

  var always: [String] { ordered.filter { section($0) == .always } }
  var initialSection: BarSection { normal.isEmpty ? .always : .ordinary }
  var imported: Bool { hasRules }
  var hasRules: Bool { !ordered.isEmpty }

  private static func parse(_ entry: String) -> (title: String, bundle: String)? {
    guard let sep = entry.range(of: " >>> ", options: .backwards) else { return nil }
    let bundle = String(entry[sep.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !bundle.isEmpty, bundle.rangeOfCharacter(from: .controlCharacters) == nil else {
      return nil
    }
    let title = String(entry[..<sep.lowerBound])
    return (title.isEmpty ? bundle : title, bundle)
  }

  static func decode(_ data: Data) throws -> BarRules {
    guard data.count <= maxBytes,
      let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { throw CocoaError(.fileReadCorruptFile) }
    for key in keys where plist[key] != nil {
      guard let items = plist[key] as? [String], items.count <= 1024,
        items.allSatisfy({ $0.utf8.count <= 1024 && parse($0) != nil })
      else { throw CocoaError(.fileReadCorruptFile) }
    }
    let rules = BarRules(plist)
    guard rules.hasRules else { throw CocoaError(.fileReadCorruptFile) }
    return rules
  }

  func encoded() throws -> Data {
    var data = try PropertyListSerialization.data(
      fromPropertyList: entries, format: .binary, options: 0)
    // A single non-ASCII character can make an otherwise ASCII string use UTF-16 in a binary plist.
    if data.count > Self.maxBytes {
      data = try PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0)
    }
    guard try Self.decode(data) == self else { throw CocoaError(.fileWriteUnknown) }
    return data
  }

  init(_ values: [String: Any] = [:]) {
    var groups = values.filter { Self.keys.contains($0.key) }.compactMapValues { $0 as? [String] }
    // Repair stale/imported membership before deriving ranks or visibility.
    // Preserve the explicit anchor slot when the display list already has one.
    func anchor(_ entry: String) -> Bool {
      Self.parse(entry).map { Self.isOwner($0.bundle) } ?? false
    }
    for key in [Self.hiddenKey, Self.normalKey] {
      guard let owner = groups[key]?.first(where: anchor) else { continue }
      groups[key]?.removeAll(where: anchor)
      let order = groups[Self.orderKey] ?? []
      if order.count < 1024, !order.contains(where: anchor) {
        groups[Self.orderKey] = order + [owner]
      }
    }
    entries = groups
    var names: [String: String] = [:]
    var ids: [String: String] = [:]
    var membership: [String: BarSection] = [:]
    func read(_ key: String, section: BarSection) -> [String] {
      var seen = Set<String>()
      var items: [String] = []
      for entry in groups[key] ?? [] {
        guard let (title, bundle) = Self.parse(entry) else { continue }
        let id = bundle.lowercased()
        guard seen.insert(id).inserted else { continue }
        if ids[id] == nil {
          ids[id] = bundle
          names[id] = title
          membership[id] = section
        }
        if membership[id] == section || key == Self.orderKey { items.append(id) }
      }
      return items
    }
    // Hidden membership wins. The display list ranks all sections, including hidden items.
    let privateIDs = read(Self.hiddenKey, section: .privateItems)
    let ordinaryIDs = read(Self.normalKey, section: .ordinary)
    let displayIDs = read(Self.orderKey, section: .always)
    let ranked = Set(displayIDs)
    let order = displayIDs + (ordinaryIDs + privateIDs).filter { !ranked.contains($0) }
    normal = ordinaryIDs.compactMap { ids[$0] }
    hidden = privateIDs.compactMap { ids[$0] }
    ordered = order.compactMap { ids[$0] }
    var indices: [String: Int] = [:]
    var totals: [BarSection: Int] = [:]
    var positions: [String: Int] = [:]
    for (index, id) in order.enumerated() {
      let group = membership[id] ?? .always
      indices[id] = totals[group, default: 0]
      totals[group, default: 0] += 1
      positions[id] = index
    }
    rank = positions
    groupIndex = indices
    counts = totals
    sections = membership
    labels = names
  }

  func contains(_ id: String) -> Bool { sections[id.lowercased()] != nil }
  func section(_ id: String) -> BarSection { sections[id.lowercased()] ?? .always }

  func merge(live: [Target], running: [Target]) -> [Target] {
    guard hasRules else { return live }
    var rows = live
    let matched = Set(live.map { $0.bundle.lowercased() })
    let apps = Dictionary(
      running.filter { $0.pid > 0 }.map { ($0.bundle.lowercased(), $0) },
      uniquingKeysWith: { first, _ in first })
    for bundle in ordered {
      let id = bundle.lowercased()
      guard !matched.contains(id) else { continue }
      if let app = apps[id] {
        rows.append(
          Target(pid: app.pid, name: app.name, detail: "打开应用", appOnly: true, bundle: app.bundle, launched: app.launched))
      } else {
        rows.append(
          Target(
            pid: 0, name: labels[id] ?? bundle, detail: "应用未打开", appOnly: true, bundle: bundle))
      }
    }
    // Stable for multiple live icons of one application and unconfigured applications.
    return sortedLive(rows)
  }

  func sortedLive(_ rows: [Target]) -> [Target] {
    guard hasRules else { return rows }
    return rows.sorted {
      (rank[$0.bundle.lowercased()] ?? Int.max) < (rank[$1.bundle.lowercased()] ?? Int.max)
    }
  }
}

extension BarRules {
  private func matches(_ entry: String, _ bundle: String) -> Bool {
    Self.parse(entry)?.bundle.lowercased() == bundle.lowercased()
  }

  func removing(bundle: String) -> BarRules {
    let updated = BarRules(entries.mapValues { $0.filter { !matches($0, bundle) } })
    return updated.hasRules ? updated : BarRules()
  }

  private static func validateBundle(_ bundle: String) throws {
    // A leading ">>> " can borrow the separating space from the serialized field.
    guard Self.parse(" >>> " + bundle)?.bundle == bundle,
      bundle == bundle.trimmingCharacters(in: .whitespacesAndNewlines),
      bundle.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw CocoaError(.fileWriteInvalidFileName) }
  }

  func moving(bundle: String, name: String, to section: BarSection) throws -> BarRules {
    try Self.validateBundle(bundle)
    guard section == .always || !Self.isOwner(bundle) else { return self }
    if contains(bundle), self.section(bundle) == section { return self }
    let key: String
    switch section {
    case .ordinary: key = Self.normalKey
    case .privateItems: key = Self.hiddenKey
    case .always: key = Self.orderKey
    }
    var updated = entries
    let prior = (entries[Self.hiddenKey, default: []] + entries[Self.normalKey, default: []])
      .filter { matches($0, bundle) }
    for group in [Self.hiddenKey, Self.normalKey] {
      updated[group]?.removeAll { matches($0, bundle) }
    }
    let existingOrder = entries[Self.orderKey, default: []].filter { matches($0, bundle) }
    if key != Self.orderKey || existingOrder.isEmpty {
      let previous = prior.isEmpty ? existingOrder : prior
      updated[key, default: []] += previous.isEmpty ? [name + " >>> " + bundle] : previous
    }
    return try Self.checked(updated)
  }

  func collecting(_ rows: [Target]) throws -> BarRules {
    var selected = Set<String>()
    var additions: [String] = []
    let available = 1024 - entries[Self.normalKey, default: []].count
    for row in rows where !Self.isOwner(row.bundle) {
      try Self.validateBundle(row.bundle)
      let id = row.bundle.lowercased()
      guard sections[id] == nil, selected.insert(id).inserted else { continue }
      guard selected.count <= available else { throw CocoaError(.fileWriteUnknown) }
      let label = row.name + " >>> " + row.bundle
      guard label.utf8.count <= 1024 else { throw CocoaError(.fileWriteInvalidFileName) }
      additions.append(label)
    }
    guard !additions.isEmpty else { return self }
    var updated = entries
    let order = entries[Self.orderKey, default: []]
    let ranked = Set(order.compactMap { Self.parse($0)?.bundle.lowercased() })
    updated[Self.normalKey, default: []] += additions

    // Implicit ordinary slots precede implicit hidden slots. Only materialize
    // the old prefix if appending would otherwise displace a hidden application.
    if !additions.isEmpty && hidden.contains(where: { !ranked.contains($0.lowercased()) }) {
      let missing = ordered.dropFirst(ranked.count)
      guard order.count + missing.count <= 1024 else { throw CocoaError(.fileWriteUnknown) }
      updated[Self.orderKey, default: []] += missing.map { bundle in
        let title = labels[bundle.lowercased()] ?? ""
        return (title == bundle ? "" : title) + " >>> " + bundle
      }
    }
    return try Self.checked(updated)
  }

  private static func checked(_ entries: [String: [String]]) throws -> BarRules {
    let result = BarRules(entries)
    _ = try result.encoded()
    return result
  }

  func position(of bundle: String) -> (index: Int, count: Int)? {
    guard let index = groupIndex[bundle.lowercased()], let count = counts[section(bundle)] else {
      return nil
    }
    return (index, count)
  }

  func reordered(bundle: String, by offset: Int) throws -> BarRules {
    guard let current = position(of: bundle), offset >= -current.index,
      offset < current.count - current.index, offset != 0
    else { return self }
    let group = section(bundle)
    let members = ordered.filter { section($0) == group }
    var changed = members
    changed.insert(changed.remove(at: current.index), at: current.index + offset)
    let replacements = Dictionary(zip(members, changed), uniquingKeysWith: { first, _ in first })
    var updated = entries
    let original = Dictionary(grouping: entries[Self.orderKey, default: []]) {
      Self.parse($0)?.bundle.lowercased() ?? ""
    }
    // Only materialize missing order slots up to the last affected icon.
    guard let last = rank[members[max(current.index, current.index + offset)].lowercased()] else {
      throw CocoaError(.fileWriteUnknown)
    }
    let limit = max(last + 1, original.count)
    updated[Self.orderKey] = ordered.prefix(limit).flatMap { old -> [String] in
      let value = replacements[old] ?? old
      let id = value.lowercased()
      let title = labels[id] == value ? "" : labels[id] ?? ""
      return original[id] ?? [title + " >>> " + value]
    }
    return try Self.checked(updated)
  }
}

struct BarProfiles {
  struct Profile: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rules: BarRules
  }

  private(set) var profiles: [Profile] = []
  private(set) var selected: Profile?

  @discardableResult
  mutating func add(name: String, rules: BarRules) -> Profile {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = trimmed.isEmpty ? "我的分组" : trimmed
    var unique = base
    var suffix = 2
    while profiles.contains(where: { $0.name == unique }) {
      unique = base + " " + String(suffix)
      suffix += 1
    }
    let profile = Profile(id: UUID(), name: unique, rules: rules)
    profiles.append(profile)
    selected = profile
    return profile
  }

  @discardableResult
  mutating func replaceSelected(with rules: BarRules) -> Profile {
    guard let current = selected, let index = profiles.firstIndex(where: { $0.id == current.id })
    else { return add(name: "我的分组", rules: rules) }
    let updated = Profile(id: current.id, name: current.name, rules: rules)
    profiles[index] = updated
    selected = updated
    return updated
  }

  @discardableResult
  mutating func select(_ id: UUID) -> Profile? {
    guard let profile = profiles.first(where: { $0.id == id }) else { return nil }
    selected = profile
    return profile
  }

  mutating func remove(_ id: UUID) {
    profiles.removeAll { $0.id == id }
    if selected?.id == id { selected = nil }
  }

  mutating func clear() {
    profiles.removeAll()
    selected = nil
  }
}

extension BarProfiles {
  static let archiveLimit = 36 * 1024 * 1024
  private static let archiveVersion = 1
  private static let profileLimit = 32

  // Empty data represents an intentionally cleared profile. BarRules.decode
  // continues to refuse empty external imports, which have different semantics.
  func archiveData() throws -> Data {
    guard profiles.count <= Self.profileLimit,
      selected.map({ profiles.contains($0) }) ?? true
    else { throw StoreError.damaged }
    let rows: [[String: Any]] = try profiles.map { profile in
      guard Self.validArchiveName(profile.name) else { throw StoreError.damaged }
      let bytes = profile.rules == BarRules() ? Data() : try profile.rules.encoded()
      return ["id": profile.id.uuidString, "name": profile.name, "rules": bytes]
    }
    let root: [String: Any] = [
      "version": Self.archiveVersion, "profiles": rows, "selected": selected?.id.uuidString ?? "",
    ]
    let bytes = try PropertyListSerialization.data(
      fromPropertyList: root, format: .binary, options: 0)
    guard bytes.count <= Self.archiveLimit else { throw CocoaError(.fileWriteUnknown) }
    return bytes
  }

  static func restore(_ data: Data) throws -> BarProfiles {
    guard data.count <= archiveLimit else { throw CocoaError(.fileReadTooLarge) }
    guard
      let root = try PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let version = root["version"] as? NSNumber, CFGetTypeID(version) == CFNumberGetTypeID(),
      !CFNumberIsFloatType(version)
    else { throw StoreError.damaged }
    // A newer writer may have changed all other fields. Don't treat it as corrupt.
    if version.compare(NSNumber(value: archiveVersion)) == .orderedDescending {
      throw StoreError.incompatible
    }
    guard version as? Int == archiveVersion, root.count == 3,
      let rows = root["profiles"] as? [[String: Any]], rows.count <= profileLimit,
      let selection = root["selected"] as? String
    else { throw StoreError.damaged }

    var result = BarProfiles()
    var names = Set<String>()
    var ids = Set<UUID>()
    for row in rows {
      guard row.count == 3,
        let rawID = row["id"] as? String, let id = UUID(uuidString: rawID),
        id.uuidString == rawID, ids.insert(id).inserted,
        let name = row["name"] as? String, validArchiveName(name), names.insert(name).inserted,
        let bytes = row["rules"] as? Data, bytes.count <= BarRules.maxBytes
      else { throw StoreError.damaged }
      let rules: BarRules
      if bytes.isEmpty {
        rules = BarRules()
      } else {
        // External imports can contain unrelated preferences. Archives never do.
        guard
          let groups = try PropertyListSerialization.propertyList(from: bytes, format: nil)
            as? [String: Any],
          groups.keys.allSatisfy({
            ["arrOfNormalHidden", "arrOfForEverHidden", "arrOfAlwaysDisplay"].contains($0)
          })
        else { throw StoreError.damaged }
        rules = try BarRules.decode(bytes)
      }
      let profile = Profile(id: id, name: name, rules: rules)
      result.profiles.append(profile)
      if rawID == selection { result.selected = profile }
    }
    guard selection.isEmpty || result.selected != nil else { throw StoreError.damaged }
    return result
  }

  private static func validArchiveName(_ name: String) -> Bool {
    (1...1024).contains(name.utf8.count)
      && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
      && name.unicodeScalars.allSatisfy { scalar in
        // Foundation's controlCharacters also includes emoji joiners.
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: false
        default: true
        }
      }
  }
}

extension BarRules {
  // Default-visible applications have no order slot until the first explicit sort.
  // Keep linked labels and the membership of unobserved applications intact.
  func placing(_ row: Target, in destination: BarSection, before neighbor: String?,
               visible: [Target]) throws -> BarRules {
    let key = row.bundle.lowercased()
    guard destination == .always || !Self.isOwner(key) else { return self }
    let next = try moving(bundle: row.bundle, name: row.name, to: destination)
    var seen = Set<String>()
    var ids = [String]()
    var additions = [String]()
    for item in visible where next.section(item.bundle) == destination {
      let id = item.bundle.lowercased()
      guard !id.hasPrefix("com.apple."), id != key, seen.insert(id).inserted else { continue }
      ids.append(id)
      if !next.contains(id) {
        try Self.validateBundle(item.bundle)
        additions.append(item.name + " >>> " + item.bundle)
      }
    }
    let slot = neighbor.flatMap { ids.firstIndex(of: $0.lowercased()) } ?? ids.endIndex
    ids.insert(key, at: slot)
    var updated = next.entries
    let existing = Dictionary(grouping: updated[Self.orderKey, default: []] + additions) {
      Self.parse($0)?.bundle.lowercased() ?? ""
    }
    let originalBundle = Dictionary(
      next.ordered.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
    let all = next.ordered.map { $0.lowercased() } + ids.filter { !next.contains($0) }
    let members = Set(ids)
    var order = ids.makeIterator()
    updated[Self.orderKey] = all.flatMap { old -> [String] in
      let id = members.contains(old) ? order.next() ?? old : old
      let bundle = originalBundle[id] ?? id
      return existing[id] ?? [(next.labels[id] ?? bundle) + " >>> " + bundle]
    }
    return try Self.checked(updated)
  }
}
