import CoreGraphics

enum StatusEntry {
  // A hidden menu bar can slide offscreen vertically. Only test horizontal
  // placement and the sensor housing, not temporary menu bar visibility.
  static func fits(_ item: CGRect, screen: CGRect, left: CGRect?, right: CGRect?) -> Bool {
    func valid(_ rect: CGRect) -> Bool {
      rect.width.isFinite && rect.height.isFinite && rect.size.width > 0 && rect.size.height > 0
        && !rect.isInfinite && rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite
    }
    guard valid(item), valid(screen), screen.minX <= item.minX, item.maxX <= screen.maxX
    else { return false }
    if left == nil && right == nil { return true }
    guard let left, let right, valid(left), valid(right),
      screen.contains(left), screen.contains(right), left.maxX <= right.minX else { return false }
    return item.maxX <= left.maxX && item.minX >= left.minX
      || item.minX >= right.minX && item.maxX <= right.maxX
  }
}

// Only the boundary belongs to us. Never reorder the applications relative to each other.
struct BarBoundary: Equatable, Sendable {
  let start: CGPoint
  let end: CGPoint
  let neighbor: Int32

  enum Reading: Equatable, Sendable {
    case pending, aligned, misplaced(BarBoundary)
  }

  static func read(anchor: CGRect, items: [(Int32, CGRect)], expected: Set<Int32>, screen: CGRect) -> Reading {
    guard screen.contains(anchor), anchor.minY - screen.minY < 12,
      (16...48).contains(anchor.width), (16...42).contains(anchor.height),
      !expected.isEmpty else { return .pending }
    let visible = items.filter { pid, frame in
      pid > 0 && expected.contains(pid) && screen.contains(frame) && abs(frame.midY - anchor.midY) < 4
        && (12...240).contains(frame.width) && (12...44).contains(frame.height)
    }
    // An app may launch before its status item exists. Never certify an incomplete scan.
    guard Set(visible.map { $0.0 }) == expected,
      let (pid, last) = visible.max(by: { $0.1.maxX < $1.1.maxX }) else { return .pending }
    if last.maxX <= anchor.minX + 2 { return .aligned }
    guard last.minX >= anchor.maxX - 2 else { return .pending }
    return .misplaced(Self(start: .init(x: anchor.midX, y: anchor.midY),
                           end: .init(x: last.maxX - 5, y: anchor.midY), neighbor: pid))
  }
}

// Require two consecutive identical observations. A late AX update after a drop
// is not permission to drag a second time.
struct BoundaryCheck {
  enum Action: Equatable { case wait, finish, move(BarBoundary), unresolved }
  private var previous: BarBoundary.Reading = .pending
  private var moved = false
  private var reads = 0
  private var checksAfterMove = 0
  var delay: Int {
    if moved { return checksAfterMove == 0 ? 240 : 480 }
    if case .misplaced = previous { return 100 }
    return [240, 320, 480, 720, 1100, 1500][min(reads, 5)]
  }

  mutating func observe(_ reading: BarBoundary.Reading) -> Action {
    let stable = previous == reading
    previous = reading
    if moved {
      checksAfterMove += 1
      if reading == .aligned { return .finish }
      if checksAfterMove < 2 { return .wait }
      if stable, case .misplaced = reading { return .unresolved }
      return .finish
    }
    reads += 1
    if stable {
      switch reading {
      case .aligned: return .finish
      case .misplaced(let move):
        moved = true
        return .move(move)
      case .pending: break
      }
    }
    if reads == 6, case .misplaced = reading { return .wait }
    return reads >= 6 ? .finish : .wait
  }
}
