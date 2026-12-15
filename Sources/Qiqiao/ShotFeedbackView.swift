import SwiftUI

struct ShotFeedbackView: View {
  @Bindable var feedback: ShotFeedback


  var body: some View {
    Group {
      WorkspacePage {
        WorkspaceGroup("标注后保存、复制或置顶成功时") {
          StudioRow("播放提示音") { Toggle("播放提示音", isOn: $feedback.sound).labelsHidden() }
          Divider()
          StudioRow("触控板振动", "仅限支持触感反馈的设备。") {
            Toggle("触控板振动", isOn: $feedback.haptic).labelsHidden()
          }
          Divider()
          StudioRow("发送系统通知", "只显示操作结果，隐藏图片、文件名和路径。") {
            Toggle("发送系统通知", isOn: Binding(get: { feedback.notify },
              set: { value in Task { await feedback.setNotify(value) } })).labelsHidden().disabled(feedback.asking)
          }
          if feedback.asking || !feedback.message.isEmpty {
            Text(feedback.asking ? "正在确认通知权限…" : feedback.message).fixedSize(horizontal: false, vertical: true)
          }
        }.toggleStyle(.switch)
        HStack { Spacer(); turnOff }
      }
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
