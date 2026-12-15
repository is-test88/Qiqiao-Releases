import Foundation

/// First seen together means tied. A scan cannot tell which of its new windows opened first.
struct WindowDiscovery<Handle: Hashable> {
  private struct Key: Hashable {
    let pid: pid_t
    let launched: Date
    let handle: Handle
  }

  private var batch: UInt64 = 0
  private var previous: [Key: UInt64] = [:]
  private var deferred: [Key: UInt64] = [:]

  /// Pass eligible handles before scope and search. Mark only incomplete AX reads as missing.
  /// A complete scan (including an empty one) drops absent and excluded handles immediately.
  mutating func observe(
    _ entries: [(pid_t, Date, Handle)], missing: [pid_t: Date] = [:]
  ) -> [UInt64] {
    guard !Task.isCancelled else { return [] }
    let next = batch + 1
    var current: [Key: UInt64] = [:]
    var order: [UInt64] = []
    order.reserveCapacity(entries.count)
    for (pid, launched, handle) in entries {
      let key = Key(pid: pid, launched: launched, handle: handle)
      let first = previous[key] ?? deferred[key] ?? next
      current[key] = first
      order.append(first)
    }

    // Only confirmed handles from the immediately preceding scan get one grace round.
    // Never extend a deferral or emit an unverified window in this scan's results.
    var pending: [Key: UInt64] = [:]
    if !missing.isEmpty {
      for (key, first) in previous where missing[key.pid] == key.launched && current[key] == nil {
        pending[key] = first
      }
    }
    guard !Task.isCancelled else { return [] }
    batch = next
    previous = current
    deferred = pending
    return order
  }
}
