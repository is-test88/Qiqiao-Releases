import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Observation

// Relative sessions run through sleep. A chosen time of day tracks the wall clock.
enum PowerLimit: Equatable {
  case unlimited
  case duration(ContinuousClock.Instant)
  case until(Date)

  func deadline(now: Date = .now, instant: ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
    switch self {
    case .unlimited: return nil
    case .duration(let target): return target
    case .until(let target): return instant.advanced(by: .seconds(target.timeIntervalSince(now)))
    }
  }

  func remaining(now: Date = .now, instant: ContinuousClock.Instant = .now) -> TimeInterval? {
    switch self {
    case .unlimited: return nil
    case .duration(let target):
      let value = instant.duration(to: target).components
      return Double(value.seconds) + Double(value.attoseconds) / 1e18
    case .until(let target): return target.timeIntervalSince(now)
    }
  }
}

@MainActor @Observable final class Power {
  private(set) var sessionID = UUID()
  private(set) var lease: IOPMAssertionID = 0
  private var timer: Task<Void, Never>?
  private var limit = PowerLimit.unlimited
  private(set) var sessionLength: TimeInterval?
  private(set) var keepDisplay = false
  private(set) var lastReason: String?
  var ended: ((String) -> Void)?
  private(set) var fromLaunch = false
  var changed: (() -> Void)?
  var protect = true { didSet { reconcile() } }
  var unplug = false {
    didSet {
      reconcile()
      if active && !sourceAC && end == nil { changed?() }
    }
  }
  var autoAC = false {
    didSet {
      guard oldValue != autoAC else { return }
      if !autoAC && sourceAC { stop() }
      rules.lastPlugged = nil
      observe()
      reconcile()
    }
  }
  private(set) var sourceAC = false
  private var rules = PowerRules()
  private var updates: CFRunLoopSource?
  private let readSupply: () -> Supply?
  private(set) var batteryAvailable = false
  // Absence of a reading can also be transient. Never infer an AC transition from it.
  @discardableResult func refreshBattery() -> Supply? {
    let sample = readSupply()
    batteryAvailable = sample != nil
    return sample
  }
  var idleReason: String? {
    guard !active else { return nil }
    if autoAC && !batteryAvailable { return "未找到电池，接电自动唤醒暂不可用。可手动开始唤醒" }
    return lastReason ?? (autoAC ? "等待下一次接电，手动停止后不会立即重启" : nil)
  }

  // A status-button tooltip can outlive midnight. Use the actual date when
  // the end crosses a day, so it stays accurate without another timer.
  static func cutoff(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let clock = String(format: "%02d:%02d", calendar.component(.hour, from: date),
                       calendar.component(.minute, from: date))
    if calendar.isDate(date, inSameDayAs: now) { return clock }
    return "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日 " + clock
  }

