import AppKit

private struct PromiseDelivery: Sendable {
  let directory: ShelfPromiseDirectory
  let task: Task<[[URL]], Error>
}

extension Model {
  var promiseDestination: String {
    guard let contentPage else { return "接收至新暂存架" }
    guard let page = deck.pages.first(where: { $0.id == contentPage }) else {
      return "目标暂存架已关闭"
    }
    return "接收至「" + page.name + "」"
  }

  // Retain only app-authored recovery instructions, never a filename, a pasteboard
  // representation or a provider's localized error. This stays in memory.
  func reportShelfIssue(_ message: String) {
    shelfIntakeIssue = message == ShelfIntakeError.archive.rawValue ? nil : message
    say(message)
  }

  func dismissShelfIssue() {
    if note == shelfIntakeIssue { note = "" }
    shelfIntakeIssue = nil
  }

  func interruptShelfIntake(_ reason: String) {
    guard let contentTask, !contentTask.isCancelled else { return }
    contentTask.cancel()
    reportShelfIssue(reason)
  }

  func cancelPromises() {
    guard promiseProgress != nil, contentTask?.isCancelled != true else { return }
    contentTask?.cancel()
    say("已取消接收，本批未加入暂存架")
  }

  @discardableResult
  func acceptShelfBoard(
    _ board: NSPasteboard, to target: ShelfTarget, activate: Bool,
    floatOnSuccess: Bool = false, feedback: (@MainActor (String) -> Void)? = nil
  ) -> Bool {
    captureShelf(board, to: target, activate: activate, dragging: false, floatOnSuccess: floatOnSuccess, feedback: feedback)
  }

  // Only valid inside performDragOperation. AppKit rejects later calls even if
  // the pasteboard still contains a perfectly readable promise descriptor.
  @discardableResult
  func acceptShelfDrop(
    _ board: NSPasteboard, to target: ShelfTarget, activate: Bool,
    floatOnSuccess: Bool = false, feedback: (@MainActor (String) -> Void)? = nil
  ) -> Bool {
    captureShelf(board, to: target, activate: activate, dragging: true, floatOnSuccess: floatOnSuccess, feedback: feedback)
  }

  private func captureShelf(
    _ board: NSPasteboard, to target: ShelfTarget, activate: Bool, dragging: Bool, floatOnSuccess: Bool = false,
    feedback: (@MainActor (String) -> Void)?
  ) -> Bool {
    do {
      let selection = shelfSelectionRevision
      let (page, batch) = try withShelfDestination(target) { try ShelfContentBoard.capture(board) }
      if let files = batch.files { return add(files, to: target, activate: activate, floatOnSuccess: floatOnSuccess) }
      let grants: [URL: ShelfAccess]
      do {
        grants = try batch.retainFiles(using: deck.snapshot.accesses)
      } catch {
        say("无法保留文件访问权限，本批未加入。请在访达重新选择文件")
        feedback?(note)
        return false
      }
      var delivery: PromiseDelivery?
      if !batch.promises.isEmpty {
        guard dragging else {
          say("此文件需要从来源应用直接拖入暂存架")
          return false
        }
        let directory = try ShelfPromiseDirectory()
        let id = UUID()
        let task = try ShelfPromiseReader.start(batch.promises.flatMap(\.receivers), in: directory)
        {
          [weak self] count in
          guard let self, self.promiseID == id else { return }
          self.promiseProgress = count
        }
        // Registering promises calls the sender synchronously and can reenter AppKit.
        do {
          try recheckDestination(target, selection: selection, page: page)
        } catch {
          task.cancel()
          throw error
        }
        promiseID = id
        delivery = PromiseDelivery(directory: directory, task: task)
      }
      beginIntake(page: page, activate: activate, delivery: delivery, grants: grants, floatOnSuccess: floatOnSuccess, feedback: feedback) {
        try await batch.decode()
      }
      return true
    } catch {
      contentFailure(error)
      return false
    }
  }

