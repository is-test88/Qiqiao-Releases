import Foundation

/// Only remember which running applications had icons. Never reuse old AX targets or titles.
struct BarRecovery {
  struct Owner: Hashable {
    let bundle: String
    let pid: Int32
    let launched: Date?
    init(_ target: Target) {
      bundle = target.bundle
      pid = target.pid
      launched = target.launched
    }
  }
  private var known: Set<Owner> = []
  // Only built-in labels and SF Symbols, never AX titles or action IDs.
  private var symbols: [Owner: [BarSystemItem]] = [:]

  func arrangement(_ rows: [Target]) -> [Target] {
    rows.flatMap { row -> [Target] in
      guard row.appOnly, let items = symbols[Owner(row)] else { return [row] }
      return items.map {
        Target(pid: row.pid, name: $0.title, detail: row.detail, appOnly: true,
          bundle: row.bundle, launched: row.launched, systemSymbol: $0.symbol)
      }
    }
  }

  private var confirmed: [Owner: Int] = [:]
  private var reduced = Set<BarSection>()
  private var nextRetry: [BarSection: Duration] = [:]
  private(set) var missing = Set<BarSection>()

  mutating func pending(rules: BarRules, running: [Target]) -> [Target] {
    let apps = Set(running.map(Owner.init))
    known.formIntersection(apps)
    symbols = symbols.filter { apps.contains($0.key) }
    confirmed = confirmed.filter { apps.contains($0.key) }
    reduced.removeAll()
    missing.removeAll()
    return catalog(rules: rules, live: [], running: running)
  }

  private func catalog(rules: BarRules, live: [Target], running: [Target]) -> [Target] {
    var owners = Set(live.map(Owner.init))
    let fallback = running.compactMap { app -> Target? in
      let key = Owner(app)
      guard known.contains(key), !rules.contains(app.bundle),
        owners.insert(key).inserted
      else { return nil }
      return Target(
        pid: app.pid, name: app.name, detail: "图标未确认", appOnly: true, bundle: app.bundle, launched: app.launched)
    }
    return rules.merge(live: live + fallback, running: running)
  }

  mutating func finish(rules: BarRules, live: [Target], running: [Target]) -> [Target] {
    let apps = Set(running.map(Owner.init))
    let valid = live.filter { !$0.appOnly && $0.pid > 0 && apps.contains(Owner($0)) }
    known.formIntersection(apps)
    // A second application can gain an icon while the first loses one.
    // Compare per instance, without retaining old titles, UUIDs or AX handles.
    var counts: [Owner: Int] = [:]
    for icon in valid { counts[Owner(icon), default: 0] += 1 }
    reduced = Set(confirmed.compactMap { owner, count in
      guard apps.contains(owner), counts[owner, default: 0] < count else { return nil }
      return rules.section(owner.bundle)
    })
    symbols.removeAll()
    for row in valid {
      if let symbol = row.systemSymbol, row.launched != nil {
        symbols[Owner(row), default: []].append(.init(title: row.name, symbol: symbol))
      }
    }
    confirmed = counts
    known.formUnion(counts.keys)
    let rows = catalog(rules: rules, live: valid, running: running)
    let expected = Set(rows.filter { $0.pid > 0 }.map { rules.section($0.bundle) })
    missing = expected.subtracting(valid.map { rules.section($0.bundle) })
    return rows
  }

  mutating func reserveRetry(at now: Duration) -> Bool {
    let eligible = missing.union(reduced).filter { now >= nextRetry[$0, default: .zero] }
    guard !eligible.isEmpty else { return false }
    for group in eligible { nextRetry[group] = now + .seconds(30) }
    return true
  }
}
