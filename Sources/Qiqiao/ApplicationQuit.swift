import AppKit

@MainActor enum ApplicationQuit {
  @MainActor protocol Application: AnyObject {
    var processIdentifier: pid_t { get }
    var bundleIdentifier: String? { get }
    var localizedName: String? { get }
    var launchDate: Date? { get }
    var activationPolicy: NSApplication.ActivationPolicy { get }
    var isTerminated: Bool { get }
    func isEqual(_ object: Any?) -> Bool
    #if !QIQIAO_STORE
    func terminate() -> Bool
    #endif
  }

  typealias Lookup = @MainActor (pid_t) -> (any Application)?
  private static let system: Lookup = { NSRunningApplication(processIdentifier: $0) }
  private static let protected: Set<String> = [
    "com.apple.finder", "com.apple.dock", "com.apple.windowserver", "com.apple.loginwindow",
    "com.apple.systemuiserver", "com.apple.controlcenter", "com.apple.notificationcenterui",
    "com.apple.wallpaper.agent", "com.apple.windowmanager", "com.apple.spotlight",
    "com.apple.screencaptureui", "com.apple.systemevents", "com.apple.securityagent",
  ]
  private static var pending = Set<pid_t>()

  private static func resolve(_ row: Target, using lookup: Lookup) -> (any Application)? {
    guard row.pid > 1, row.pid != getpid(),
      let date = row.launched, date.timeIntervalSinceReferenceDate.isFinite,
      !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !row.bundle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !protected.contains(row.bundle.lowercased()),
      row.bundle.lowercased() != Bundle.main.bundleIdentifier?.lowercased(),
      let app = lookup(row.pid), app.processIdentifier == row.pid,
      app.activationPolicy == .regular, app.launchDate == date,
      app.bundleIdentifier == row.bundle, app.localizedName == row.name, !app.isTerminated
    else { return nil }
    return app
  }

  static func allowed(_ row: Target) -> Bool {
    !pending.contains(row.pid) && resolve(row, using: system) != nil
  }

  static func manualOnly(sandboxed: Bool) -> Bool {
    #if QIQIAO_STORE
    true
    #else
    sandboxed
    #endif
  }

  #if !QIQIAO_STORE
  static func perform(_ row: Target) async -> String {
    await perform(row, using: system, timeout: .seconds(3))
  }

  static func perform(_ row: Target, using lookup: Lookup, timeout: Duration) async -> String {
    guard !Task.isCancelled else { return "已取消退出请求" }
    guard pending.insert(row.pid).inserted else { return "正在等待应用退出" }
    defer { pending.remove(row.pid) }
    guard let original = resolve(row, using: lookup), let current = resolve(row, using: lookup),
      current.isEqual(original), !original.isTerminated
    else { return "应用已变化或不支持退出，请刷新后重试" }
    guard !Task.isCancelled else { return "已取消退出请求" }
    guard original.terminate() else { return "退出请求未发出，请到应用中确认保存并退出" }

    // Cancellation stops observation only. The application may still be asking to save.
    let deadline = ContinuousClock.now.advanced(by: timeout)
    var matched = false
    while !Task.isCancelled {
      if original.isTerminated {
        let live = lookup(row.pid)
        let exited = live.map { !$0.isEqual(original) || $0.isTerminated } ?? true
        if matched && exited { return "应用已退出" }
        matched = exited
      } else {
        matched = false
      }
      let now = ContinuousClock.now
      guard now < deadline else { return "尚未确认退出，请到应用中检查保存提示" }
      do {
        try await Task.sleep(
          until: min(deadline, now.advanced(by: .milliseconds(100))),
          clock: .continuous)
      } catch { break }
    }
    return "已停止等待，请到应用中检查保存提示"
  }
  #endif
}

extension NSRunningApplication: ApplicationQuit.Application {}
