import AppKit

struct ShelfIntentFile: Sendable {
  let name: String
  let data: Data
}

enum ShelfIntentFailure: LocalizedError {
  case busy, unavailable, size, file, changed

  var errorDescription: String? {
    switch self {
    case .busy: "请先完成七巧中的操作，再运行快捷指令"
    case .unavailable: "七巧暂存架还未就绪，请稍后重试"
    case .size: "一次最多加入 32 个文件，合计不超过 64 MiB"
    case .file: "未能创建文件副本，本批未加入"
    case .changed: "暂存架已变化，请重新运行快捷指令"
    }
  }
}

enum ShelfIntentRequest: Sendable {
  case open(ShelfIntentTarget), create(String?)
  case text(String, ShelfIntentTarget), link(URL, ShelfIntentTarget)
  case loadImage(ShelfIntentTarget, @Sendable () async throws -> Data)
  case loadFiles(ShelfIntentTarget, @Sendable () async throws -> [ShelfIntentFile])

  static func image(_ data: Data, _ target: ShelfIntentTarget) -> Self {
    .loadImage(target) { data }
  }

  static func files(_ files: [ShelfIntentFile], _ target: ShelfIntentTarget) -> Self {
    .loadFiles(target) { files }
  }

  @concurrent fileprivate func prepare() async throws -> Shelf {
    try Task.checkCancellation()
    let content: ShelfContent
    switch self {
    case .open, .create: throw ShelfIntentFailure.unavailable
    case .text(let text, _): content = .text(text)
    case .link(let url, _): content = .link(url)
    case .loadImage(_, let load):
      let data = try await load()
      try Task.checkCancellation()
      content = try ShelfContent.image(data)
    case .loadFiles(_, let load):
      let files = try await load()
      try Task.checkCancellation()
      guard (1...32).contains(files.count) else { throw ShelfIntentFailure.size }
      var remaining = 64 * 1024 * 1024
      for file in files {
        guard file.data.count <= remaining else { throw ShelfIntentFailure.size }
        remaining -= file.data.count
      }
      var incoming = Shelf()
      for file in files {
        try Task.checkCancellation()
        do {
          // Separate lifetimes also preserve files with identical names.
          let directory = try ShelfPromiseDirectory()
          let url = try directory.writeIntentCopy(name: file.name, data: file.data)
          incoming.accesses[url] = try ShelfAccess.promised(url, in: directory)
          incoming.urls.append(url)
        } catch is CancellationError { throw CancellationError() }
        catch { throw ShelfIntentFailure.file }
      }
      return incoming
    }
    let item = try ShelfAccess.materialize(content)
    var incoming = Shelf()
    incoming.urls = [item.url]
    incoming.accesses = [item.url: item.access]
    return incoming
  }
}

@MainActor enum ShelfIntentBridge {
  static weak var host: Host?
  #if DEBUG || PREVIEW_FIXTURES
    @TaskLocal static var fixture: Model?
  #endif

  static func run(_ request: ShelfIntentRequest) async throws {
    #if DEBUG || PREVIEW_FIXTURES
      if let fixture { return try await fixture.performShelfIntent(request) }
    #endif
    // On cold launch the system may deliver the intent before applicationDidFinishLaunching.
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while host?.model.shelfStorage.restoring != false {
      guard ContinuousClock.now < deadline else { throw ShelfIntentFailure.unavailable }
      try await Task.sleep(for: .milliseconds(50))
    }
    guard let host else { throw ShelfIntentFailure.unavailable }
    try await host.model.performShelfIntent(request) {
      Self.host === host && !host.isTerminating && host.panel.attachedSheet == nil && NSApp.modalWindow == nil
    }
    host.show()
  }
}

extension Model {
  func performShelfIntent(
    _ request: ShelfIntentRequest, allowed: @escaping @MainActor () -> Bool = { true }
  ) async throws {
    try Task.checkCancellation()
    guard acceptsShelfFiles, allowed(), !shelfStorage.locked,
      !shelfStorage.enabled || shelfStorage.error.isEmpty
    else { throw ShelfIntentFailure.busy }
    switch request {
    case .open(let target):
      guard case .page(let id) = try target.resolve(in: deck) else { throw ShelfDeck.Failure.unavailable }
      var next = deck
      try next.select(id)
      if deck.selected != id { deck = next }
    case .create(let name):
      var next = deck
      _ = try ShelfIntentTarget.create(name, in: &next)
      deck = next
    case .text(_, let target), .link(_, let target), .loadImage(let target, _), .loadFiles(let target, _):
      let destination = try target.resolve(in: deck)
      let origin = deck.selected
      let originalTab = tab
      let originalQuery = query
      if case .page(let page) = destination { contentPage = page }
      // The shared intake slot also lets sleep, target deletion and quit cancel or await this job.
      var failure: Error?
      let job = Task<Void, Never> {
        defer {
          contentTask = nil
          contentPage = nil
        }
        do {
          let incoming = try await request.prepare()
          try Task.checkCancellation()
          guard allowed(), shelfAvailable, !shelfStorage.locked,
            !shelfStorage.enabled || shelfStorage.error.isEmpty
          else { throw ShelfIntentFailure.busy }
          guard deck.selected == origin, tab == originalTab, query == originalQuery,
            try target.resolve(in: deck) == destination
          else { throw ShelfIntentFailure.changed }
          var next = deck
          switch destination {
          case .new: try next.create()
          case .page(let id): try next.select(id)
          }
          let bytes = next.snapshot.accesses.values.reduce(0) { $0 + $1.contentBytes }
          guard bytes + incoming.accesses.values.reduce(0, { $0 + $1.contentBytes }) <= 64 * 1024 * 1024
          else { throw ShelfIntentFailure.size }
          next.shelf.mergeSession(incoming)
          try Task.checkCancellation()
          deck = next
          shelfPreferences = nil
          select(.shelf)
          let count = incoming.urls.count
          say(incoming.accesses.values.contains(where: { $0.isPromised })
            ? "已加入 \(count) 个临时副本，请在退出前导出" : "已加入暂存架")
        } catch { failure = error }
      }
      contentTask = job
      await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
      if let failure { throw failure }
      return
    }
    shelfPreferences = nil
    select(.shelf)
  }
}
