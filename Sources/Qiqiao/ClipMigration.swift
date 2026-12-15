import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor @Observable final class ClipMigration {
  private(set) var active = false
  private(set) var exporting = false
  private(set) var busy = false
  private(set) var applied = false
  var password = ""
  var confirmation = ""
  var boardID: UUID?
  private(set) var message = ""
  private(set) var fileName = ""
  private(set) var importNote = ""
  private(set) var archive: ClipArchive?
  private(set) var preview: ClipMerge?
  private var selected: [ClipAttachment] = []
  private var pending: [ClipAttachment] = []
  private(set) var restoredFolder: URL?
  var restoreCount: Int { pending.count }
  var attachmentCount: Int { selected.count }
  var attachmentBytes: Int { selected.reduce(0) { $0 + $1.bytes.count } }
  private var source: Data?
  private var previous: History?
  private var generation: Int?
  private var scope: UUID?
  private var saved = false
  private var session = UUID()
  var canUndo: Bool { previous != nil }
  private static let type = UTType(filenameExtension: "qqclip") ?? .data

  func begin(exporting: Bool, boardID: UUID? = nil) {
    guard !busy else { return }
    reset()
    self.exporting = exporting
    self.boardID = boardID
    active = true
  }

  func reset() {
    session = UUID()
    active = false
    applied = false
    password = ""
    confirmation = ""
    selected = []
    pending = []
    restoredFolder = nil
    source = nil
    archive = nil
    preview = nil
    previous = nil
    boardID = nil
    scope = nil
    generation = nil
    message = ""
    fileName = ""
    importNote = ""
  }

  func chooseDatabase() {
    guard active, !busy, !exporting else { return }
    let panel = NSOpenPanel()
    panel.message = "选择剪贴板数据库的独立 SQLite 副本。请先退出来源应用，勿选择正在写入的数据库。只读预览，确认后才合并。"
    panel.resolvesAliases = false
    guard panel.runModal() == .OK, let url = panel.url, active, !busy else { return }
    begin(exporting: false)
    perform({ try ClipboardDatabaseImport.read(url) }) { result in
      self.fileName = url.lastPathComponent
      self.importNote = result.pinboardsOnly
        ? "仅导入收藏板，共 \(result.archive.entries.count) 条，跳过 \(result.skipped) 条。"
        : "可读取 \(result.archive.entries.count) 条，跳过 \(result.skipped) 条，跨组记录取首组。"
      self.archive = result.archive
    }
  }

  func choose() {
    guard active, !busy, !exporting else { return }
    busy = true
    let token = session
    let picker = NSOpenPanel()
    picker.allowedContentTypes = [Self.type]
    picker.resolvesAliases = false
    picker.message = "选择七巧导出的 .qqclip 文件。预览不会改变现有历史。"
    guard picker.runModal() == .OK, let url = picker.url, session == token else {
      busy = false
      return
    }
    busy = false
    read(url)
  }

  func read(_ url: URL) {
    guard active, !busy, !exporting else { return }
    begin(exporting: false)
    perform({ try ClipArchiveFile.read(url) }) { bytes in
      self.source = bytes
      self.fileName = url.lastPathComponent
    }
  }

  func unlock() {
    guard active, !busy, !exporting, let source else { return }
    let secret = password
    password = ""
    perform({ try ClipArchiveCipher.open(source, password: secret) }) { value in
      self.source = nil
      self.archive = value
    }
  }

  func plan(_ model: Model) {
    guard active, !busy, !applied, let archive else { return }
    pending = []
    preview = nil
    generation = model.historyGeneration
    saved = model.historyStorage.enabled
    scope = boardID
    let current = model.history
    let id = boardID
    perform({
      let value = try ClipMerge(archive, into: current, boardID: id)
      return (value, archive.assets(for: Array(value.result.entries.suffix(value.added))))
    }) { value, attachments in
      self.pending = attachments
      guard self.isCurrent(model) else {
        self.invalidate()
        return
      }
      self.preview = value
      if value.added == 0 && value.newBoards == 0 { self.message = "没有可新增的记录或收藏板" }
    }
  }

  private func isCurrent(_ model: Model) -> Bool {
    generation == model.historyGeneration && saved == model.historyStorage.enabled
      && scope == boardID
  }

  func checkRevision(_ model: Model) {
    guard active, !busy, !exporting, preview != nil, !isCurrent(model) else { return }
    invalidate()
  }

  private func invalidate() {
    pending = []
    preview = nil
    previous = nil
    message = applied ? "历史已变化，已保留最新记录，无法撤销" : "历史或保存设置已变化，请重新预览"
  }

  func apply(_ model: Model) {
    guard active, !busy, !applied, let preview, preview.added > 0 || preview.newBoards > 0 else {
      return
    }
    guard isCurrent(model) else {
      invalidate()
      return
    }
    if pending.isEmpty {
      commit(preview.result, model: model, undo: false)
      return
    }
    let picker = NSOpenPanel()
    picker.canChooseDirectories = true
    picker.canChooseFiles = false
    picker.canCreateDirectories = true
    picker.resolvesAliases = false
    picker.prompt = "恢复并合并"
    picker.message = "将在此处新建文件夹，写出 \(pending.count) 个未加密附件。撤销合并会保留文件。"
    let token = session
    busy = true
    let choice = picker.runModal()
    busy = false
    guard token == session, choice == .OK, let parent = picker.url else { return }
    restore(model, to: parent)
  }

  func restore(_ model: Model, to parent: URL) {
    guard active, !busy, !applied, !exporting, let preview, !pending.isEmpty else { return }
    guard isCurrent(model) else {
      invalidate()
      return
    }
    let assets = pending
    let count = model.history.entries.count
    let token = session
    busy = true
    message = "正在核对并恢复附件…"
    Task {
      let result = await Task.detached(priority: .userInitiated) {
        Result {
          let restore = try ClipAttachmentRestore(assets, parent: parent)
          let history = try preview.result.relinkingImportedFiles(
            restore.destinations, after: count)
          try restore.publish()
          return (history, restore.folder)
        }
      }.value
      busy = false
      guard token == session else {
        if case .success = result { model.say("附件已恢复，历史未合并") }
        return
      }
      do {
        let (history, folder) = try result.get()
        restoredFolder = folder
        commit(history, model: model, undo: false)
      } catch {
        message = (error as? LocalizedError)?.errorDescription ?? "无法恢复附件，请重新选择本机文件夹"
      }
    }
  }

  func reveal() {
    if let restoredFolder { NSWorkspace.shared.activateFileViewerSelecting([restoredFolder]) }
  }

  func undo(_ model: Model) {
    guard active, !busy, applied, let previous else { return }
    commit(previous, model: model, undo: true)
  }

  private func commit(_ next: History, model: Model, undo: Bool) {
    let now = Date()
    guard isCurrent(model), !next.entries.contains(where: { $0.expired(at: now) }) else {
      invalidate()
      return
    }
    let before = model.history
    let token = session
    busy = true
    message = undo ? "正在撤销…" : "正在核对并保存…"
    Task {
      defer { busy = false }
      guard token == session else { return }
      guard isCurrent(model) else {
        invalidate()
        return
      }
      let success = await model.historyStorage.installHistory(next, model: model)
      guard token == session else {
        model.say(success ? (undo ? "已撤销合并" : "剪贴板合并完成") : "历史未能合并，请检查保存设置")
        return
      }
      guard success else {
        message = "未能更改历史，请检查本机保存状态后重试"
        if !isCurrent(model) { invalidate() }
        return
      }
      previous = undo ? nil : before
      generation = model.historyGeneration
      applied = true
      archive = nil
      pending = []
      if undo { preview = nil }
      message = undo ? "已恢复合并前的历史" : saved ? "已合并，并在提交前核对了加密记录" : "已合并到本次会话，退出七巧即清空"
    }
  }

  func referenceCount(_ model: Model) -> Int {
    let now = Date()
    return model.history.entries.reduce(0) { count, clip in
      guard boardID == nil || clip.boardID == boardID, !clip.expired(at: now) else { return count }
      return count + clip.parts.count { $0[NSPasteboard.PasteboardType.fileURL.rawValue] != nil }
    }
  }

  func clearFiles() {
    selected = []
    message = ""
  }

  func pickFiles(_ model: Model) {
    guard active, exporting, !busy, !applied else { return }
    let picker = NSOpenPanel()
    picker.resolvesAliases = false
    picker.allowsMultipleSelection = true
    picker.prompt = "加入备份"
    picker.message = "请选择历史中引用的本机文件。将保存此刻的副本，最多 256 个，合计 16 MiB。"
    let token = session
    busy = true
    let choice = picker.runModal()
    busy = false
    guard token == session, choice == .OK else { return }
    capture(model, urls: picker.urls)
  }

  func capture(_ model: Model, urls: [URL]) {
    guard active, exporting, !busy, !applied, !urls.isEmpty else { return }
    let id = boardID
    let history = model.history
    let old = selected
    let revision = model.historyGeneration
    perform({
      var value = try ClipArchive.snapshot(history, boardID: id)
      let added = try ClipAttachmentCapture.capture(value, selected: urls)
      let replaced = Set(added.map(\.reference))
      let items = old.filter { !replaced.contains($0.reference) } + added
      value.attachments = items
      try value.validate()
      return items
    }) { items in
      guard revision == model.historyGeneration, id == self.boardID else {
        self.message = "历史已变化，请重新选择附件"
        return
      }
      self.selected = items
      self.generation = revision
      self.scope = id
    }
  }

  func save(_ model: Model) {
    guard active, !busy, exporting, !applied else { return }
    guard password.utf8.elementsEqual(confirmation.utf8) else {
      message = "两次输入的密码不一致"
      return
    }
    let token = session
    let picker = NSSavePanel()
    picker.nameFieldStringValue = "七巧剪贴板.qqclip"
    picker.allowedContentTypes = [Self.type]
    picker.message = "请使用新文件名。备份含历史内容和文件路径，请妥善保管。"
    busy = true
    guard picker.runModal() == .OK, let url = picker.url, session == token else {
      busy = false
      return
    }
    busy = false
    export(model, to: url)
  }

  func export(_ model: Model, to url: URL) {
    guard active, exporting, !busy, !applied, password.utf8.elementsEqual(confirmation.utf8) else {
      return
    }
    let attachments = selected
    guard attachments.isEmpty || (scope == boardID && generation == model.historyGeneration) else {
      clearFiles()
      message = "历史已变化，附件选择已清除，请重新选择后导出"
      return
    }
    let id = boardID
    let history = model.history
    let secret = password
    password = ""
    confirmation = ""
    perform({
      var value = try ClipArchive.snapshot(history, boardID: id)
      value.attachments = attachments.isEmpty ? nil : attachments
      let data = try ClipArchiveCipher.seal(value, password: secret)
      try ClipArchiveFile.write(data, to: url)
      return (value.entries.count, value.boards.count, value.fileCount)
    }) { counts in
      self.applied = true
      self.message =
        "已加密导出 \(counts.0) 条记录和 \(counts.1) 个收藏板，含 \(counts.2) 个文件引用"
        + (attachments.isEmpty ? "，不含外部原件" : "，附 \(attachments.count) 个文件副本")
      self.selected = []
    }
  }

  private func perform<T: Sendable>(
    _ operation: @Sendable @escaping () throws -> T,
    success: @escaping @MainActor (T) -> Void
  ) {
    let token = session
    busy = true
    message = ""
    Task {
      defer { busy = false }
      let result = await Task.detached(priority: .userInitiated) { Result { try operation() } }
        .value
      guard session == token else { return }
      do { success(try result.get()) } catch {
        message = (error as? LocalizedError)?.errorDescription ?? "文件处理失败，请检查后重试"
      }
    }
  }

  #if PREVIEW_FIXTURES
    func sample(_ model: Model, importing: Bool, withFiles: Bool = false) throws {
      begin(exporting: !importing)
      var value = try ClipArchive.snapshot(model.history, boardID: nil)
      if withFiles {
        let ref = Data("file:///example/notes.txt".utf8)
        let item = Clip(
          parts: [[NSPasteboard.PasteboardType.fileURL.rawValue: ref]],
          title: "notes.txt", source: "访达", size: ref.count)
        let files = [ClipAttachment(reference: ref, bytes: Data(repeating: 65, count: 4096))]
        value = ClipArchive(
          entries: value.entries + [item], boards: value.boards, attachments: files)
        if importing {
          pending = files
        } else {
          model.history.entries.append(item)
          selected = files
        }
      }
      if importing {
        fileName = "七巧剪贴板.qqclip"
        archive = value
        preview = try ClipMerge(value, into: History())
      }
    }
  #endif
}
