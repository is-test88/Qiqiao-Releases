import AppKit
import Observation
import Quartz
import UniformTypeIdentifiers

extension Model {
  @discardableResult
  func runShelfAction(
    _ action: ShelfAction, urls: [URL], outputID: UUID? = nil, pageID: UUID? = nil,
    feedback: @escaping @MainActor (String) -> Void
  ) -> Bool {
    guard acceptsShelfFiles else {
      feedback(ShelfIntakeError.busy.rawValue)
      return false
    }
    // A Finder drop can come from any open shelf, regardless of selection.
    // Resolve its lease before creating the batch or starting a chooser.
    let accesses = deck.snapshot.accesses
    let files = urls.map { ActionBatch.source($0, in: accesses) }
    if let pageID {
      guard let page = deck.pages.first(where: { $0.id == pageID }),
        Set(page.shelf.chosen([])).isSuperset(of: files)
      else {
        feedback(ShelfDeck.Failure.selection.rawValue)
        return false
      }
    }
    return shelfActionRunner.run(
      action, urls: files, existing: accesses, outputID: outputID,
      copied: { [weak self] in self?.markCopy(version: $0) }, feedback: feedback)
  }
}

// The source may be a drag, a selection, or a shelf which closes while the picker is open.
// Keep only the requested files and their grants, never the live selection or the whole deck.
struct ShelfFileIdentity: Equatable, Sendable {
  let device: dev_t
  let inode: ino_t
  let birth: Int
  let nanos: Int

  init?(_ url: URL) {
    var info = stat()
    guard stat(url.path, &info) == 0,
      info.st_mode & S_IFMT == S_IFREG || info.st_mode & S_IFMT == S_IFDIR,
      FileManager.default.isReadableFile(atPath: url.path)
    else { return nil }
    device = info.st_dev
    inode = info.st_ino
    birth = info.st_birthtimespec.tv_sec
    nanos = info.st_birthtimespec.tv_nsec
  }
}

private struct ActionBatch {
  let files: [URL]
  let names: ShelfFileNames
  let scopes: [ShelfAccess]
  let identities: [ShelfFileIdentity]
  let captures: [URL: ShelfImageInput]

  static func source(_ url: URL, in existing: [URL: ShelfAccess]) -> URL {
    guard ShelfIntake.local(url), existing[url] == nil, url.query == nil, url.fragment == nil,
      url.path(percentEncoded: true).removingPercentEncoding == url.path else { return url }
    // Finder may use the physical path for the standard /var and /tmp
    // aliases. Do not resolve arbitrary user symlinks into trusted sources.
    let path = url.path
    let alternate: String
    if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
      alternate = String(path.dropFirst("/private".count))
    } else if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") {
      alternate = "/private" + path
    } else { return url }
    let candidate = URL(fileURLWithPath: alternate, isDirectory: false)
    return existing[candidate]?.owns(candidate) == true ? candidate : url
  }

  init?(_ urls: [URL], existing: [URL: ShelfAccess]) {
    guard !urls.isEmpty, urls.allSatisfy(ShelfIntake.local) else { return nil }
    for url in urls where existing[url]?.owns(url) != true {
      guard !ShelfLink.referencesPromise(url), !ShelfScratch.isTemporary(url) else { return nil }
    }
    files = urls
    names = ShelfFileNames(urls, accesses: existing)
    scopes = urls.compactMap { existing[$0] ?? existing[$0.standardizedFileURL] ?? ShelfAccess($0) }
    identities = urls.compactMap(ShelfFileIdentity.init)
    captures = urls.reduce(into: [:]) { result, url in
      result[url] = (existing[url] ?? existing[url.standardizedFileURL])?.sealedShot
    }
    guard identities.count == urls.count, scopes.allSatisfy(\.captureUnchanged) else { return nil }
  }

  var valid: Bool {
    scopes.allSatisfy(\.captureUnchanged) && zip(files, identities).allSatisfy { ShelfFileIdentity($0) == $1 }
  }

  // A temporary capture must survive closing the shelf. Publish its verified
  // PNG inline, keeping ordinary user-owned files as file references.
  @concurrent func verifiedImages() async throws -> [URL: Data] {
    var bytes = [URL: Data]()
    var remaining = 128 * 1024 * 1024
    for (url, shot) in captures {
      guard shot.url == url, (shot.byteCount ?? Int.max) <= remaining else {
        throw ShotBatchDelivery.Failure.largeCopy
      }
      let data = try shot.verifiedData(maximumBytes: remaining)
      remaining -= data.count
      bytes[url] = data
    }
    return bytes
  }
}

