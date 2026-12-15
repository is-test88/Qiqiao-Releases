import SwiftUI

struct PasteQueueMenu: View {
  let model: Model
  private func queuedTitles(_ ids: [UUID]) -> [UUID: String] {
    var remaining = Set(ids)
    var titles: [UUID: String] = [:]
    for item in model.history.entries where remaining.remove(item.id) != nil {
      titles[item.id] = item.title
      if remaining.isEmpty { break }
    }
    return titles
  }

  var body: some View {
    let ids = model.queue.ids
    let revision = model.queue.revision
    let newest = model.queue.newestFirst
    let done = model.queue.completed.count
    let titles = queuedTitles(ids)
    Menu {
      Button {
        guard model.queue.flip(expected: revision) else {
          model.say("队列已变化，请重新选择")
          return
        }
        model.say(model.queue.newestFirst ? "后加入的先粘贴，请复制下一条" : "先加入的先粘贴，请复制下一条")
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
      Label("队列 \(done)/\(done + ids.count)", systemImage: newest ? "arrow.up" : "list.number")
        .monospacedDigit()
    }.clayMenu().fixedSize()
      .accessibilityLabel("粘贴队列，已完成 \(done) 项，剩余 \(ids.count) 项")
      .accessibilityValue(newest ? "后加入的先粘贴" : "先加入的先粘贴")
      .help("切换粘贴顺序或移出单项，不会删除历史记录")
  }
}
