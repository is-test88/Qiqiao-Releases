import CoreGraphics
import Foundation

struct DesktopSnapshot: Sendable {
  struct Entry: Sendable, Equatable {
    let surface: WindowSurface
    let onScreen: Bool?
  }

  let entries: [Entry]
  // A sibling seen only before or after enumeration invalidates an
  // application-wide negative. It must not become an actionable candidate.
  private(set) var changingOwners: Set<pid_t> = []

  static func capture(owners: Set<pid_t>) -> DesktopSnapshot {
    guard owners.contains(where: { $0 > 0 }) else { return Self(entries: []) }
    func sample(_ options: CGWindowListOption) -> [[String: Any]]? {
      CGWindowListCopyWindowInfo(options.union(.excludeDesktopElements), kCGNullWindowID)
        as? [[String: Any]]
    }
    let before = sample(.optionOnScreenOnly)
    guard let all = sample(.optionAll) else { return Self(entries: []) }
    let after = sample(.optionOnScreenOnly)
    return merge(all, before: before, after: after, owners: owners)
  }

  static func parse(_ rows: [[String: Any]], owners: Set<pid_t>) -> DesktopSnapshot {
    merge(rows, before: nil, after: nil, owners: owners)
  }

  static func merge(
    _ rows: [[String: Any]], before: [[String: Any]]?, after: [[String: Any]]?, owners: Set<pid_t>
  ) -> DesktopSnapshot {
    guard !owners.isEmpty else { return Self(entries: []) }
    let all = Sample(rows, owners: owners)
    // Only the visible samples use other owners, solely as transient evidence that
    // both queries returned a stable display. Never return them to the caller.
    let first = Sample(before ?? [], owners: nil)
    let last = Sample(after ?? [], owners: nil)
    let stable = first.visible.filter { number, surface in last.visible[number] == surface }
    let canInferAbsence = !stable.isEmpty && !first.incomplete && !last.incomplete
    var snapshot = Self(entries: all.entries.map { entry in
      let surface = entry.surface
      let number = surface.number
      let unknown = Entry(surface: surface, onScreen: nil)
      guard !all.blocked.contains(number) else { return unknown }
      guard before != nil, after != nil else { return entry }
      if first.seen.contains(number) || last.seen.contains(number) {
        guard entry.onScreen != false, stable[number] == surface else { return unknown }
        return Entry(surface: surface, onScreen: true)
      }
      if let explicit = entry.onScreen { return explicit ? unknown : entry }
      // Absence does not distinguish minimized, hidden, or another Space.
      return Entry(surface: surface, onScreen: canInferAbsence ? false : nil)
    })
    let observed = Set(all.entries.map { $0.surface.number })
    for sample in [first, last] {
      for (number, surface) in sample.visible where owners.contains(surface.pid) && !observed.contains(number) {
        snapshot.changingOwners.insert(surface.pid)
      }
    }
    return snapshot
  }

  private struct Sample {
    var entries = [Entry]()
    var seen = Set<CGWindowID>()
    var blocked = Set<CGWindowID>()
    var visible = [CGWindowID: WindowSurface]()
    var incomplete = false

    init(_ rows: [[String: Any]], owners: Set<pid_t>?) {
      for row in rows {
        guard let number = Self.number(row[kCGWindowNumber as String]) as? CGWindowID,
          number != kCGNullWindowID
        else {
          incomplete = true
          continue
        }
        if !seen.insert(number).inserted { blocked.insert(number) }
        guard let pid = Self.number(row[kCGWindowOwnerPID as String]) as? pid_t, pid > 0,
          owners?.contains(pid) != false,
          Self.number(row[kCGWindowLayer as String]) as? Int == 0,
          let frame = row[kCGWindowBounds as String] as? NSDictionary,
          let bounds = CGRect(dictionaryRepresentation: frame),
          !bounds.isInfinite, !bounds.isNull,
          bounds.size.width >= 1, bounds.size.height >= 1,
          bounds.minX.isFinite, bounds.minY.isFinite, bounds.maxX.isFinite, bounds.maxY.isFinite,
          bounds.maxX > bounds.minX, bounds.maxY > bounds.minY
        else { continue }
        let surface = WindowSurface(number: number, pid: pid, bounds: bounds)
        var onScreen: Bool?
        if let value = row[kCGWindowIsOnscreen as String] {
          if let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
            onScreen = flag.boolValue
          } else {
            blocked.insert(number)
          }
        }
        if owners == nil {
          if onScreen != false { visible[number] = surface }
        } else {
          entries.append(Entry(surface: surface, onScreen: onScreen))
        }
      }
      for number in blocked { visible[number] = nil }
    }

    private static func number(_ raw: Any?) -> NSNumber? {
      guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
        return nil
      }
      return number
    }
  }
}
