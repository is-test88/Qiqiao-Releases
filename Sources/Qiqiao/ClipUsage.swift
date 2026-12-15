import Foundation

// Compute only on explicit request. Counting stored payload sizes doesn't decode clipboard data.
struct ClipUsage: Identifiable {
  let id = UUID()
  let count: Int
  private(set) var pinned = 0
  private(set) var bytes = 0
  private(set) var pinnedBytes = 0
  init(_ history: History) {
    count = history.entries.count
    for item in history.entries {
      bytes += item.size
      if item.pinned {
        pinned += 1
        pinnedBytes += item.size
      }
    }
  }
  var description: String {
    func size(_ count: Int) -> String {
      if count < 1024 { return "\(count) 字节" }
      return String(
        format: "%.2f %@", Double(count) / (count < 1_048_576 ? 1024 : 1_048_576),
        count < 1_048_576 ? "KiB" : "MiB")
    }
    return """
      已用 \(count) / \(History.capacity) 条，共 \(size(bytes))
      收藏 \(pinned) 条，占 \(size(pinnedBytes))
      普通记录 \(count - pinned) 条，占 \(size(bytes - pinnedBytes))

      内容上限 \(size(History.byteLimit))。文件只统计引用，不含原件。以上按剪贴板内容计算，磁盘和内存实际占用会有所不同。
      """
  }
}
