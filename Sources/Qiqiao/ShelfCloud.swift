import SwiftUI

// Only inspect the items explicitly selected. Do not enumerate folders or read file data.
enum ShelfCloud {
  struct Pending: Sendable {
    var iCloud: [URL] = []
    var finder: [URL] = []
    var count: Int { iCloud.count + finder.count }
  }

  @concurrent static func inspect(_ files: [URL]) async throws -> Pending {
    var pending = Pending()
    for var file in files {
      try Task.checkCancellation()
      var info = stat()
      guard stat(file.path, &info) == 0 else { throw ShelfRelocation.Failure.changed }
      file.removeAllCachedResourceValues()
      let values = try file.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
      guard info.st_flags & UInt32(SF_DATALESS) != 0 || values.ubiquitousItemDownloadingStatus == .notDownloaded
      else { continue }
      if values.isUbiquitousItem == true {
        pending.iCloud.append(file)
      } else {
        pending.finder.append(file)
      }
    }
    return pending
  }

  @concurrent static func download(_ files: [URL]) async throws {
    for file in files {
      try Task.checkCancellation()
      try FileManager.default.startDownloadingUbiquitousItem(at: file)
    }
  }
}

@MainActor @Observable final class ShelfCloudWait {
  var pending: ShelfCloud.Pending
  let total: Int
  let cancel: () -> Void
  private(set) var requested = false
  func confirm() { requested = true }

  init(_ pending: ShelfCloud.Pending, total: Int, cancel: @escaping () -> Void) {
    self.pending = pending
    self.total = total
    self.cancel = cancel
  }

  func present() -> NSPanel {
    let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    panel.title = "七巧 · 暂存架"
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    let view = NSHostingView(rootView: ShelfCloudControls(wait: self))
    panel.contentView = view
    panel.setContentSize(view.fittingSize)
    panel.center()
    NSApp.activate()
    panel.makeKeyAndOrderFront(nil)
    return panel
  }
}

private struct ShelfCloudControls: View {
  let wait: ShelfCloudWait

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("等待云端文件", systemImage: "icloud.and.arrow.down").font(.headline)
      ProgressView(value: Double(wait.total - wait.pending.count), total: Double(wait.total))
      Text("已就绪 \(wait.total - wait.pending.count) / \(wait.total) 项")
      if let first = (wait.pending.finder + wait.pending.iCloud).first {
        Text(first.lastPathComponent).lineLimit(1).truncationMode(.middle).help(first.lastPathComponent)
      }
      if !wait.pending.finder.isEmpty {
        Text("有 \(wait.pending.finder.count) 项需在访达中下载。下载后会自动继续。")
      }
      Text("取消只停止七巧等待，系统可能继续下载。").font(.callout).foregroundStyle(.secondary)
      HStack {
        Spacer()
        Button("取消等待", action: wait.cancel).keyboardShortcut(.cancelAction)
        if !wait.requested && !wait.pending.iCloud.isEmpty {
          Button("从 iCloud 下载", action: wait.confirm).keyboardShortcut(.defaultAction)
        }
      }
    }.padding(20).frame(width: 380, height: 256, alignment: .topLeading)
  }
}
