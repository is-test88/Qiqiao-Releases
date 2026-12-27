import AppKit

private struct ShelfTextEntry: Sendable {
  let url: URL
  let access: ShelfAccess?

  init?(_ url: URL, shelf: Shelf) {
    let access = shelf.accesses[url]
    if let content = access?.content {
      guard access?.owns(url) == true else { return nil }
      if case .png = content { return nil }
    } else if !ShelfTextFile.supports(url) {
      return nil
    }
    self.url = url
    self.access = access
  }

  func source() throws -> (ShelfTextSource, Int) {
    switch access?.content {
    case .text(let value): return (.text(value), value.utf8.count)
    case .link(let address):
      return (.text(address.absoluteString), address.absoluteString.utf8.count)
    case .png: throw ShelfIntakeError.unavailable
    case nil:
      let data = try ShelfTextFile.read(url)
      return (url.pathExtension.lowercased() == "rtf" ? .rtf(data) : .utf8(data), data.count)
    }
  }

  @concurrent static func prepare(_ entries: [Self], plain: Bool) async throws -> ShelfTextPayload {
    var inputs: [ShelfTextSource] = []
    var remaining = 8 * 1024 * 1024
    for entry in entries {
      try Task.checkCancellation()
      let (source, size) = try entry.source()
      guard size <= remaining else { throw POSIXError(.EFBIG) }
      remaining -= size
      inputs.append(source)
    }
    try Task.checkCancellation()
    return try ShelfTextPayload.make(inputs, plain: plain)
  }
}

extension Model {
  func canCopyShelfText(_ urls: [URL]) -> Bool {
    !urls.isEmpty && urls.allSatisfy { ShelfTextEntry($0, shelf: shelf) != nil }
  }

  func copyShelfText(_ urls: [URL], origin: UUID, plain: Bool) {
    guard origin == deck.selected, acceptsShelfFiles, !shelfActionRunner.busy else {
      say("暂存架已变化或正在处理，请重新选择")
      return
    }
    guard (1...32).contains(urls.count) else {
      say("请一次选择 1 至 32 项文字、链接或文本文件")
      return
    }
    let ordered = shelf.chosen(Set(urls))
    let entries = ordered.compactMap { ShelfTextEntry($0, shelf: shelf) }
    guard entries.count == urls.count else {
      say("请重新选择文字、链接或支持的文本文件")
      return
    }
    let board = shelfActionRunner.services.board()
    let original = board.changeCount
    let revision = deck.fileRevision
    let selection = shelfSelectionRevision
    shelfActionRunner.runTextCopy { [weak self] in
      do {
        let payload = try await ShelfTextEntry.prepare(entries, plain: plain)
        try Task.checkCancellation()
        guard let self else { return }
        guard self.shelfSelectionRevision == selection, self.deck.selected == origin,
          self.deck.fileRevision == revision,
          self.acceptsShelfFiles, self.shelf.chosen(Set(urls)) == ordered,
          entries.allSatisfy({ self.shelf.accesses[$0.url] === $0.access })
        else { return self.say("暂存架已变化，请重新选择") }
        let version = try payload.publish(to: board, original: original)
        self.markCopy(version: version)
        self.say(plain ? "已复制 \(entries.count) 项纯文本" : "已复制 \(entries.count) 项文字")
      } catch is CancellationError {
        return
      } catch ShelfIntakeError.changed {
        self?.say("剪贴板已变化，未完成复制")
      } catch {
        guard !Task.isCancelled else { return }
        if let message = (error as? LocalizedError)?.errorDescription {
          self?.say(message)
        } else if let failure = error as? POSIXError, failure.code == .EFBIG {
          self?.say("请分批复制，每项最多 1 MiB，合计最多 8 MiB")
        } else {
          self?.say("请确认文件已下载、未被修改且有读取权限")
        }
      }
    }
  }
}

extension ShelfTextPayload {
  @MainActor func publish(to board: NSPasteboard, original: Int) throws -> Int {
    let item = NSPasteboardItem()
    if let rtf, !Clip.put(rtf, as: .rtf, on: item) { throw CocoaError(.fileWriteUnknown) }
    guard item.setString(text, forType: .string) else { throw CocoaError(.fileWriteUnknown) }
    try Task.checkCancellation()
    guard board.changeCount == original else { throw ShelfIntakeError.changed }
    let version = board.clearContents()
    guard board.writeObjects([item]), board.changeCount == version else {
      throw ShelfIntakeError.changed
    }
    return version
  }
}
