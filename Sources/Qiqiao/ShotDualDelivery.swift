import SwiftUI

/// Keep the exact flattened bytes until both destinations have acknowledged them.
/// A retry must never render a newer edit, duplicate a file or re-copy a successful side.
@MainActor @Observable final class ShotDualDelivery {
  typealias Save = @MainActor (Data) async throws -> URL
  let png: Data
  private(set) var file: URL?
  private(set) var saveFailure: ShotSaveDestination.Failure?
  var saveError: String? { saveFailure?.errorDescription }
  // An original retained during a conflict still belongs to the user
  // after another destination succeeds or returns a different error.
  private(set) var recoveryURLs: [URL] = []
  var recoveryURL: URL? { recoveryURLs.last }
  private(set) var copy: ShotClipboard.Result?
  private(set) var running = false

  init(png: Data) { self.png = png }

  var complete: Bool { file != nil && copy == .copied }

  static func saveToConfirmedURL(_ url: URL) -> Save {
    // Bind the destination before rendering. Even a rejected file selection
    // must not prevent the independent clipboard side from succeeding.
    let destination = Result { try ShotSaveDestination(url) }
    return { data in
      try await destination.get().write(data)
      return url
    }
  }

  func deliver(save: Save?, clipboard: ShotClipboard?) async {
    guard !running, !png.isEmpty, !Task.isCancelled else { return }
    running = true
    defer { running = false }
    if file == nil, let save {
      // The save operation returns only after publication. Late cancellation
      // must not erase the acknowledgement and cause a second file on retry.
      do { file = try await save(png); saveFailure = nil }
      catch is CancellationError { return }
      catch {
        saveFailure = error as? ShotSaveDestination.Failure
        if let retained = saveFailure?.recoveryURL, !recoveryURLs.contains(retained) {
          recoveryURLs.append(retained)
        }
      }
    }
    guard copy != .copied, let clipboard, !Task.isCancelled else { return }
    copy = clipboard.commit(png)
  }
}

struct ShotDeliveryReview: View {
  let delivery: ShotDualDelivery
  let save: () -> Void
  let copy: () -> Void
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("复制并保存").font(.headline)
        Spacer()
        Button(delivery.complete ? "完成" : "返回编辑", action: close).keyboardShortcut(.cancelAction)
      }
      HStack {
        if let file = delivery.file {
          Label("已保存 " + file.lastPathComponent, systemImage: "checkmark.circle")
            .lineLimit(1).truncationMode(.middle).help(file.path)
        } else {
          Label(delivery.saveError ?? "保存失败，请检查位置或可用空间", systemImage: "exclamationmark.circle")
          Spacer()
          Button("另存 PNG…", action: save)
        }
      }
      if !delivery.recoveryURLs.isEmpty {
        Button("在访达显示保留的文件（\(delivery.recoveryURLs.count)）") {
          NSWorkspace.shared.activateFileViewerSelecting(delivery.recoveryURLs)
        }
      }
      HStack {
        if delivery.copy == .copied {
          Label("已复制图片", systemImage: "checkmark.circle")
        } else {
          let changed = delivery.copy == .changed
          Label(changed ? "剪贴板有新内容，未覆盖" : "未能复制图片", systemImage: "exclamationmark.circle")
          Spacer()
          Button(changed ? "替换为这张图" : "重新复制", action: copy)
        }
      }
    }
    .padding(20).frame(width: 430)
    .background(Color.cream, in: RoundedRectangle(cornerRadius: 20))
    .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
    .disabled(delivery.running)
  }
}

extension ShotSaveDestination {
  /// A one-shot export has no review card. An unreadable replacement is
  /// exceptional and must not be reported only by a disappearing toast.
  @MainActor @discardableResult static func offerRecovery(_ error: any Error) -> Bool {
    guard let failure = error as? Failure, let url = failure.recoveryURL else { return false }
    let alert = NSAlert()
    alert.messageText = "保存时文件发生了变化"
    alert.informativeText = failure.localizedDescription
    alert.addButton(withTitle: "在访达显示保留的文件")
    alert.addButton(withTitle: "关闭")
    alert.window.level = .modalPanel
    if alert.runModal() == .alertFirstButtonReturn {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    return true
  }
}
