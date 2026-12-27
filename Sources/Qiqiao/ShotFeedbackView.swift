import SwiftUI

struct ShotFeedbackView: View {
  @Bindable var feedback: ShotFeedback

  var body: some View {
    WorkspacePage {
      WorkspaceGroup("复制、保存或贴图成功时") {
        StudioToggleRow("播放提示音", isOn: $feedback.sound)
        Divider()
        StudioToggleRow("触控板振动", isOn: $feedback.haptic)
          .help("仅在支持触感反馈的触控板上生效")
        Divider()
        StudioToggleRow("发送系统通知", isOn: Binding(get: { feedback.notify },
          set: { value in Task { await feedback.setNotify(value) } }))
          .disabled(feedback.asking)
          .help("通知只显示操作结果，隐藏图片、文件名和路径")
        if feedback.asking || !feedback.message.isEmpty {
          Text(feedback.asking ? "正在确认通知权限…" : feedback.message).fixedSize(horizontal: false, vertical: true)
        }
      }
      HStack { Spacer(); turnOff }
    }
    .task { await feedback.refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await feedback.refresh() }
    }
  }

  private var turnOff: some View {
    Button("全部关闭") {
      feedback.sound = false
      feedback.haptic = false
      Task { await feedback.setNotify(false) }
    }.disabled(!feedback.sound && !feedback.haptic && !feedback.notify && !feedback.asking)
  }
}
