import Foundation
import Observation
import UserNotifications

@MainActor @Observable final class ShotFeedback {
  struct Services {
    var permission: @MainActor () async -> UNAuthorizationStatus = LaunchOptions.Services()
      .permission
    var request: @MainActor () async throws -> Bool = LaunchOptions.Services().request
    var sound: @MainActor () -> Void = { ShotSignals.sound() }
    var haptic: @MainActor () -> Void = { ShotSignals.haptic() }
    var post: @MainActor (ShotCompletion) async throws -> Void = { try await ShotSignals.post($0) }
  }

  private let defaults: UserDefaults
  private let services: Services
  @ObservationIgnored private var revision = 0
  @ObservationIgnored private var delivery = 0

  var sound: Bool { didSet { persist(sound, forKey: "shot.sound.v1") } }
  var haptic: Bool { didSet { persist(haptic, forKey: "shot.haptic.v1") } }
  private(set) var notify: Bool { didSet { persist(notify, forKey: "shot.notify.v1") } }
  private(set) var asking = false
  private(set) var message = ""

  init(defaults: UserDefaults = .standard, services: Services = Services()) {
    self.defaults = defaults
    self.services = services
    func enabled(_ key: String) -> Bool {
      guard let value = defaults.object(forKey: key) as? NSNumber,
        CFGetTypeID(value) == CFBooleanGetTypeID()
      else { return false }
      return value.boolValue
    }
    sound = enabled("shot.sound.v1")
    haptic = enabled("shot.haptic.v1")
    notify = enabled("shot.notify.v1")
  }

  private func persist(_ value: Bool, forKey key: String) {
    // UserDefaults may treat an old numeric 1 as equal to true and skip the
    // write. Remove that invalid type only when the user sets a new choice.
    if let old = defaults.object(forKey: key) as? NSNumber, CFGetTypeID(old) != CFBooleanGetTypeID()
    {
      defaults.removeObject(forKey: key)
    }
    defaults.set(value, forKey: key)
  }

  private func allowed(_ status: UNAuthorizationStatus) -> Bool {
    status == .authorized || status == .provisional
  }

  private static let permissionHint = "请在系统设置的“通知”中允许七巧发送通知，再开启此项。"

  private func denied() {
    revision += 1
    notify = false
    asking = false
    message = Self.permissionHint
  }

  func setNotify(_ on: Bool) async {
    guard !on || (!asking && !Task.isCancelled) else { return }
    revision += 1
    let token = revision
    message = ""
    if !on {
      notify = false
      asking = false
      return
    }
    asking = true
    defer { if revision == token { asking = false } }
    var status = await services.permission()
    guard token == revision, !Task.isCancelled else { return }
    if status == .notDetermined {
      do {
        let granted = try await services.request()
        guard token == revision, !Task.isCancelled else { return }
        guard granted else { return denied() }
        status = await services.permission()
        guard token == revision, !Task.isCancelled else { return }
      } catch {
        guard token == revision, !Task.isCancelled else { return }
        notify = false
        message = "未能申请通知权限，请稍后重试"
        return
      }
    }
    guard allowed(status) else { return denied() }
    notify = true
  }

  // Only a deliberate opt-in may request permission. Never show a system
  // prompt on launch or when handling a completed capture.
  private func canPost() async -> Bool {
    guard notify, !asking, !Task.isCancelled else { return false }
    let token = revision
    let status = await services.permission()
    guard token == revision, !Task.isCancelled else { return false }
    guard allowed(status) else {
      denied()
      return false
    }
    return true
  }

  func refresh() async {
    if notify {
      _ = await canPost()
    } else if !asking && message == Self.permissionHint {
      let token = revision
      let status = await services.permission()
      if revision == token && !Task.isCancelled && allowed(status) { message = "" }
    }
  }

  func completed(_ result: ShotCompletion) async {
    guard !Task.isCancelled else { return }
    if sound { services.sound() }
    if haptic { services.haptic() }
    let token = revision
    delivery += 1
    let attempt = delivery
    guard await canPost(), token == revision, attempt == delivery, !Task.isCancelled else { return }
    do {
      try await services.post(result)
      if token == revision && attempt == delivery { message = "" }
    } catch {
      if token == revision && attempt == delivery && !Task.isCancelled {
        message = "通知发送失败，请稍后重试"
      }
    }
  }
}
