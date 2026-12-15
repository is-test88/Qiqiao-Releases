import ApplicationServices
import Foundation

// One selection spans tab changes, restoration, activation and focus checks.
// Only aggregate input counts cross actors, never key or pointer contents.
struct WindowInput: Sendable {
  private let initial: [UInt32]
  private let read: @Sendable () -> [UInt32]

  init(read: @escaping @Sendable () -> [UInt32] = {
    let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
    return types.map { CGEventSource.counterForEventType(.combinedSessionState, eventType: $0) }
  }) {
    self.read = read
    initial = read()
  }

  var current: Bool { !Task.isCancelled && read() == initial }

  func permitsContinuation(after result: WindowChange) -> Bool {
    (result == .confirmed || result == .already) && current
  }
}

enum WindowChange: Equatable, Sendable {
  case confirmed, already, stale, denied, timedOut, cancelled, unavailable

  static func closureEvidence(role: AXError, listed: Bool?) -> Bool? {
    if role == .success { return false }
    guard role == .invalidUIElement, let listed else { return nil }
    return !listed
  }

  static func desired(_ action: WindowAction, displayed: Bool?, current: Bool) -> Bool {
    action == .fullScreen ? !(displayed ?? current) : action == .minimize
  }

  // The caller owns the live window handle. Keep all synchronous operations
  // on that actor and never transfer the handle to a polling task.
  static func perform(
    initial: Bool, desired: Bool, request: () -> Bool, read: () -> Bool?,
    isolation: isolated (any Actor)? = #isolation,
    now: () -> ContinuousClock.Instant = { .now },
    wait: (isolated (any Actor)?, Duration) async throws -> Void = { _, delay in
      try await Task.sleep(for: delay)
    }
  ) async -> Self {
    guard !Task.isCancelled else { return .cancelled }
    guard initial != desired else { return .already }
    let deadline = now() + .seconds(4)
    guard !Task.isCancelled else { return .cancelled }
    let accepted = request()
    guard !Task.isCancelled else { return .cancelled }
    guard accepted else { return .denied }

    // AX can acknowledge a request before completing the animation, or
    // transiently show the requested value and then snap back.
    var matched = false
    while !Task.isCancelled {
      let remaining = now().duration(to: deadline)
      guard remaining > .zero else { return .timedOut }
      do {
        try await wait(isolation, min(.milliseconds(80), remaining))
      } catch is CancellationError { return .cancelled } catch { return .unavailable }
      guard !Task.isCancelled else { return .cancelled }
      guard now() <= deadline else { return .timedOut }
      let state = read()
      guard !Task.isCancelled else { return .cancelled }
      // A synchronous accessibility read can itself run past the deadline.
      guard now() <= deadline else { return .timedOut }
      guard let state else { return .stale }
      if matched && state == desired { return .confirmed }
      matched = state == desired
    }
    return .cancelled
  }

  func message(_ action: WindowAction) -> String {
    switch self {
    case .confirmed:
      switch action {
      case .minimize: "窗口已最小化"
      case .restore: "窗口已恢复"
      case .fullScreen: "已切换全屏状态"
      case .close: "窗口已关闭"
      default: "已确认" + action.rawValue
      }
    case .already:
      switch action {
      case .minimize: "窗口已处于最小化状态"
      case .restore: "窗口未最小化"
      default: "已处于目标状态，无需操作"
      }
    case .stale: "无法确认原窗口状态，请刷新查看"
    case .denied: "应用未接受“" + action.rawValue + "”，请检查窗口状态后重试"
    case .timedOut: "尚未确认“" + action.rawValue + "”，请刷新查看"
    case .cancelled: "已停止检查窗口状态"
    case .unavailable: "当前无法核对窗口状态，请检查辅助功能权限或刷新后重试"
    }
  }
}