@MainActor @Observable final class ShelfActionRunner {
  struct Services {
    var inspectCloud: @MainActor ([URL]) async throws -> ShelfCloud.Pending = { try await ShelfCloud.inspect($0) }
    var download: @MainActor ([URL]) async throws -> Void = { try await ShelfCloud.download($0) }
    var presentCloud: @MainActor (ShelfCloudWait) -> NSPanel? = { $0.present() }
    var board: @MainActor () -> NSPasteboard = { .general }
    var reveal: @MainActor ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    var preview: (@MainActor ([URL]) -> Void)?
    var choose: (@MainActor (ShelfAction) async -> URL?)?
    var chooseCopy: (@MainActor () async -> (url: URL, remember: Bool)?)?
  }

  struct Shortcut {
    let id = UUID()
    let name: String
    let path: String
  }

  private struct Output {
    let shortcut: Shortcut
    let url: URL
    let grant: ShelfAccess?
    let identity: ShelfFileIdentity

    init?(_ url: URL, grant: ShelfAccess?) {
      guard ShelfIntake.local(url), !ShelfScratch.isTemporary(url), !ShelfLink.referencesPromise(url),
        (try? ShelfRelocation.Directory(url)) != nil, let identity = ShelfFileIdentity(url)
      else { return nil }
      self.url = url
      self.grant = grant
      self.identity = identity
      shortcut = Shortcut(name: url.lastPathComponent, path: url.path)
    }
  }

  private var output: Output?
  private var session = UUID()
  var shortcut: Shortcut? { output?.shortcut }

  func forgetOutput(_ id: UUID) {
    guard let shortcut, shortcut.id == id else { return }
    output = nil
    session = UUID()
  }

  var services = Services()
  private var task: Task<Void, Never>?
  private var picker: NSSavePanel?
  private var preview: ActionPreview?
  var busy: Bool { task != nil }
  private(set) var writing = false
  private(set) var lastResult = ""

  private var checkingCloud = false

  func cancelCloudWait() {
    if checkingCloud { task?.cancel() }
  }