  // NSApplication expects a synchronous receipt. Capture immutable representations
  // before returning to the sender. Only publish a page after the whole batch decodes.
  func receiveServiceContent(_ board: NSPasteboard, service: ShelfService) -> String? {
    guard !shelfStorage.restoring else { return "正在恢复暂存架，请稍后重试" }
    let target = service.target(selected: deck.selected)
    do {
      let (destination, batch) = try withShelfDestination(target) {
        try ShelfContentBoard.capture(board, selectionOnly: true)
      }
      select(.shelf)
      shelfPreferences = nil
      beginIntake(page: destination, activate: true, delivery: nil, feedback: nil) {
        try await batch.decode()
      }
      return nil
    } catch ShelfIntakeError.unavailable {
      return "请选择文字、网页链接或静态图片。文件请用访达的「加入七巧暂存架」"
    } catch let reason as ShelfIntakeError {
      return reason.rawValue
    } catch {
      return error.localizedDescription
    }
  }

  // Reading a lazy representation can synchronously run another AppKit action.
  // Validate before requesting any data, then check both the target and the user's selection.
  func withShelfDestination<Value>(_ target: ShelfTarget, read: () throws -> Value) throws
    -> (UUID?, Value)
  {
    let selection = shelfSelectionRevision
    let page = try checkDestination(target)
    let value = try read()
    try recheckDestination(target, selection: selection, page: page)
    return (page, value)
  }

  private func recheckDestination(_ target: ShelfTarget, selection: UUID, page: UUID?) throws {
    // Reopening a closed page restores its ID. Check the capacity error first.
    guard try checkDestination(target) == page, shelfSelectionRevision == selection else {
      throw ShelfDeck.Failure.unavailable
    }
  }

  private func checkDestination(_ target: ShelfTarget) throws -> UUID? {
    guard !shelfArchiveBlocked else { throw ShelfIntakeError.archive }
    guard acceptsShelfFiles else { throw ShelfIntakeError.busy }
    switch target {
    case .page(let id):
      guard deck.pages.contains(where: { $0.id == id }) else { throw ShelfDeck.Failure.unavailable }
      return id
    case .new:
      guard deck.pages.count < ShelfDeck.maxPages else { throw ShelfDeck.Failure.limit }
      return nil
    }
  }

  #if DEBUG || PREVIEW_FIXTURES
    @discardableResult
    func acceptPromises(
      in directory: ShelfPromiseDirectory, task: Task<[[URL]], Error>,
      inputs: [ShelfInput], to target: ShelfTarget, activate: Bool
    ) -> Bool {
      do {
        let page = try checkDestination(target)
        beginIntake(
          page: page, activate: activate, delivery: .init(directory: directory, task: task),
          feedback: nil
        ) { inputs }
        return true
      } catch {
        task.cancel()
        contentFailure(error)
        return false
      }
    }
  #endif

