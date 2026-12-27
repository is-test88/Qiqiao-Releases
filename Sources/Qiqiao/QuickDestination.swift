import Darwin
import SwiftUI

struct QuickLocation: Codable, Sendable, Equatable {
  let name: String
  let bookmark: Data
}

enum QuickLocationFile {
  private static let storage = LocalStorage(directory: URL.applicationSupportDirectory
    .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.qiqiao.preview", isDirectory: true))
  private static let name = "quick-folder.v1"
  @concurrent static func read() async throws -> QuickLocation? {
    guard let bytes = try storage.read(name, limit: 1_048_576) else { return nil }
    return try PropertyListDecoder().decode(QuickLocation.self, from: bytes)
  }

  @concurrent static func replace(_ location: QuickLocation?) async throws {
    guard let location else {
      guard unlink(storage.directory.appendingPathComponent(name).path) == 0 || errno == ENOENT
      else { throw CocoaError(.fileWriteNoPermission) }
      return
    }
    let bytes = try PropertyListEncoder().encode(location)
    guard bytes.count <= 1_048_576 else { throw CocoaError(.fileWriteUnknown) }
    try storage.write(bytes, name: name, replace: true)
  }
}

@MainActor @Observable final class QuickDestination {
  private static let key = "capture.quick.remember.v1"
  private(set) var folder: QuickLocation?
  private(set) var remembered: Bool
  private static let reviewKey = "capture.quick.review.v1"
  private(set) var needsReview: Bool
  private(set) var busy = false

  private func requireReview() {
    needsReview = true
    if remembered { defaults.set(true, forKey: Self.reviewKey) }
  }
  private let defaults: UserDefaults
  private let read: () async throws -> QuickLocation?
  private let replace: (QuickLocation?) async throws -> Void

  init(defaults: UserDefaults = .standard,
       read: @escaping () async throws -> QuickLocation? = { try await QuickLocationFile.read() },
       replace: @escaping (QuickLocation?) async throws -> Void = { try await QuickLocationFile.replace($0) }) {
    self.defaults = defaults
    self.read = read
    self.replace = replace
    remembered = defaults.bool(forKey: Self.key)
    needsReview = defaults.bool(forKey: Self.reviewKey)
  }

  func pickDirectory() -> (URL, Bool)? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.message = "选择用于快速保存 PNG 的文件夹"
    panel.prompt = "选择文件夹"
    let remember = NSButton(checkboxWithTitle: "在本机记住此文件夹，退出后仍可快速保存", target: nil, action: nil)
    remember.state = remembered ? .on : .off
    remember.sizeToFit()
    panel.accessoryView = remember
    panel.isAccessoryViewDisclosed = true
    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    return (url, remember.state == .on)
  }

  @concurrent static func makeChoice(_ url: URL?) async throws -> QuickLocation? {
    guard let url else { return nil }
    return QuickLocation(name: url.lastPathComponent, bookmark: try QuickFolder.bookmark(url))
  }

  func load() async throws {
    try Task.checkCancellation()
    guard !busy else { throw CocoaError(.fileLocking) }
    guard remembered, folder == nil else { return }
    busy = true
    defer { busy = false }
    guard let value = try await read(), !value.bookmark.isEmpty, !value.name.isEmpty else {
      throw CocoaError(.fileReadCorruptFile)
    }
    try Task.checkCancellation()
    folder = value
  }

  func set(_ value: QuickLocation?, remember: Bool) async throws {
    try Task.checkCancellation()
    guard !busy else { throw CocoaError(.fileLocking) }
    busy = true
    defer { busy = false }
    requireReview()
    let persist = remember && value != nil
    if persist || remembered {
      // After a successful file change the preferences must match, even on late cancellation.
      try await replace(persist ? value : nil)
      defaults.set(persist, forKey: Self.key)
    }
    needsReview = false
    defaults.removeObject(forKey: Self.reviewKey)
    remembered = persist
    folder = value
  }
}

struct QuickSaveCard: View {
  let name: String?
  let remembered: Bool
  let message: String
  let choose: () -> Void
  let forget: () -> Void
  let close: () -> Void
  let save: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("快速保存").font(.headline)
        Spacer()
        Button("返回编辑", action: close).keyboardShortcut(.cancelAction)
      }
      if let name {
        HStack {
          Label(name, systemImage: "folder")
            .lineLimit(1).truncationMode(.middle).help(name)
          Spacer(minLength: 4)
          Button("更改文件夹…", action: choose).fixedSize()
          forgetButton
        }
      }
      if !message.isEmpty {
        Label(message, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        if name != nil {
          Text(remembered ? "已在本机记住此位置" : "仅本次运行使用此位置").font(.callout)
          Spacer()
          Button("保存 PNG", action: save).buttonStyle(ClayButton(primary: true))
            .keyboardShortcut(.defaultAction).fixedSize()
            .help("按文件名模板保存带标注的 PNG，重名时自动编号。下次按 ⇧⌘S 直接保存。")
        } else {
          if remembered { forgetButton }
          Spacer()
          Button("选择文件夹…", action: choose).buttonStyle(ClayButton(primary: true))
            .keyboardShortcut(.defaultAction).fixedSize()
            .help("选择保存 PNG 截图的文件夹")
        }
      }
    }.padding(20).frame(width: 420)
      .background(Color.cream, in: RoundedRectangle(cornerRadius: 20))
      .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
  }

  private var forgetButton: some View {
    Button("忘记位置", action: forget).fixedSize()
      .help("移除文件夹授权记录，保留已保存的图片")
  }
}
