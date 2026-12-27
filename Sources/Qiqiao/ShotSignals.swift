import AppKit
import AudioToolbox
import UserNotifications

enum ShotCompletion: String, Sendable {
  case saved, copied, pinned, pinnedHidden
}

@MainActor enum ShotSignals {
  static let hiddenPinMessage = "贴图已加入隐藏组，右键点七巧菜单栏图标，选择「恢复全部贴图」"
  // Keep the default UI sound policy so macOS can silence interface effects.
  private static let pop: SystemSoundID? = {
    let url = URL(fileURLWithPath: "/System/Library/Sounds/Pop.aiff")
    var sound = SystemSoundID()
    guard AudioServicesCreateSystemSoundID(url as CFURL, &sound) == noErr else { return nil }
    return sound
  }()

  static func sound() {
    if let pop { AudioServicesPlaySystemSound(pop) }
  }

  static func haptic() {
    NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
  }

  static func request(_ result: ShotCompletion) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = "七巧截图"
    content.body =
      switch result {
      case .saved: "截图已保存，可在访达中查看。"
      case .copied: "截图已复制，按 ⌘V 粘贴。"
      case .pinned: "贴图已置顶，选中后按 Esc 关闭。"
      case .pinnedHidden: hiddenPinMessage + "。"
      }
    // Replace the previous completion without displacing wake reminders or playing a second sound.
    return UNNotificationRequest(identifier: "shot.completion", content: content, trigger: nil)
  }

  static func post(_ result: ShotCompletion) async throws {
    try Task.checkCancellation()
    guard Bundle.main.bundleIdentifier != nil else { throw UNError(.notificationsNotAllowed) }
    try await UNUserNotificationCenter.current().add(request(result))
  }
}
