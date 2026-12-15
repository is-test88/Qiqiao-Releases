import AppKit

@MainActor enum ShelfDragGate {
  // Do not ask file providers for bytes, paths or access grants before a drop.
  static func accepts(_ board: NSPasteboard, since baseline: Int) -> Bool {
    let revision = board.changeCount
    guard revision != baseline, ShelfContentBoard.canRead(board) else { return false }
    return board.changeCount == revision
  }
}

struct ShelfCorner {
  private var entered: TimeInterval?
  private var screen: CGRect?
  private var choice = 0
  private var last: TimeInterval?
  mutating func sample(_ point: CGPoint, screen frame: CGRect, corner: Int, time: TimeInterval)
    -> Bool
  {
    let left = corner == 1 || corner == 3
    let top = corner <= 2
    let dx = left ? point.x - frame.minX : frame.maxX - point.x
    let dy = top ? frame.maxY - point.y : point.y - frame.minY
    guard (1...4).contains(corner), (0...24).contains(dx), (0...24).contains(dy) else {
      self = Self()
      return false
    }
    if screen != frame || choice != corner || last.map({ time < $0 || time - $0 > 0.18 }) != false {
      entered = time
    }
    screen = frame
    choice = corner
    last = time
    return time - (entered ?? time) >= 0.18
  }
}

// Freeze the file publication and destination for one physical drag. A change
// after validation ends this session instead of retargeting it to another app.
struct ShelfDragSession {
  enum Step: Equatable { case wait, inspect, sample, finish }
  let baseline: Int
  let page: UUID
  let start: TimeInterval
  private(set) var accepted: Int?
  private var checked: Int?
  private(set) var offered = false
  private var ended = false

  init(baseline: Int, page: UUID, start: TimeInterval) {
    self.baseline = baseline
    self.page = page
    self.start = start
  }

  mutating func step(revision: Int, time: TimeInterval, pressed: Bool, eligible: Bool) -> Step {
    guard !ended, pressed, eligible, time >= start, time - start < 120,
      accepted == nil || accepted == revision
    else {
      ended = true
      return .finish
    }
    if offered { return .wait }
    if accepted != nil { return .sample }
    if revision == baseline || revision == checked { return .wait }
    checked = revision
    return .inspect
  }

  mutating func validate(_ revision: Int) {
    if !ended, revision == checked { accepted = revision }
  }

  mutating func didOffer() { offered = true }
}
