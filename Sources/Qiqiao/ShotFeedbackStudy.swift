#if PREVIEW_FIXTURES
  import Foundation
  import UserNotifications

  @MainActor enum ShotFeedbackStudy {
    private enum Failure: Error {
      case initial, independent, enabled, restored, signals, content, revoked, disabled, declined
    }

    @MainActor private final class Recorder {
      var status = UNAuthorizationStatus.notDetermined
      var grant = true
      var requests = 0
      var sounds = 0
      var haptics = 0
      var posts: [ShotCompletion] = []

      var services: ShotFeedback.Services {
        ShotFeedback.Services(
          permission: { self.status },
          request: {
            self.requests += 1
            self.status = self.grant ? .authorized : .denied
            return self.grant
          },
          sound: { self.sounds += 1 },
          haptic: { self.haptics += 1 },
          post: { self.posts.append($0) })
      }
    }

    static func verify() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let suite = "local.qiqiao.sandboxprobe.shot." + UUID().uuidString
      let other = suite + ".other"
      guard let a = UserDefaults(suiteName: suite), let b = UserDefaults(suiteName: other)
      else { throw CocoaError(.fileReadUnknown) }
      defer {
        a.removePersistentDomain(forName: suite)
        b.removePersistentDomain(forName: other)
      }

      // An existing wake reminder preference must neither opt in nor be overwritten.
      a.set(true, forKey: "power.notify.v1")
      let recorder = Recorder()
      let feedback = ShotFeedback(defaults: a, services: recorder.services)
      await feedback.completed(.saved)
      guard !feedback.sound, !feedback.haptic, !feedback.notify, !feedback.asking,
        recorder.sounds == 0, recorder.haptics == 0, recorder.requests == 0, recorder.posts.isEmpty
      else { throw Failure.initial }

      feedback.sound = true
      await feedback.completed(.copied)
      feedback.sound = false
      feedback.haptic = true
      await feedback.completed(.pinned)
      guard recorder.sounds == 1, recorder.haptics == 1, recorder.requests == 0,
        recorder.posts.isEmpty
      else { throw Failure.independent }

      feedback.sound = true
      await feedback.setNotify(true)
      guard feedback.notify, !feedback.asking, recorder.requests == 1 else { throw Failure.enabled }
      let restored = ShotFeedback(defaults: a, services: recorder.services)
      let separate = ShotFeedback(defaults: b, services: recorder.services)
      guard restored.notify, restored.sound, restored.haptic,
        !separate.notify, !separate.sound, !separate.haptic
      else { throw Failure.restored }

      let cases: [(ShotCompletion, String)] = [
        (.saved, "截图已保存，可在访达中查看。"),
        (.copied, "截图已复制，按 ⌘V 粘贴。"),
        (.pinned, "贴图已置顶，选中后按 Esc 关闭。"),
      ]
      for (result, body) in cases {
        await restored.completed(result)
        // Construct the request locally. Never submit it to the notification center.
        let request = ShotSignals.request(result)
        let content = request.content
        guard request.identifier == "shot.completion", request.trigger == nil,
          content.title == "七巧截图", content.body == body, content.subtitle.isEmpty,
          content.sound == nil, content.attachments.isEmpty, content.userInfo.isEmpty
        else { throw Failure.content }
      }
      guard recorder.posts == [.saved, .copied, .pinned], recorder.requests == 1,
        recorder.sounds == 4, recorder.haptics == 4
      else { throw Failure.signals }

      await restored.setNotify(false)
      await restored.completed(.saved)
      guard !restored.notify, recorder.posts.count == 3, recorder.requests == 1,
        recorder.sounds == 5, recorder.haptics == 5
      else { throw Failure.disabled }
      await restored.setNotify(true)
      guard restored.notify, recorder.requests == 1 else { throw Failure.enabled }
      recorder.status = .denied
      await restored.refresh()
      await restored.completed(.copied)
      guard !restored.notify, !restored.message.isEmpty, recorder.posts.count == 3,
        a.bool(forKey: "power.notify.v1"), b.object(forKey: "power.notify.v1") == nil,
        !ShotFeedback(defaults: a, services: recorder.services).notify
      else { throw Failure.revoked }

      recorder.status = .notDetermined
      recorder.grant = false
      await separate.setNotify(true)
      await separate.setNotify(true)
      await separate.completed(.pinned)
      guard !separate.notify, !separate.asking, !separate.message.isEmpty, recorder.requests == 2,
        recorder.posts.count == 3, recorder.sounds == 6, recorder.haptics == 6
      else { throw Failure.declined }
      print(
        "shot-feedback sandbox=1 simulated=1 results=3 preferences=isolated enabled=1 declined=blocked revoked=blocked disabled=1 payload=fixed"
      )
    }
  }
#endif
