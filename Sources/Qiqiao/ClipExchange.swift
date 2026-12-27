import SwiftUI

// A folder is one shared stream. Only publish additions to the explicitly selected board.
// Immutable batches let simultaneous writers coexist without a central lock.
struct ClipExchangePass: Sendable {
  var directory: ShelfRelocation.Directory?
  var seen = Set<String>()
  var known = Set<UUID>()
  var sent = 0
  var received = 0
  var skipped = 0

  enum Failure: String, LocalizedError {
    case board = "收藏板已变化，请重新选择"
    case invalid = "共享包不符合单组格式，未导入"
    case large = "单条记录过大或共享目录超过容量，请另选收藏板或目录"
    var errorDescription: String? { rawValue }
  }

  static func shareable(_ clip: Clip) -> Bool {
    !clip.parts.contains { part in
      part[NSPasteboard.PasteboardType.fileURL.rawValue] != nil ||
        part[NSPasteboard.PasteboardType.URL.rawValue].map {
          String(decoding: $0.prefix(5), as: UTF8.self).lowercased() == "file:"
        } == true
    }
  }

  @concurrent func exchange(folder: URL, secret: String, board: ClipBoard, history: History)
    async throws -> (Self, History?) {
    guard history.boards.contains(board), secret.count >= 12 else { throw Failure.board }
    var state = self
    let current = try ShelfRelocation.Directory(folder)
    guard directory == nil || directory == current else { throw Failure.invalid }
    state.directory = current
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      .filter { $0.hasPrefix("QQBoard-") && $0.hasSuffix(".qqclip") }.sorted()
    guard names.count < 4096 else { throw Failure.large }
    var merged = history
    var changed = false
    for name in names where !state.seen.contains(name) {
      try Task.checkCancellation()
      let file = folder.appendingPathComponent(name)
      let bytes = try ClipArchiveFile.readAttachment(file, limit: 16 * 1024 * 1024)
      let incoming = try ClipArchiveCipher.open(bytes, password: secret)
      guard incoming.boards.count == 1, incoming.attachments == nil,
        incoming.entries.allSatisfy({ $0.boardID == incoming.boards.first?.id && Self.shareable($0) })
      else { throw Failure.invalid }
      let mapped = incoming.entries.map { item in
        var copy = item
        copy.boardID = board.id
        return copy
      }
      let merge = try ClipMerge(ClipArchive(entries: mapped, boards: [board]), into: merged)
      merged = merge.result
      state.received += merge.added
      state.skipped += merge.conflicts
      state.known.formUnion(mapped.map(\.id))
      state.seen.insert(name)
      changed = changed || merge.added > 0
    }
    // Apply imports before publishing. Never publish an incoming record under another device's ID.
    if changed { return (state, merged) }
    var batch = [Clip]()
    var bytes = 0
    func publish() throws {
      guard !batch.isEmpty else { return }
      try Task.checkCancellation()
      let payload = try ClipArchiveCipher.seal(.init(entries: batch, boards: [board]), password: secret)
      guard payload.count <= 16 * 1024 * 1024 else { throw Failure.large }
      let name = "QQBoard-" + UUID().uuidString + ".qqclip"
      try Task.checkCancellation()
      guard try ShelfRelocation.Directory(folder) == current else { throw Failure.invalid }
      try ClipArchiveFile.write(payload, to: folder.appendingPathComponent(name))
      state.seen.insert(name)
      state.sent += batch.count
      batch.removeAll()
      bytes = 0
    }
    for item in history.entries where item.boardID == board.id && state.known.insert(item.id).inserted {
      guard Self.shareable(item) else { state.skipped += 1; continue }
      guard item.size <= 8 * 1024 * 1024 else { throw Failure.large }
      if bytes + item.size > 8 * 1024 * 1024 || batch.count == 256 { try publish() }
      batch.append(item)
      bytes += item.size
    }
    try publish()
    return (state, nil)
  }
}

@MainActor @Observable final class ClipExchange {
  private(set) var running: ClipBoard?
  private(set) var status = ""
  @ObservationIgnored private var job: Task<Void, Never>?

