import Foundation

/// The system places an icon itself when its application launches after the
/// last edit, and layouts saved by earlier versions were never ordered. A
/// routine reveal only looks. The move waits until the group is hidden again,
/// so the pointer is never taken while the user is about to click an icon.
struct BarOrderRepair: Equatable, Sendable {
  // Repairs that do not help must not keep showing and hiding the group.
  static let limit = 2
  private(set) var needed = false
  private(set) var attempts = 0
  var canSchedule: Bool { needed && attempts < Self.limit }

  /// What the latest settled reveal showed.
  mutating func revealed(ordered: Bool) {
    needed = !ordered
    if ordered { attempts = 0 }
  }

  /// A user edit changed the groups: fresh repairs are reasonable again.
  mutating func edited() { attempts = 0 }

  /// Take the request for one repair, or drop it when repairs did not help.
  mutating func take() -> Bool {
    guard needed else { return false }
    needed = false
    guard attempts < Self.limit else { return false }
    attempts += 1
    return true
  }
}
