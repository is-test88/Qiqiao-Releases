import Foundation

extension DesktopSnapshot {
  func annotate(_ rows: [Target]) -> [Target] {
    guard !rows.isEmpty else { return [] }
    let byOwner = Dictionary(grouping: entries.indices) { entries[$0].surface.pid }
    var numbers = Set<UInt32>()
    var repeated = Set<UInt32>()
    for entry in entries where !numbers.insert(entry.surface.number).inserted {
      repeated.insert(entry.surface.number)
    }

    func usable(_ rect: CGRect) -> Bool {
      !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite
        && rect.maxX.isFinite && rect.maxY.isFinite
        && rect.size.width >= 1 && rect.size.height >= 1
        && rect.maxX > rect.minX && rect.maxY > rect.minY
    }

    func state(_ index: Int) -> DesktopScope {
      let entry = entries[index], surface = entry.surface
      guard surface.number != 0, !repeated.contains(surface.number),
        usable(surface.bounds), let visible = entry.onScreen
      else { return .unknown }
      return visible ? .onScreen : .offScreen
    }

    var ids = Set<UUID>()
    var duplicateIDs = Set<UUID>()
    var result = rows
    var candidates = [Int: Int]()
    var claimed = Set<Int>()
    var shared = Set<Int>()
    for (i, row) in rows.enumerated() {
      result[i].placement = .unknown
      let indices = row.pid > 0 ? byOwner[row.pid] ?? [] : []
      if row.appOnly {
        let visible = indices.compactMap { state($0) == .onScreen ? entries[$0].surface : nil }
        result[i].surfaces = visible
        if !visible.isEmpty {
          result[i].placement = .onScreen
          result[i].detail = "\(visible.count) 个可见窗口"
        } else if !changingOwners.contains(row.pid) && !indices.isEmpty && indices.allSatisfy({ state($0) == .offScreen }) {
          result[i].placement = .offScreen
          result[i].detail = "仅屏外 · \(indices.count) 个窗口"
        } else {
          result[i].detail = "窗口位置未确认"
        }
        continue
      }

      if !ids.insert(row.id).inserted { duplicateIDs.insert(row.id) }
      guard let frame = row.bounds, usable(frame) else { continue }
      // Count every edge, including unknown-state surfaces and rows with
      // multiple matches. Either can invalidate another row's apparent match.
      var candidate: Int?
      var ambiguous = false
      for index in indices {
        let rect = entries[index].surface.bounds
        guard usable(rect), abs(frame.minX - rect.minX) <= 1, abs(frame.minY - rect.minY) <= 1,
          abs(frame.width - rect.width) <= 1, abs(frame.height - rect.height) <= 1
        else { continue }
        if !claimed.insert(index).inserted { shared.insert(index) }
        if candidate != nil { ambiguous = true }
        candidate = index
      }
      if !ambiguous { candidates[i] = candidate }
    }
    // The original UUID, AX title and bounds remain the only action identity.
    for (i, index) in candidates where !shared.contains(index) && !duplicateIDs.contains(rows[i].id) {
      result[i].placement = state(index)
    }
    return result
  }
}