  func stop() {
    guard running != nil else { return }
    job?.cancel()
    job = nil
    running = nil
    status = "已停止，已共享的副本仍保留"
  }

  func start(model: Model, folder: URL, secret: String, board: ClipBoard) {
    guard running == nil, model.history.boards.contains(board), secret.count >= 12,
      secret.utf8.count <= 1024, secret.contains(where: { !$0.isWhitespace }) else { return }
    running = board
    status = "正在检查共享目录"
    job = Task { [weak model, weak self] in
      let scoped = folder.startAccessingSecurityScopedResource()
      defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
      var pass = ClipExchangePass()
      do {
        while !Task.isCancelled, let self, let model {
          guard model.history.boards.contains(board), !model.historyStorage.locked,
            !model.historyStorage.restoring, !model.clipMigration.active else { throw ClipExchangePass.Failure.board }
          let generation = model.historyGeneration
          let (next, updated) = try await pass.exchange(folder: folder, secret: secret, board: board, history: model.history)
          try Task.checkCancellation()
          if let updated {
            guard generation == model.historyGeneration, !model.historyStorage.locked,
              !model.historyStorage.restoring, !model.clipMigration.active else { throw ClipExchangePass.Failure.board }
            model.history = updated
          }
          pass = next
          status = "本次写入 \(pass.sent) 条，接收 \(pass.received) 条，跳过 \(pass.skipped) 条"
          if updated == nil { try await Task.sleep(for: .seconds(30)) }
        }
      } catch {
        guard !Task.isCancelled else { return }
        self?.running = nil
        self?.status = "同步已停止。" + error.localizedDescription
      }
    }
  }
}

struct ClipExchangeView: View {
  let session: PickerSession
  @State private var folder: URL?
  @State private var secret = ""
  @State private var repeatSecret = ""
  @State private var selected: UUID?

  var body: some View {
    let model = session.model
    let sync = model.clipExchange
    let boards = model.history.boards
    let board = boards.first { $0.id == selected }
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Label("跨设备与团队共享", systemImage: "person.2").font(.title2.bold())
        Spacer()
        Button("返回") { session.work = nil }
      }
      if let running = sync.running {
        Text("正在同步「" + running.name + "」").font(.headline)
        Button("停止同步") { sync.stop() }
      } else {
        Picker("共享收藏板", selection: $selected) {
          Text("选择一个收藏板").tag(UUID?.none)
          ForEach(boards) { Text($0.name).tag(Optional($0.id)) }
        }
        if boards.isEmpty { Text("请先返回历史，新建收藏板") }
        HStack {
          Button("选择专用同步文件夹…") {
            let picker = NSOpenPanel()
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.canCreateDirectories = true
            picker.message = "每个收藏板使用独立文件夹。可选已下载的 iCloud 云盘或团队同步目录。"
            if picker.runModal() == .OK { folder = picker.url }
          }
          Text(folder?.path ?? "尚未选择").lineLimit(2).truncationMode(.middle)
        }
        SecureField("共享口令，至少 12 个字符", text: $secret)
        SecureField("再次输入共享口令", text: $repeatSecret)
        Text("将加密保存本组已有和新增的内容、名称、来源和时间，不含文件。其他 Mac 需选择同一文件夹并输入相同口令。")
        Button("同步收藏板") {
          guard let folder, let board, session.canOrganize else { return }
          sync.start(model: model, folder: folder, secret: secret, board: board)
          secret = ""
          repeatSecret = ""
        }.disabled(board == nil || folder == nil || !session.canOrganize || secret.count < 12 ||
          secret.utf8.count > 1024 || !secret.contains(where: { !$0.isWhitespace }) || !secret.utf8.elementsEqual(repeatSecret.utf8))
          .buttonStyle(ClayButton(primary: true))
      }
      Text(sync.status).foregroundStyle(Color.clayDetail)
      Text("每 30 秒检查一次。关闭面板后继续，息屏、休眠、切换用户或退出停止。删除、改名和移组不传播，重新加入会再次合并目录内的内容。口令仅本次有效。")
        .font(.callout).foregroundStyle(Color.clayCaption)
    }.padding().frame(maxWidth: .infinity).onAppear { selected = session.filter.boardID }
  }
}
