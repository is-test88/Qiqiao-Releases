import SwiftUI

struct PasteQueueMenu: View {
  let session: PickerSession
  private var model: Model { session.model }

  var body: some View {
    let ids = model.queue.ids
    let revision = model.queue.revision
    let newest = model.queue.newestFirst
    let done = model.queue.completed.count
    let titles = session.queueTitles(ids)
    Menu {
      Button {
        guard model.queue.flip(expected: revision) else {
          model.say("队列已变化，请重新选择")
          return
        }
      } label: {
        Label(newest ? "改为先加入的先粘贴" : "改为后加入的先粘贴", systemImage: "arrow.up.arrow.down")
      }
      Divider()
      Text("选择要移出的项目 · 保留历史记录")
      Divider()
      ForEach(ids.indices, id: \.self) { index in
        let title = titles[ids[index]] ?? ""
        Button {
          // Expiry or a new copy can reconcile the queue while this menu is open.
          guard model.queue.revision == revision else {
            model.say("队列已变化，请重新选择")
            return
          }
          model.queue.remove(at: index)
        } label: {
          Label(
            "\(index + 1)  " + String(title.prefix(28)).replacingOccurrences(of: "\n", with: " "),
            systemImage: "minus.circle")
        }
      }
    } label: {
      Label("粘贴顺序", systemImage: newest ? "arrow.up" : "list.number")
        .monospacedDigit()
    }.clayMenu().fixedSize()
      .accessibilityLabel("粘贴队列，已完成 \(done) 项，剩余 \(ids.count) 项")
      .accessibilityValue(newest ? "后加入的先粘贴" : "先加入的先粘贴")
      .help("切换粘贴顺序或移出单项，不会删除历史记录")
  }
}
