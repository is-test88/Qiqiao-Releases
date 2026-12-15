import Foundation

/// Group the filtered, sorted snapshot without coalescing any window identities.
struct CycleGroups {
  private enum Owner: Hashable {
    case bundle(String)
    case process(pid_t)
    case unknown(UUID)

    init(_ row: Target) {
      let bundle = row.bundle.trimmingCharacters(in: .whitespacesAndNewlines)
      if !bundle.isEmpty { self = .bundle(bundle.lowercased()) }
      else if row.pid > 0 { self = .process(row.pid) }
      else { self = .unknown(row.id) }
    }
  }

  static func ordered(_ rows: [Target]) -> [Target] {
    var bucket: [Owner: Int] = [:]
    var groups: [[Target]] = []
    for row in rows {
      let key = Owner(row)
      if let index = bucket[key] {
        groups[index].append(row)
      } else {
        bucket[key] = groups.count
        groups.append([row])
      }
    }
    return groups.flatMap { $0 }
  }

  private var starts: [Int] = []
  private var memberships: [UUID: (group: Int, offset: Int)] = [:]
  private let total: Int
  var canJump: Bool { starts.count > 1 }

  // Search preserves snapshot order. Rebuild only the offsets of surviving rows.
  init(_ rows: [Target]) {
    total = rows.count
    var previous: Owner?
    for (offset, row) in rows.enumerated() {
      let owner = Owner(row)
      if owner != previous {
        starts.append(offset)
        previous = owner
      }
      memberships[row.id] = (starts.count - 1, offset)
    }
  }

  func position(_ id: UUID) -> (index: Int, count: Int)? {
    guard let (group, offset) = memberships[id] else { return nil }
    let end = group + 1 < starts.count ? starts[group + 1] : total
    let count = end - starts[group]
    return count > 1 ? (offset - starts[group] + 1, count) : nil
  }

  func destination(from id: UUID, direction: Int) -> Int? {
    guard canJump, direction != 0, let group = memberships[id]?.group else { return nil }
    return starts[(group + direction.signum() + starts.count) % starts.count]
  }
}
