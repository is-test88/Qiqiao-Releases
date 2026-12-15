import Testing
import UserNotifications

@testable import Qiqiao

@MainActor @Test func shotNotificationsUseOnlyFixedTextAndNeverPlaySound() {
  let cases: [(ShotCompletion, String)] = [
    (.saved, "截图已保存，可在访达中查看。"),
    (.copied, "截图已复制，按 ⌘V 粘贴。"),
    (.pinned, "贴图已置顶，选中后按 Esc 关闭。"),
  ]
  for (result, body) in cases {
    let request = ShotSignals.request(result)
    #expect(request.identifier == "shot.completion")
    #expect(request.identifier != "power.end")
    #expect(request.trigger == nil)
    let content = request.content
    #expect(content.title == "七巧截图")
    #expect(content.body == body)
    #expect(content.subtitle.isEmpty)
    #expect(content.sound == nil)
    #expect(content.badge == nil)
    #expect(content.attachments.isEmpty)
    #expect(content.userInfo.isEmpty)
    #expect(content.threadIdentifier.isEmpty)
    #expect(content.categoryIdentifier.isEmpty)
    #expect(content.targetContentIdentifier == nil)
  }
}