  private func prepareCloud(_ batch: ActionBatch, services: Services) async throws {
    defer { checkingCloud = false }
    let pending = try await services.inspectCloud(batch.files)
    try Task.checkCancellation()
    guard batch.valid else { throw ShelfRelocation.Failure.changed }
    guard pending.count > 0 else { return }
    let wait = ShelfCloudWait(pending, total: batch.files.count) { [weak self] in self?.cancelCloudWait() }
    let panel = services.presentCloud(wait)
    defer { panel?.close() }
    let deadline = ContinuousClock.now + .seconds(300)
    var started = false
    while wait.pending.count > 0 {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw CocoaError(.fileReadUnknown) }
      if wait.requested && !started {
        guard batch.valid else { throw ShelfRelocation.Failure.changed }
        started = true
        try await services.download(wait.pending.iCloud)
      } else {
        try await Task.sleep(for: .milliseconds(500))
      }
      try Task.checkCancellation()
      wait.pending = try await services.inspectCloud(batch.files)
      try Task.checkCancellation()
      guard batch.valid else { throw ShelfRelocation.Failure.changed }
    }
  }

  func suspend() {
    // A confirmed copy can finish, but cannot restore a grant after sleep.
    session = UUID()
    if let shortcut { forgetOutput(shortcut.id) }
    // An open chooser may be dismissed, but a confirmed multi-file copy must finish.
    if !writing { stop() }
    else { preview?.close(); preview = nil }
  }

  func wait() async { await task?.value }

  func stop() {
    if let shortcut { forgetOutput(shortcut.id) }
    task?.cancel()
    picker?.cancel(nil)
    preview?.close()
    preview = nil
  }

  @discardableResult fileprivate func run(
    _ action: ShelfAction, urls: [URL], existing: [URL: ShelfAccess], outputID: UUID?,
    copied: @escaping @MainActor (Int) -> Void,
    feedback: @escaping @MainActor (String) -> Void
  ) -> Bool {
    guard !busy else {
      feedback("请先完成当前文件操作")
      return false
    }
    guard outputID == nil || (action == .duplicate && outputID == shortcut?.id) else {
      feedback("快速复制位置已变化，请重新选择")
      return false
    }
    guard let batch = ActionBatch(urls, existing: existing) else {
      feedback("文件已移动或无法读取，请重新选择")
      return false
    }
    if action == .copy || action == .paths {
      if action == .copy, !batch.captures.isEmpty {
        let board = services.board(), original = board.changeCount
        task = Task {
          defer { task = nil }
          do {
            let images = try await batch.verifiedImages()
            let writers = try urls.map { url -> any NSPasteboardWriting in
              guard let png = images[url] else { return url as NSURL }
              let item = NSPasteboardItem()
              guard Clip.put(png, as: .png, on: item) else { throw CocoaError(.fileWriteUnknown) }
              return item
            }
            try Task.checkCancellation()
            guard batch.valid else { throw ShelfRelocation.Failure.changed }
            guard board.changeCount == original else { return feedback("剪贴板已有新内容，未覆盖") }
            let version = board.clearContents()
            guard board.writeObjects(writers), board.changeCount == version else {
              return feedback("复制失败或剪贴板已变化")
            }
            copied(version)
            feedback("已复制 \(urls.count) 项，临时截图按原尺寸 PNG 交付")
          } catch ShotBatchDelivery.Failure.largeCopy {
            feedback(ShotBatchDelivery.Failure.largeCopy.localizedDescription)
          } catch {
            if !Task.isCancelled { feedback("截图已变化或无法读取，请重新选择") }
          }
        }
        return true
      }
      defer { withExtendedLifetime(batch) {} }
      if action == .paths && ShelfCopy.requiresSaveBeforePath(urls, accesses: existing) {
        feedback("包含临时或架内副本，请先用「复制到…」保存到磁盘后再复制长期路径")
        return false
      }
      do {
        let version = try ShelfCopy.write(urls, paths: action == .paths, to: services.board())
        copied(version)
        feedback(action == .paths ? "已复制 \(urls.count) 个路径" : "已复制 \(urls.count) 项")
        return true
      } catch {
        feedback("复制失败或剪贴板已变化")
        return false
      }
    }

    let report: @MainActor (String) -> Void = { [weak self] text in
      if action == .duplicate || action == .zip { self?.lastResult = text }
      feedback(text)
    }
    // Return to AppKit before opening any UI from a drop callback.
    let started = session
    checkingCloud = action == .duplicate || action == .zip
    task = Task { [services, notify = feedback, feedback = report] in
      defer {
        withExtendedLifetime(batch) {}
        checkingCloud = false
        task = nil
      }
      guard !Task.isCancelled else { return }
      guard batch.valid else { return feedback("文件已变化，请重新选择") }
      switch action {
      case .reveal:
        services.reveal(urls)
        feedback("已请求访达显示 \(urls.count) 项")
      case .preview:
        if let show = services.preview {
          show(urls)
        } else {
          guard let next = ActionPreview(batch) else { return feedback("无法打开快速查看") }
          preview?.close()
          preview = next
          NSApp.activate()
          next.makeKeyAndOrderFront(nil)
        }
        feedback("快速查看 \(urls.count) 项")
      case .duplicate, .zip:
        do {
          try await prepareCloud(batch, services: services)
          try Task.checkCancellation()
        } catch is CancellationError {
          return feedback("已取消等待，未写入目标位置")
        } catch ShelfRelocation.Failure.changed {
          return feedback("文件已变化，请重新选择")
        } catch {
          return feedback("文件尚未就绪，请在访达确认下载后重试")
        }
        let selection: (url: URL, remember: Bool)?
        var pinned: Output?
        if let outputID {
          guard let output, output.shortcut.id == outputID,
            (try? ShelfRelocation.Directory(output.url)) != nil,
            ShelfFileIdentity(output.url) == output.identity
          else {
            forgetOutput(outputID)
            return feedback("快速复制位置已变化，请用「复制到…」重新选择")
          }
          pinned = output
          selection = (output.url, false)
        } else if action == .duplicate, let choose = services.chooseCopy {
          selection = await choose()
        } else if let choose = services.choose {
          selection = (await choose(action)).map { ($0, false) }
        } else {
          selection = await chooseDestination(action, count: urls.count)
        }
        guard !Task.isCancelled else { return }
        guard let (target, remember) = selection else { return feedback("已取消") }
        guard ShelfIntake.local(target) else { return feedback("目标位置不可用，请重新选择") }
        defer { writing = false }
        do {
          // Bind the selection before checking sources again or yielding to the
          // file worker. Even an unremembered folder needs a pinned descriptor.
          var proposed: Output?
          if action == .zip {
            let output = try ShelfFiles.archiveDestination(target)
            writing = true
            guard batch.valid else { throw ShelfRelocation.Failure.changed }
            try await ShelfFiles.archive(urls, to: output, expecting: batch.identities,
                                         captures: batch.captures)
          } else {
            let folder = try ShelfImageDestination(target)
            writing = true
            guard batch.valid else { throw ShelfRelocation.Failure.changed }
            if remember { proposed = Output(target, grant: folder.access) }
            _ = try await ShelfFiles.copy(urls, to: folder, expecting: batch.identities,
              destination: (pinned ?? proposed)?.identity, captures: batch.captures)
            guard folder.isCurrent else {
              throw ShelfFiles.Interrupted(completed: urls.count, total: urls.count)
            }
          }
          if !Task.isCancelled, started == session, remember {
            guard let proposed else { return feedback("复制已完成，无法保留此位置") }
            output = proposed
          }
          if started == session, let location = pinned ?? proposed {
            lastResult = "已复制 \(urls.count) 项到文件夹"
            return notify("已复制 \(urls.count) 项到「\(location.shortcut.name)」")
          }
          feedback(action == .zip ? "已生成 ZIP" : "已复制 \(urls.count) 项到文件夹")
        } catch is CancellationError {
          feedback("已取消，未写入目标位置")
        } catch let error as ShelfFiles.Interrupted {
          if let outputID, let pinned, ShelfFileIdentity(pinned.url) != pinned.identity { forgetOutput(outputID) }
          if action == .zip {
            feedback(error.cancelled ? "已取消，未生成 ZIP" : "打包中断，未生成 ZIP。请检查文件和可用空间")
          } else {
            feedback(error.message)
          }
        } catch is ShelfFiles.VerificationFailed {
          feedback("已保留原副本，但目标文件校验未通过，请更换磁盘或重试")
        } catch ShelfRelocation.Failure.changed, ShelfImages.Failure.changed, ShelfImages.Failure.sourceChanged,
                ShotSaveDestination.Failure.changed {
          if let outputID { forgetOutput(outputID) }
          feedback("文件或目标位置已变化，请重新选择")
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
          feedback("存在重名或位置冲突，请换个位置或名称")
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
          feedback("目标磁盘空间不足，已保留暂存架副本，请清理空间后重试")
        } catch let error as POSIXError where error.code == .ENOSPC {
          feedback("目标磁盘空间不足，已保留暂存架副本，请清理空间后重试")
        } catch {
          if !Task.isCancelled { feedback("未全部完成，请检查目标目录与权限") }
        }
      case .copy, .paths: break
      }
    }
    return true
  }

  private func chooseDestination(_ action: ShelfAction, count: Int) async -> (url: URL, remember: Bool)? {
    let panel: NSSavePanel
    let remember = NSButton(
      checkboxWithTitle: "加入「操作」菜单，休眠或退出后忘记", target: nil, action: nil)
    if action == .zip {
      panel = NSSavePanel()
      panel.allowedContentTypes = [.zip]
      panel.nameFieldStringValue = "七巧暂存.zip"
    } else {
      let folder = NSOpenPanel()
      folder.canChooseFiles = false
      folder.canChooseDirectories = true
      folder.canCreateDirectories = true
      folder.prompt = "复制到此处"
      remember.state = .off
      remember.sizeToFit()
      folder.accessoryView = remember
      folder.isAccessoryViewDisclosed = true
      panel = folder
    }
    panel.message = (action == .zip ? "打包" : "复制") + " \(count) 项，不覆盖已有文件"
    picker = panel
    defer { picker = nil }
    panel.level = .floating
    NSApp.activate()
    let response = await panel.begin()
    guard response == .OK, let url = panel.url else { return nil }
    return (url, action == .duplicate && remember.state == .on)
  }
}