  private func beginIntake(
    page: UUID?, activate: Bool, delivery: PromiseDelivery?, grants: [URL: ShelfAccess]? = nil,
    floatOnSuccess: Bool = false, feedback: (@MainActor (String) -> Void)?,
    decode: @escaping @Sendable () async throws -> [ShelfInput]
  ) {
    let retained = grants ?? deck.snapshot.accesses
    shelfIntakeIssue = nil
    contentPage = page
    let selection = shelfSelectionRevision
    let originalTab = tab
    let originalQuery = query
    promiseProgress = delivery == nil ? nil : 0
    say(delivery == nil ? "正在整理内容…" : "正在等待来源应用交付文件…")
    contentTask = Task { [weak self] in
      defer {
        delivery?.task.cancel()
        self?.promiseID = nil
        self?.promiseProgress = nil
        self?.contentTask = nil
        self?.contentPage = nil
      }
      do {
        let incoming = try await withTaskCancellationHandler {
          let inputs = try await decode()
          try Task.checkCancellation()
          let files = try await delivery?.task.value ?? []
          return try await Self.prepareContents(
            inputs, retained: retained, files: files,
            directory: delivery?.directory)
        } onCancel: {
          delivery?.task.cancel()
        }
        try Task.checkCancellation()
        guard let self else { return }
        if shelfArchiveBlocked {
          reportShelfIssue(ShelfIntakeError.archive.rawValue)
          feedback?(note)
          return
        }
        guard shelfAvailable else {
          reportShelfIssue(delivery == nil ? "暂存架正忙，本批未加入，请稍后重新添加" : "暂存架正忙，本批未加入，请稍后重新拖入")
          feedback?(note)
          return
        }
        let combined = deck.snapshot.accesses.merging(incoming.accesses) { current, _ in current }
        guard combined.values.reduce(0, { $0 + $1.contentBytes }) <= 64 * 1024 * 1024
        else {
          reportShelfIssue("暂存内容已超过 64 MiB，请先移出部分内容")
          feedback?(note)
          return
        }
        var next = deck
        if let page { try next.select(page) } else { try next.create() }
        let old = next.shelf.urls.count
        next.shelf.mergeSession(incoming)
        let added = next.shelf.urls.count - old
        let present =
          activate && shelfSelectionRevision == selection && tab == originalTab && query == originalQuery
        let destination = next.selected
        if !present { try next.select(deck.selected) }
        deck = next
        if floatOnSuccess { floatShelf(destination) }
        if present {
          select(.shelf)
          shelfPreferences = nil
        }
        let saved = shelfStorage.enabled && shelfStorage.includesContent
        let temporary = incoming.accesses.values.contains { $0.isPromised }
        let suffix = temporary ? " · 临时文件请在退出前导出" : (saved ? " · 内容随架保存" : " · 内容副本仅本次")
        say("已加入 \(added) 项" + suffix)
        feedback?(note)
      } catch {
        guard !Task.isCancelled else { return }
        if delivery != nil {
          let reason = (error as? ShelfPromiseReader.Failure)?.errorDescription
            ?? (error as? ShelfDeck.Failure)?.rawValue
            ?? "部分内容无法读取，本批未加入，请检查后重新拖入"
          self?.reportShelfIssue(reason)
        } else {
          self?.contentFailure(error)
        }
        if let self { feedback?(self.note) }
      }
    }
  }

  private func contentFailure(_ error: Error) {
    if let reason = error as? ShelfIntakeError, reason != .unavailable {
      if reason == .archive { reportShelfIssue(reason.rawValue) } else { say(reason.rawValue) }
    } else {
      say((error as? LocalizedError)?.errorDescription ?? "无法接收，请使用文件、文字、网页链接或静态图片")
    }
  }

  @concurrent private static func prepareContents(
    _ inputs: [ShelfInput], retained: [URL: ShelfAccess], files: [[URL]],
    directory: ShelfPromiseDirectory?
  ) async throws -> Shelf {
    var incoming = Shelf()
    var remaining: Int64 = 512 * 1024 * 1024
    var used = Set<Int>()
    guard inputs.count <= 32, inputs.count + files.reduce(0, { $0 + $1.count }) - files.count <= 32
    else { throw ShelfIntakeError.unavailable }
    for input in inputs {
      try Task.checkCancellation()
      switch input {
      case .file(let url):
        guard incoming.receive([url], retained: retained).unavailable == 0 else {
          throw ShelfIntakeError.unavailable
        }
      case .promise(let i):
        guard let directory, files.indices.contains(i), !files[i].isEmpty, used.insert(i).inserted
        else { throw ShelfIntakeError.unavailable }
        for file in files[i] {
          let url = file.standardizedFileURL
          remaining -= try directory.check(file)
          guard remaining >= 0, !incoming.urls.contains(url) else {
            throw ShelfIntakeError.unavailable
          }
          let access = try ShelfAccess.promised(file, in: directory)
          incoming.urls.append(url)
          incoming.accesses[url] = access
        }
      case .content(let content):
        let (url, access) = try ShelfAccess.materialize(content)
        incoming.urls.append(url)
        incoming.accesses[url] = access
      }
    }
    guard used.count == files.count, !incoming.urls.isEmpty else {
      throw ShelfIntakeError.unavailable
    }
    return incoming
  }
}