  var sessionSummary: String {
    guard active else { return "" }
    if sourceAC { return "接电自动开启，拔电时结束" }
    let origin = fromLaunch ? "启动时开启" : "手动开启"
    if let end { return "至 " + Self.cutoff(end) + "，" + origin }
    return origin + (unplug ? "，拔电时结束" : "，持续唤醒")
  }
  private var saverTokens: [NSObjectProtocol] = []
  private var saverSession: UUID?
  private(set) var saverResult = "未观察到屏保启动"
  private func observeSaver(_ started: Bool) {
    guard active, !display else { return }
    if started {
      saverSession = sessionID
      saverResult = "收到屏保启动通知"
    } else if saverSession == sessionID {
      saverResult = "屏保已结束，唤醒仍在继续"
      saverSession = nil
    }
  }
  init(readSupply: @escaping () -> Supply? = Supply.read) {
    self.readSupply = readSupply
    for started in [true, false] {
      let name = Notification.Name("com.apple.screensaver." + (started ? "didstart" : "didstop"))
      saverTokens.append(DistributedNotificationCenter.default().addObserver(
        forName: name, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.observeSaver(started) }
      })
    }
  }
  isolated deinit {
    for token in saverTokens { DistributedNotificationCenter.default().removeObserver(token) }
    timer?.cancel()
    if let updates { CFRunLoopSourceInvalidate(updates) }
    if lease != 0 { IOPMAssertionRelease(lease) }
  }
  private func observe() {
    if !active && !autoAC {
      if let updates {
        CFRunLoopSourceInvalidate(updates)
        self.updates = nil
      }
      return
    }
    guard updates == nil,
      let source = IOPSNotificationCreateRunLoopSource(
        { context in
          guard let context else { return }
          MainActor.assumeIsolated {
            Unmanaged<Power>.fromOpaque(context).takeUnretainedValue().reconcile()
          }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
    else { return }
    updates = source
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
  }
  func reconcile() {
    if let remaining = limit.remaining(), remaining <= 0 {
      stop(reason: "计时已结束")
      return
    }
    guard autoAC || active, let supply = refreshBattery() else { return }
    switch rules.evaluate(
      supply, automatic: autoAC, active: active, sourceAC: sourceAC, protect: protect,
      unplug: unplug)
    {
    case .keep: break
    case .stop:
      stop(reason: protect && (supply.percent ?? 100) < 20 ? "电量低于 20%，已停止" : "已断开电源，唤醒结束")
    case .start:
      if !begin(.unlimited, display: keepDisplay, automatic: true) {
        lastReason = "接电启动失败，请手动重试"
        changed?()
      }
    }
  }
  func clockChanged() {
    reconcile()
    guard active else { return }
    switch limit {
    case .until:
      if !begin(limit, display: display, automatic: sourceAC, launch: fromLaunch) {
        stop(reason: "截止时间无法更新，已停止")
      }
    case .duration:
      end = limit.remaining().map { Date().addingTimeInterval($0) }
      changed?()
    case .unlimited: break
    }
  }
  func shutdown() {
    autoAC = false
    stop()
  }
  var active: Bool { lease != 0 }
  static let presetMinutes = [15, 30, 45, 60, 120, 240, 480, 0]
  var selectedMinutes: Int? {
    // The automatic session ends on unplug. Don't mark the manual
    // continuous preset as selected, since choosing it changes that rule.
    guard active, !sourceAC else { return nil }
    if end == nil { return 0 }
    guard let sessionLength else { return nil }
    return Self.presetMinutes.first { $0 > 0 && abs(Double($0 * 60) - sessionLength) < 1 }
  }
  private(set) var display = false
  private(set) var end: Date?
  static func format(_ seconds: Int) -> String {
    let s = max(0, seconds)
    return s >= 3600
      ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
      : String(format: "%02d:%02d", s / 60, s % 60)
  }
  func setDisplay(_ on: Bool) -> Bool {
    if active && on != display {
      reconcile()
      if active && !begin(limit, display: on, automatic: sourceAC, launch: fromLaunch) {
        return false
      }
    }
    keepDisplay = on
    return true
  }
  func startOnLaunch() {
    guard !active else { return }
    if !begin(.duration(.now + .seconds(3600)), display: false, launch: true) {
      lastReason = "启动唤醒失败，请检查电量或手动重试"
      changed?()
    }
  }
  func start(minutes: Int, display: Bool) -> Bool {
    guard minutes >= 0 && minutes <= 1440 else { return false }
    return begin(
      minutes == 0 ? .unlimited : .duration(.now + .seconds(minutes * 60)), display: display)
  }
  func extend(minutes: Int) -> Bool {
    guard active, (1...1440).contains(minutes), let left = limit.remaining(), left > 0,
      left + Double(minutes * 60) <= 90000 else { return false }
    let next: PowerLimit
    switch limit {
    case .unlimited: return false
    case .duration(let end): next = .duration(end + .seconds(minutes * 60))
    case .until(let end): next = .until(end.addingTimeInterval(Double(minutes * 60)))
    }
    return begin(next, display: display, automatic: sourceAC, launch: fromLaunch)
  }

  func startUntil(_ deadline: Date, display: Bool) -> Bool {
    guard deadline.timeIntervalSinceNow >= 1 else { return false }
    return begin(.until(deadline), display: display)
  }
  private func begin(
    _ next: PowerLimit, display: Bool, automatic: Bool = false, launch: Bool = false
  ) -> Bool {
    let supply = refreshBattery()
    if automatic && supply?.plugged != true { return false }
    if protect, let supply, !supply.plugged, (supply.percent ?? 100) < 20 { return false }
    let remaining = next.remaining()
    if let remaining, !(remaining > 0 && remaining <= 90000) { return false }
    let kind =
      display
      ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
    var id: IOPMAssertionID = 0
    guard
      IOPMAssertionCreateWithDescription(
        kind as CFString, "七巧保持唤醒" as CFString, nil, nil, nil, ceil(remaining ?? 0),
        kIOPMAssertionTimeoutActionRelease as CFString, &id) == kIOReturnSuccess, id != 0
    else { return false }
    // Preserve the current lease until its replacement has been granted.
    let length = next == limit ? sessionLength : remaining
    release()
    sessionLength = length
    lease = id
    self.display = display
    sourceAC = automatic
    fromLaunch = launch
    lastReason = nil
    limit = next
    if let supply { rules.lastPlugged = supply.plugged }
    observe()
    if let remaining = next.remaining() {
      if case .until(let date) = next {
        end = date
      } else {
        end = Date().addingTimeInterval(remaining)
      }
      // Anchor before enqueueing. Main-actor work must not extend the session.
      if let deadline = next.deadline() {
        timer = Task { [weak self] in
          do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
          guard !Task.isCancelled, self?.lease == id else { return }
          self?.stop(reason: "计时已结束")
        }
      }
    }
    changed?()
    return true
  }
  private func release() {
    sessionID = UUID()
    saverResult = "未观察到屏保启动"
    saverSession = nil
    timer?.cancel()
    timer = nil
    if active { IOPMAssertionRelease(lease) }
    lease = 0
    limit = .unlimited
    sessionLength = nil
    end = nil
    display = false
    sourceAC = false
    fromLaunch = false
  }
  func stop(reason: String? = nil) {
    if autoAC {
      // A missing reading at manual stop must not make recovery of the same
      // AC connection look like a fresh plug-in. Require an observed unplug.
      if let supply = refreshBattery() { rules.lastPlugged = supply.plugged }
      else if active && reason == nil { rules.lastPlugged = true }
    }
    let wasActive = active
    release()
    lastReason = reason
    observe()
    changed?()
    if wasActive, let reason { ended?(reason) }
  }
}