// Embedded Quick Look avoids taking over the shelf browser's shared preview panel.
@MainActor private final class ActionPreview: NSPanel {
  private var batch: ActionBatch?
  private let viewer: QLPreviewView
  private var index = 0

  init?(_ files: ActionBatch) {
    let bounds = CGRect(x: 0, y: 0, width: 640, height: 440)
    guard let view = QLPreviewView(frame: bounds, style: .normal) else { return nil }
    viewer = view
    batch = files
    super.init(
      contentRect: bounds, styleMask: [.titled, .closable, .resizable],
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    contentView = view
    level = .floating
    if files.files.count > 1 {
      let buttons = NSSegmentedControl(
        labels: ["上一项", "下一项"], trackingMode: .momentary,
        target: self, action: #selector(step(_:)))
      let accessory = NSTitlebarAccessoryViewController()
      accessory.layoutAttribute = .right
      accessory.view = buttons
      addTitlebarAccessoryViewController(accessory)
    }
    showItem(0)
    center()
  }

  @objc private func step(_ sender: NSSegmentedControl) {
    showItem(sender.selectedSegment == 0 ? -1 : 1)
  }

  private func showItem(_ delta: Int) {
    guard let batch else { return }
    let files = batch.files
    index = (index + files.count + delta) % files.count
    let name = batch.names.title(files[index])
    title = files.count == 1 ? name : "\(name)（第 \(index + 1) 项，共 \(files.count) 项）"
    viewer.previewItem = PreviewItem(url: files[index], title: name)
  }

  private final class PreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?
    init(url: URL, title: String) {
      previewItemURL = url
      previewItemTitle = title
    }
  }

  override func cancelOperation(_ sender: Any?) { close() }
  override func close() {
    guard batch != nil else { return }
    viewer.previewItem = nil
    super.close()
    batch = nil
  }
}

extension ShelfActionRunner {
  // Share the existing operation lock and quit barrier. Never cancel an in-flight rename.
  func relocate(_ source: URL, on page: UUID, model: Model, moving: Bool,
                dialogs: ShelfMoveDialogs = .init(), selected: @escaping @MainActor (URL) -> Void) {
    guard !busy, model.acceptsShelfFiles, !model.shelfStorage.locked, page == model.deck.selected,
      model.shelf.chosen([]).contains(source), model.shelf.accesses[source]?.owns(source) != true
    else { model.say("请先完成当前操作，再重新选择原文件"); return }
    let revision = model.deck.fileRevision
    let originalAccess = model.shelf.accesses[source]
    task = Task {
      defer { withExtendedLifetime(originalAccess) {}; task = nil; writing = false }
      do {
        let frozen = try await Task.detached(priority: .userInitiated) {
          try ShelfMovePlan.freeze(source)
        }.value
        @MainActor func current() -> Bool {
          !Task.isCancelled && model.acceptsShelfFiles && !model.shelfStorage.locked
            && model.deck.selected == page && revision == model.deck.fileRevision
        }
        guard current() else { throw ShelfMovePlan.Failure.changed }
        let parent = source.deletingLastPathComponent()
        let folder: URL
        if moving {
          guard let picked = dialogs.folder(source) else { return }
          folder = picked
        } else { folder = parent }
        let destinationGrant = moving ? ShelfAccess(folder) : nil
        defer { withExtendedLifetime(destinationGrant) {} }
        guard current() else { throw ShelfMovePlan.Failure.changed }
        let pickedID = moving ? try ShelfRelocation.Directory(folder) : nil
        var parentGrant: ShelfAccess?
        if AppEnvironment.sandboxed && !FileManager.default.isWritableFile(atPath: parent.path) {
          guard let authorized = dialogs.authorize(parent) else { return }
          guard authorized.standardizedFileURL.path == parent.standardizedFileURL.path else {
            throw ShelfMovePlan.Failure.permission
          }
          parentGrant = ShelfAccess(authorized)
        }
        defer { withExtendedLifetime(parentGrant) {} }
        guard current() else { throw ShelfMovePlan.Failure.changed }
        let folderID = try pickedID ?? ShelfRelocation.Directory(folder)
        guard let name = dialogs.confirm(source, folder, moving) else { return }
        let destination = try ShelfMovePlan.destination(folder, name: name)
        guard current(), model.deck.canRelocate(source, to: destination) else {
          throw ShelfMovePlan.Failure.changed
        }
        writing = true
        let grant = try await Task.detached(priority: .userInitiated) { () throws -> ShelfAccess? in
          try frozen.move(to: destination, directory: folderID)
          // Never retain the URL derived from a granted directory.
          guard AppEnvironment.sandboxed else { return nil }
          guard let resolved = (try? ShelfLink.make(destination))?.resolve() else { return nil }
          guard resolved.url.standardizedFileURL.path == destination.standardizedFileURL.path,
            frozen.matchesMovedFile(resolved.url)
          else { throw ShelfRelocation.Failure.committed }
          return resolved.access
        }.value
        guard frozen.matchesMovedFile(destination) else { throw ShelfRelocation.Failure.committed }
        var updated = model.deck
        updated.relocate(source, to: destination, access: grant)
        if AppEnvironment.sandboxed && grant == nil && !ShelfAccess.insideContainer(destination) {
          updated.markRelocationUncertain(destination)
          model.deck = updated
          model.say("原件已移动，但未能保留访问权限。请重新定位")
          return
        }
        model.deck = updated
        selected(destination)
        lastResult = (moving ? "原件已移至 " + folder.lastPathComponent + "/" : "原件已重命名为 ")
          + destination.lastPathComponent
        model.say(lastResult)
      } catch ShelfRelocation.Failure.committed {
        model.deck.markRelocationUncertain(source)
        model.say("已更改磁盘位置，但无法核对原件。请在访达检查，再重新定位")
      } catch {
        if !Task.isCancelled { model.say(error.localizedDescription) }
      }
    }
  }
}

extension ShelfActionRunner {
  // Keep the same cancellation, sleep and quit boundary as file operations.
  func runTextCopy(_ perform: @escaping @MainActor () async -> Void) {
    guard !busy else { return }
    task = Task {
      defer { task = nil }
      if !Task.isCancelled { await perform() }
    }
  }
}

extension ShelfActionRunner {
  // Share the quit barrier with relocation. Once approved, drain the operation
  // before releasing scopes or allowing the application to exit.
  func writeOriginals(_ work: @escaping @MainActor () async -> Void) async {
    guard !busy else { return }
    writing = true
    let operation = Task {
      defer { writing = false; task = nil }
      await work()
    }
    task = operation
    await operation.value
  }
}
