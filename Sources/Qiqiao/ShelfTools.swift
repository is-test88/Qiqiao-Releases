import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

extension Shelf {
  func nativeContents(_ targets: [URL]) -> [ShelfContent]? {
    guard !targets.isEmpty else { return nil }
    var items: [ShelfContent] = []
    for url in targets {
      guard !missing.contains(url), let access = accesses[url], let content = access.content,
        access.owns(url)
      else { return nil }
      items.append(content)
    }
    return items
  }

  func chosen(_ selection: Set<URL>) -> [URL] {
    let available = urls.filter { !missing.contains($0) }
    return selection.isEmpty ? available : available.filter { selection.contains($0) }
  }

  // Use the shortest distinguishing folder suffix. Never resolve a symlink,
  // open a remote volume or expose a scratch directory just to draw a name.
  func fileOrigins() -> [URL: String] {
    guard urls.count > 1 else { return [:] }
    let groups = Dictionary(grouping: urls, by: \.lastPathComponent)
    var result = [URL: String]()
    for group in groups.values where group.count > 1 {
      let originals = group.filter {
        $0.isFileURL && accesses[$0]?.content == nil && accesses[$0]?.isPromised != true
      }
      guard originals.count > 1 else { continue }
      let paths = originals.map { $0.pathComponents.dropLast() }
      var pending = Array(originals.indices)
      var depth = 1
      while !pending.isEmpty {
        let matches = Dictionary(grouping: pending) { paths[$0].suffix(depth) }
        pending.removeAll(keepingCapacity: true)
        for (suffix, indices) in matches {
          for index in indices {
            if indices.count == 1 || depth >= paths[index].count {
              result[originals[index]] = NSString.path(withComponents: Array(suffix))
            } else {
              pending.append(index)
            }
          }
        }
        depth += 1
      }
    }
    return result
  }
}

struct ShelfFileLabel: View {
  let title: String
  let folder: String?
  var grid = false
  var reserveFolder = false

  var body: some View {
    VStack(alignment: grid ? .center : .leading, spacing: 1) {
      Text(verbatim: title).lineLimit(1).truncationMode(.middle)
      if folder != nil || reserveFolder {
        Text(verbatim: folder ?? "").font(.caption).foregroundStyle(Color.studioDetail)
          .lineLimit(1, reservesSpace: true).truncationMode(.middle)
          .accessibilityHidden(folder == nil)
      }
    }
  }
}

enum ShelfItemDisposition: Equatable, Sendable {
  case original
  case ephemeral
  case savedCopy

  var badge: String {
    switch self {
    case .original: "原件"
    case .ephemeral: "仅本次"
    case .savedCopy: "已保存副本"
    }
  }

  static func resolve(url: URL, access: ShelfAccess?, persistsContent: Bool) -> Self {
    if access?.isPromised == true || ShelfLink.referencesPromise(url) {
      return .ephemeral
    }
    if access?.content != nil {
      return persistsContent ? .savedCopy : .ephemeral
    }
    if ShelfScratch.isTemporary(url) {
      return .ephemeral
    }
    return .original
  }
}

@MainActor enum ShelfCopy {
  static func requiresSaveBeforePath(_ urls: [URL], accesses: [URL: ShelfAccess]) -> Bool {
    urls.contains { url in
      let access = accesses[url] ?? accesses[url.standardizedFileURL]
      return access?.isPromised == true || access?.content != nil
        || ShelfScratch.isTemporary(url) || ShelfLink.referencesPromise(url)
    }
  }

  static func write(_ urls: [URL], paths: Bool, to board: NSPasteboard) throws -> Int {
    guard !urls.isEmpty,
      urls.allSatisfy({ $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) })
    else { throw CocoaError(.fileNoSuchFile) }
    if paths {
      guard let change = Clip.writePlain(urls.map(\.path).joined(separator: "\n"), to: board)
      else { throw CocoaError(.fileWriteUnknown) }
      return change
    }
    let version = board.clearContents()
    guard board.writeObjects(urls as [NSURL]), board.changeCount == version
    else { throw CocoaError(.fileWriteUnknown) }
    return version
  }
}

struct ShelfPromiseStatus: View {
  let model: Model
  let received: Int

  var body: some View {
    HStack(spacing: 6) {
      indicator.accessibilityHidden(true)
      Text(received == 0 ? "等待文件…" : "已接收 \(received) 个")
        .font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1)
        .accessibilityLabel("正在接收文件，已收到 \(received) 个")
      Button("取消") { model.cancelPromises() }
        .buttonStyle(ClayButton()).fixedSize()
        .accessibilityLabel("取消本次文件接收")
        .panelHint("取消本次接收，保留架上的已有项目")
    }
  }

  @ViewBuilder private var indicator: some View {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        Image(systemName: "arrow.down.circle").foregroundStyle(Color.honey)
      } else {
        ProgressView().controlSize(.small)
      }
    #else
      ProgressView().controlSize(.small)
    #endif
  }
}

struct ShelfRemoval {
  let targets: Set<URL>
  let includesContent: Bool
  let includesPromised: Bool
  init(_ shelf: Shelf, selection: Set<URL>) {
    let urls = selection.isEmpty ? Set(shelf.urls) : selection.intersection(shelf.urls)
    targets = urls
    includesContent = urls.contains { shelf.accesses[$0]?.content != nil }
    includesPromised = urls.contains { shelf.accesses[$0]?.isPromised == true }
  }
  func apply(to shelf: inout Shelf) {
    shelf.urls.removeAll { targets.contains($0) }
    shelf.missing.subtract(targets)
  }
}

struct ShelfPreview {
  var current: URL?
  private(set) var urls: [URL] = []

  mutating func open(_ url: URL, in shelf: Shelf, selection: Set<URL>) {
    let group = shelf.chosen(selection)
    guard shelf.urls.contains(url), !shelf.missing.contains(url) else {
      self = ShelfPreview()
      return
    }
    urls = group.contains(url) ? group : [url]
    current = url
  }

  mutating func reconcile(_ shelf: Shelf) {
    guard let current else {
      urls = []
      return
    }
    let visible = Set(shelf.chosen([]))
    urls.removeAll { !visible.contains($0) }
    if !visible.contains(current) {
      self.current = nil
      urls = []
    }
  }
}

struct ShelfDrag: NSViewRepresentable {
  typealias Callback = @MainActor (Bool, NSDragOperation) -> Void
  let urls: [URL]
  var accesses: [URL: ShelfAccess] = [:]
  var onClick: (@MainActor () -> Void)?
  var onDoubleClick: (@MainActor () -> Void)?
  var onDrag: Callback = { _, _ in }
  func makeNSView(context: Context) -> Handle { Handle() }
  func updateNSView(_ nsView: Handle, context: Context) {
    nsView.urls = urls
    nsView.accesses = accesses
    nsView.onDoubleClick = onDoubleClick
    nsView.onClick = onClick
    nsView.onDrag = onDrag
    if urls.contains(where: { accesses[$0]?.isPromised == true }) {
      nsView.toolTip = "包含仅本次可用的临时文件，拖至访达可保存副本"
    } else {
      nsView.toolTip =
        urls.contains { accesses[$0]?.content != nil }
        ? "以文件拖出。直接拖动单个内容块可传递原内容" : "拖出这些文件，保留原件"
    }
  }
  final class Handle: NSView, NSDraggingSource {
    var urls: [URL] = [] {
      didSet { if press != nil && oldValue != urls { press = nil } }
    }
    var accesses: [URL: ShelfAccess] = [:] {
      didSet {
        if press != nil && urls.contains(where: { oldValue[$0] !== accesses[$0] }) { press = nil }
      }
    }
    var onClick: (@MainActor () -> Void)?
    var onDoubleClick: (@MainActor () -> Void)?
    private var press: NSPoint?
    var onDrag: Callback = { _, _ in }
    private var active: (sequence: Int, report: Callback, retained: [ShelfAccess], internalDrop: Bool)?

    // Internal actions can report copy before their chooser or file operation completes.
    static func markInternalDrop(_ sender: NSDraggingInfo) {
      guard let source = sender.draggingSource as? Handle,
        source.active?.sequence == sender.draggingSequenceNumber else { return }
      source.active?.internalDrop = true
    }

    // SwiftUI may rebind this handle to another shelf during an AppKit drag.
    func begin(_ sequence: Int) {
      guard active == nil else { return }
      active = (sequence, onDrag, urls.compactMap { accesses[$0] }, false)
      onDrag(true, [])
    }
    func end(_ sequence: Int, operation: NSDragOperation) {
      guard let current = active, current.sequence == sequence else { return }
      active = nil
      current.report(false, current.internalDrop && operation == .copy ? .generic : operation)
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { press = event.locationInWindow }
    override func mouseUp(with event: NSEvent) {
      defer { press = nil }
      guard press != nil, active == nil, bounds.contains(convert(event.locationInWindow, from: nil))
      else { return }
      if event.clickCount == 2, let onDoubleClick { onDoubleClick() } else { onClick?() }
    }
    override func mouseDragged(with event: NSEvent) {
      guard let origin = press, active == nil, !urls.isEmpty else { return }
      let delta = event.locationInWindow
      guard hypot(delta.x - origin.x, delta.y - origin.y) >= 4 else { return }
      press = nil
      let point = convert(event.locationInWindow, from: nil)
      let items = urls.map { url in
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(
          CGRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32),
          contents: NSWorkspace.shared.icon(forFile: url.path))
        return item
      }
      let session = beginDraggingSession(with: items, event: event, source: self)
      session.draggingFormation = .pile
    }
    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
      begin(session.draggingSequenceNumber)
    }
    func draggingSession(
      _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
      end(session.draggingSequenceNumber, operation: operation)
    }
  }
}
extension ShelfDrag {
  init(model: Model, origin: UUID, urls: [URL], accesses: [URL: ShelfAccess],
    onClick: (@MainActor () -> Void)? = nil, onDoubleClick: (@MainActor () -> Void)? = nil,
    onDrag: @escaping Callback = { _, _ in }
  ) {
    let revision = model.deck.fileRevision
    self.init(urls: urls, accesses: accesses, onClick: onClick, onDoubleClick: onDoubleClick) {
      [weak model] began, operation in
      guard !began, operation == .copy else { onDrag(began, operation); return }
      guard let model, !model.shelfStorage.restoring, !model.shelfArchiveBlocked,
        model.deck.fileRevision == revision else { onDrag(false, .generic); return }
      var deck = model.deck
      deck.finishFileDrag(from: origin, revision: revision, urls: urls)
      // Let the originating panel finish its drag before the deck refresh resets its timer.
      let emptied = deck.fileRevision != revision
        && deck.pages.first(where: { $0.id == origin })?.shelf.urls.isEmpty == true
      onDrag(false, emptied ? .copy : .generic)
      if deck.fileRevision != revision { model.deck = deck }
    }
  }
}

// Freeze the page and ordered selection while a menu or chooser is open.
struct ShelfMenuRequest {
  let origin: UUID
  let files: [URL]
  private let revision: UUID
  private let pageRevision: UUID

  @MainActor init(model: Model, origin: UUID, selection: Set<URL>, clicked: URL? = nil) {
    self.origin = origin
    revision = model.deck.fileRevision
    pageRevision = model.shelfSelectionRevision
    let targets = clicked.flatMap { selection.contains($0) ? nil : Set([$0]) } ?? selection
    let available = model.shelf.chosen(targets)
    files = targets.isEmpty || targets.count == available.count ? available : []
  }

  @MainActor func validate(in model: Model, pending: Bool) -> Bool {
    guard !files.isEmpty, !pending, !model.shelfActionRunner.busy, !model.shelfTrash.busy,
      model.acceptsShelfFiles, model.tab == .shelf, model.shelfPreferences == nil,
      !model.settings, model.query.isEmpty, model.deck.selected == origin,
      model.deck.fileRevision == revision, model.shelfSelectionRevision == pageRevision,
      model.shelf.chosen(Set(files)) == files
    else {
      model.say("暂存架已变化或正在处理，请重新选择")
      return false
    }
    return true
  }

  @MainActor func validate(_ batch: ShelfDestination, in model: Model) -> Bool {
    guard validate(in: model, pending: false) else { return false }
    guard files == batch.files, batch.isCurrent(in: model, revision: pageRevision) else {
      model.say("暂存架或文件已变化，请重新选择")
      return false
    }
    return true
  }

  /// A name list can be pasted into a message without exposing folder paths.
  /// Keep duplicates in shelf order. Never substitute a scratch UUID for text.
  @MainActor func copyNames(in model: Model, pending: Bool) {
    guard validate(in: model, pending: pending) else { return }
    guard files.allSatisfy({ $0.isFileURL && model.shelf.accesses[$0]?.content == nil }) else {
      model.say("请选择文件或文件夹，再复制名称")
      return
    }
    let names = files.map {
      $0.lastPathComponent.components(separatedBy: .newlines).joined(separator: " ")
    }
    guard let version = Clip.writePlain(names.joined(separator: "\n"), to: model.shelfActionRunner.services.board())
    else { model.say("未能复制名称，请重试"); return }
    model.markCopy(version: version)
    model.say(names.count == 1 ? "已复制文件名" : "已复制 \(names.count) 个名称，每行一个")
  }

  @MainActor func startReading(in model: Model, pending: Bool) {
    guard validate(in: model, pending: pending) else { return }
    model.reading.begin(files, shelf: model.shelf)
  }

  @MainActor func export(in model: Model, pending: Bool, output: ShelfComposition.Output? = nil) {
    guard validate(in: model, pending: pending) else { return }
    model.imageJob.begin(files, shelf: model.shelf, output: output)
  }
}

struct ShelfBrowser: View {
  let model: Model
  let origin: UUID
  @Binding var selected: Set<URL>
  @State private var preview = ShelfPreview()
  @State private var removal: ShelfRemoval?
  @State private var confirming = false
  @State private var trashRequest: ShelfTrashSession.Request?
  @State private var approvedTrash: ShelfTrashSession.Request?
  @State private var trashPreparation: Task<Void, Never>?
  @AppStorage("shelf.list.v1") private var showList = false
  private var list: Bool {
    if let choice = model.deck.current.list { return choice }
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        return CommandLine.arguments.contains("--shelf-list")
      }
    #endif
    return showList
  }
  private var pending: Bool {
    model.shelfActionRunner.busy || model.shelfTrash.busy || trashPreparation != nil
  }
  private var files: [URL] { model.shelf.chosen(selected) }

  private func copyContents(_ urls: [URL]) {
    guard origin == model.deck.selected, !pending, model.acceptsShelfFiles,
      Set(urls).isSubset(of: model.shelf.chosen([])),
      let items = model.shelf.nativeContents(urls)
    else {
      model.say("暂存架已变化或正在处理，请重新选择")
      return
    }
    do {
      let version = try ShelfContentExport.copy(
        urls, from: model.shelf, to: model.shelfActionRunner.services.board())
      model.markCopy(version: version)
      model.say("已复制 \(items.count) 项原内容")
    } catch ShelfIntakeError.changed {
      model.say("剪贴板已变化，请重新复制")
    } catch {
      model.say("请检查内容或分批复制，每次最多 32 项、16 MiB")
    }
  }

  private func run(_ action: ShelfAction, _ urls: [URL], outputID: UUID? = nil) {
    guard origin == model.deck.selected, !urls.isEmpty,
      Set(urls).isSubset(of: model.shelf.chosen([]))
    else {
      model.say("暂存架内容已变更，请重新选择")
      return
    }
    switch action {
    case .preview:
      if let first = urls.first { preview.open(first, in: model.shelf, selection: Set(urls)) }
    case .reveal: model.revealFiles(urls)
    default:
      model.runShelfAction(action, urls: urls, outputID: outputID) { [weak model] text in model?.say(text) }
    }
  }

  // An empty selection means "all" for ordinary actions, never for disk operations.
  private func trashAllowed(_ targets: [URL], single: Bool) -> Bool {
    guard !targets.isEmpty, !pending, !confirming, !model.shelfStorage.locked,
      model.acceptsShelfFiles, model.deck.selected == origin, preview.current == nil,
      single ? targets.count == 1 : (!selected.isEmpty && Set(targets) == selected)
    else { return false }
    return targets.allSatisfy { url in
      let access = model.shelf.accesses[url]
      return url.isFileURL && !url.hasDirectoryPath && !model.shelf.missing.contains(url)
        && access?.content == nil && access?.isPromised != true
    }
  }

  private func prepareTrash(_ targets: [URL], single: Bool) {
    guard trashAllowed(targets, single: single), trashRequest == nil, approvedTrash == nil,
      Set(targets).isSubset(of: model.shelf.urls)
    else { return }
    let revision = model.deck.fileRevision
    trashPreparation = Task { @MainActor in
      defer { if !Task.isCancelled { trashPreparation = nil } }
      guard !Task.isCancelled,
        let request = await model.shelfTrash.prepare(targets, on: origin, model: model),
        !Task.isCancelled
      else { return }
      guard model.deck.selected == origin, model.deck.fileRevision == revision,
        request.urls.count == targets.count, Set(request.urls) == Set(targets),
        single || Set(targets) == selected,
        !confirming, preview.current == nil, model.tab == .shelf, !model.settings,
        model.query.isEmpty, NSApp.keyWindow is Popup
      else {
        model.say("暂存架或选择已变化，请重新核对原件")
        return
      }
      trashRequest = request
    }
  }

  private func finishTrashReview() {
    guard let approved = approvedTrash else { return }
    approvedTrash = nil
    guard model.deck.selected == origin, model.tab == .shelf,
      !model.settings, model.query.isEmpty
    else { return }
    Task { await model.shelfTrash.confirm(approved, model: model) }
  }

  @ViewBuilder private func actions(_ urls: [URL], single: Bool = false) -> some View {
    if model.shelf.nativeContents(urls) != nil {
      Button {
        copyContents(urls)
      } label: {
        Label("复制原内容", systemImage: "doc.on.clipboard")
      }.disabled(pending)
    }
    if model.canCopyShelfText(urls) {
      Button {
        model.copyShelfText(urls, origin: origin, plain: false)
      } label: {
        Label("复制文字", systemImage: "doc.richtext")
      }.disabled(pending)
        .accessibilityHint("复制文字内容，保留 RTF 文件的基础格式")
        .panelHint("复制文字内容，保留 RTF 文件的基础格式")
      Button {
        model.copyShelfText(urls, origin: origin, plain: true)
      } label: {
        Label("复制纯文本", systemImage: "text.alignleft")
      }.disabled(pending)
        .accessibilityHint("移除格式，多项之间用换行分隔")
        .panelHint("移除格式，多项之间用换行分隔")
      Divider()
    }
    if urls.contains(where: { model.shelf.accesses[$0]?.isPromised == true }) {
      Text("临时文件仅本次可用，请用「复制到…」导出")
    } else if urls.contains(where: { model.shelf.accesses[$0]?.content != nil }) {
      Text("临时文件和路径在移出或退出后可能失效")
    }
    ForEach(model.shelfActions.ordered) { action in
      Button {
        run(action, urls)
      } label: {
        Label(action.title, systemImage: model.shelfActions.symbol(action))
      }.disabled(urls.isEmpty || pending)
      if action == .paths, !urls.isEmpty, urls.allSatisfy({ model.shelf.accesses[$0]?.content == nil }) {
        let request = ShelfMenuRequest(model: model, origin: origin, selection: Set(urls))
        Button {
          request.copyNames(in: model, pending: pending)
        } label: {
          Label(urls.count == 1 ? "复制文件名" : "复制名称清单", systemImage: "list.bullet.clipboard")
        }.disabled(pending)
          .help("按架上顺序每行一个名称，保留扩展名，不含所在文件夹路径")
          .accessibilityHint("只复制名称，按架上顺序每行一项")
      }
      if action == .duplicate, let shortcut = model.shelfActionRunner.shortcut {
        Button {
          run(.duplicate, urls, outputID: shortcut.id)
        } label: {
          Label("复制到「\(shortcut.name)」", systemImage: "folder.badge.plus")
        }.disabled(urls.isEmpty || pending)
          .help("直接复制到 " + shortcut.path + "，不覆盖同名项目")
          .accessibilityHint("直接复制到 " + shortcut.path)
      }
    }
    if urls.count == 1, let file = urls.first, !file.hasDirectoryPath,
      model.shelf.accesses[file]?.owns(file) != true
    {
      Divider()
      ForEach([false, true], id: \.self) { moving in
        Button {
          let wasSelected = selected.contains(file)
          model.shelfActionRunner.relocate(file, on: origin, model: model, moving: moving) {
            result in
            if wasSelected && model.deck.selected == origin {
              selected.remove(file)
              selected.insert(result)
            }
          }
        } label: {
          Label(moving ? "移动原件到…" : "重命名原件…", systemImage: moving ? "folder" : "pencil")
        }.disabled(pending || !model.acceptsShelfFiles || model.shelfStorage.locked)
      }
    }
    Divider()
    let allowed = trashAllowed(urls, single: single)
    let title =
      single
      ? "将此原件移至废纸篓…"
      : selected.isEmpty
        ? "先选择要移至废纸篓的原件" : "将所选 \(selected.count) 个原件移至废纸篓…"
    Button(role: .destructive) {
      prepareTrash(urls, single: single)
    } label: {
      Label(title, systemImage: "trash")
    }.disabled(!allowed)
      .accessibilityHint("先核对原文件路径，再确认是否移动磁盘原件")
    if !allowed && !pending && (single || !selected.isEmpty) {
      Text("仅支持可用的普通原件，请排除文件夹和临时内容")
    }
    Divider()
    Button("即时动作与收藏…") { model.shelfPreferences = .actions }
  }

  private func readingCommand(_ request: ShelfMenuRequest) -> some View {
    let count = request.files.count
    return Button(count > 1 ? "提取文字与二维码（" + String(count) + " 项）…" : "提取文字与二维码…") {
      request.startReading(in: model, pending: pending)
    }.disabled(count == 0 || pending || !model.acceptsShelfFiles)
  }

  @ViewBuilder private var imageActions: some View {
    let request = ShelfMenuRequest(model: model, origin: origin, selection: selected)
    if Self.imageBatch(request.files) {
      HStack(spacing: 8) {
        Label("\(request.files.count) 张图片", systemImage: "photo.on.rectangle")
          .font(.callout).foregroundStyle(Color.studioDetail)
        Spacer()
        if request.files.count > 1 {
          Button("拼图…") { request.export(in: model, pending: pending, output: .collage) }
        } else {
          Button("提取文字…") { request.startReading(in: model, pending: pending) }
        }
        Button("转 PDF…") { request.export(in: model, pending: pending, output: .pdf) }
        Button("转换格式…") { request.export(in: model, pending: pending) }
          .panelHint("缩放图片、转换格式或去除拍摄信息")
      }.disabled(pending || !model.acceptsShelfFiles)
    }
  }

  static func imageBatch(_ files: [URL]) -> Bool {
    !files.isEmpty && files.allSatisfy {
      !$0.hasDirectoryPath && UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true
    }
  }

  var body: some View {
    if model.reading.active {
      ReadingControls(model: model)
    } else if model.imageJob.active {
      ShelfImageControls(job: model.imageJob)
    } else {
      VStack(spacing: 8) {
        ShelfTrashBanner(model: model)
        let origins = model.shelf.fileOrigins()
        if list {
          ClayScroll {
            LazyVStack {
              ForEach(model.shelf.urls, id: \.self) { url in tile(url, folder: origins[url]).clayRow() }
            }
          }
        } else {
          ClayScroll(.horizontal) {
            LazyHStack(spacing: 10) {
              ForEach(model.shelf.urls, id: \.self) { url in
                tile(url, folder: origins[url], reserveFolder: !origins.isEmpty)
              }
            }
          }
        }
        imageActions
        HStack {
          Button(list ? "图标" : "列表") {
            if model.deck.isDefaultPage {
              showList.toggle()
            } else {
              let page = model.deck.current
              model.changeShelf(origin) {
                try $0.edit(name: page.name, pinned: page.pinned, list: !list, color: page.color)
              }
            }
          }.panelHint("切换当前架的视图")
          Button(selected.isEmpty ? "全选" : "取消选择") { selected = selected.isEmpty ? Set(files) : [] }
          Text(selected.isEmpty ? "共 \(model.shelf.urls.count) 项" : "选中 \(files.count) 项").font(
            .caption)
          Spacer()
          if pending { ProgressView().controlSize(.small) }
          Label("拖出", systemImage: "arrow.up.right.square").font(.callout).padding(.horizontal, 10)
            .frame(height: 28).modifier(ClayPlate()).overlay {
              ShelfDrag(model: model, origin: origin, urls: files, accesses: model.shelf.accesses)
            }.opacity(
              files.isEmpty ? 0.45 : 1)
          if model.shelf.nativeContents(files) != nil {
            Button("复制内容") { copyContents(files) }.disabled(pending)
              .panelHint("按顺序复制文字、链接和图片。如需临时文件，请从操作菜单选择复制文件")
          } else {
            let mixed = files.contains {
              model.shelf.accesses[$0]?.content != nil
                || model.shelf.accesses[$0]?.isPromised == true
            }
            Button(mixed ? "复制文件" : "复制") { run(.copy, files) }.disabled(files.isEmpty || pending)
              .panelHint(mixed ? "按文件复制，临时文件在移出或退出后可能失效" : "复制文件")
          }
          Menu("操作") {
            let request = ShelfMenuRequest(model: model, origin: origin, selection: selected)
            ShelfTransferMenu(model: model, origin: origin, urls: Set(files)) {
              selected.removeAll()
            }
            Divider()
            actions(files)
            Divider()
            destinations(request)
            readingCommand(request)
            Button("图片制成 PDF…") { request.export(in: model, pending: pending, output: .pdf) }
            Button("拼图…") { request.export(in: model, pending: pending, output: .collage) }
              .disabled(request.files.count < 2)
            Button("图片缩放、转换与去除拍摄信息…") { request.export(in: model, pending: pending) }
          }.clayMenu().fixedSize().disabled(files.isEmpty || pending)
          Divider().frame(height: 18).padding(.horizontal, 4)
          Button(selected.isEmpty ? "清空此架…" : "移出所选…") {
            removal = ShelfRemoval(model.shelf, selection: selected)
            confirming = true
          }.confirmationDialog(
            "从暂存架移出 \(removal?.targets.count ?? 0) 项？",
            isPresented: $confirming, titleVisibility: .visible, presenting: removal
          ) { request in
            Button("确认移出", role: .destructive) {
              guard model.deck.selected == origin else { return }
              request.apply(to: &model.shelf)
              selected.subtract(request.targets)
            }
          } message: { request in
            if request.includesPromised {
              Text(
                request.includesContent
                  ? "临时文件仅本次可用，移出后可能丢失。文字、图片和链接也会从此架存档移除。请先用「复制到…」导出。"
                  : "临时文件仅本次可用，移出后可能丢失。需要保留时，请先用「复制到…」导出。")
            } else if request.includesContent {
              Text("文字、图片和链接也会从此架的存档移除。若没有其他副本，请先导出。")
            } else {
              Text("仅从暂存架移除，原文件不变。")
            }
          }
        }
      }.disabled(model.shelfTrash.busy || trashPreparation != nil)
        .sheet(item: $trashRequest, onDismiss: finishTrashReview) { request in
          ShelfTrashView(urls: request.urls) {
            trashRequest = nil
          } confirm: {
            guard trashRequest?.id == request.id else { return }
            approvedTrash = request
            trashRequest = nil
          }
        }
        .quickLookPreview($preview.current, in: preview.urls)
        .onChange(of: model.deck.fileRevision) { _, _ in
          if trashRequest != nil || approvedTrash != nil {
            trashRequest = nil
            approvedTrash = nil
            model.say("暂存架内容已变化，请重新核对原件")
          }
        }
        .onChange(of: model.shelf.urls) { _, values in
          selected.formIntersection(values)
          preview.reconcile(model.shelf)
        }
        .onChange(of: model.shelf.missing) { _, missing in
          selected.subtract(missing)
          preview.reconcile(model.shelf)
        }
        .onDisappear {
          trashPreparation?.cancel()
          trashPreparation = nil
          approvedTrash = nil
          trashRequest = nil
          preview = ShelfPreview()
        }
    }
  }
  @ViewBuilder private func destinations(_ request: ShelfMenuRequest) -> some View {
    let unavailable = request.files.isEmpty || pending || !model.acceptsShelfFiles
    Button("打开方式…") { model.openFilesWith(request, pending: pending) }.disabled(unavailable)
    if let sharing = model.shelfSharing {
      Text(sharing.progress)
    } else {
      Menu(request.files.isEmpty ? "分享" : "分享 \(request.files.count) 项") {
    #if !QIQIAO_STORE
        Button("云分享单个文件…") {
          guard request.validate(in: model, pending: pending) else { return }
          model.cloudSharing.show(model, files: request.files, page: request.origin, revision: model.deck.fileRevision)
        }.disabled(request.files.count != 1)
    #endif
        Button("所有系统分享服务…") {
          guard request.validate(in: model, pending: pending) else { return }
          model.chooseSharingService(request.files, pageID: request.origin, revision: model.deck.fileRevision,
            request: request) { model.say($0) }
        }
        Divider()
        if !model.shareReceipts.isEmpty { ShelfReceiptMenu(model: model) }
        ForEach(ShelfShare.allCases, id: \.self) { channel in
          Button(channel.rawValue + "…") { model.shareFiles(request, via: channel, pending: pending) }
        }
      }
      .disabled(unavailable)
    }
  }
  private func toggle(_ url: URL) {
    if !selected.insert(url).inserted { selected.remove(url) }
  }
  // Keep the temporary file alive until its receiver has copied it, even if the
  // shelf is cleared while the item provider is still servicing the drop.
  private func promisedProvider(_ access: ShelfAccess, url: URL) -> NSItemProvider {
    let provider = NSItemProvider()
    guard access.owns(url) else { return provider }
    let type = UTType(filenameExtension: url.pathExtension) ?? .data
    provider.suggestedName = url.lastPathComponent
    provider.registerFileRepresentation(
      forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all
    ) { completion in
      withExtendedLifetime(access) { completion(url, false, nil) }
      return nil
    }
    return provider
  }

  private func removeItem(_ url: URL) {
    guard origin == model.deck.selected, model.shelf.urls.contains(url) else { return }
    let request = ShelfRemoval(model.shelf, selection: [url])
    if request.includesContent || request.includesPromised {
      removal = request
      confirming = true
    } else {
      model.remove(url)
    }
  }

  @ViewBuilder private func tile(_ url: URL, folder: String?, reserveFolder: Bool = false) -> some View {
    let content = model.shelf.accesses[url]?.content
    let promised = model.shelf.accesses[url]?.isPromised == true
    let title = content?.title ?? url.lastPathComponent
    if model.shelf.missing.contains(url) {
      Button {
        model.relink(url)
      } label: {
        Label {
          ShelfFileLabel(title: "重新定位 · " + title, folder: folder, grid: !list, reserveFolder: reserveFolder)
        } icon: { Image(systemName: "exclamationmark.triangle") }
        .frame(maxWidth: list ? .infinity : 102)
      }.help(url.path).contextMenu {
        ShelfTransferMenu(model: model, origin: origin, urls: [url]) { selected.remove(url) }
        Button("移出") { removeItem(url) }
      }
    } else {
      let active = selected.contains(url)
      let persistsContent = model.shelfStorage.enabled && model.shelfStorage.includesContent
      let disposition = ShelfItemDisposition.resolve(
        url: url, access: model.shelf.accesses[url], persistsContent: persistsContent)
      let hint: String =
        switch disposition {
        case .ephemeral:
          title + " · 仅本次可用，请拖到访达或用「复制到…」保存持久副本"
        case .savedCopy:
          title + " · 已随架保存副本，重启仍可读；需要长期文件路径请先「复制到…」"
        case .original:
          url.path + " · 磁盘原件引用"
        }
      let label = [title, folder, disposition.badge].compactMap { $0 }.joined(separator: "，")
      let tile = tileLabel(url, content: content,
        label: ShelfFileLabel(title: title, folder: folder, grid: !list, reserveFolder: reserveFolder),
        disposition: disposition, active: active)
      Group {
        if content == nil && !promised {
          let targets = active ? files : [url]
          tile.overlay {
            ShelfDrag(model: model, origin: origin, urls: targets, accesses: model.shelf.accesses,
              onClick: { toggle(url) }, onDoubleClick: { model.revealFiles([url]) })
          }
        } else {
          tile.onTapGesture(count: 2) { model.revealFiles([url]) }
            .onTapGesture { toggle(url) }
            .onDrag { dragItem(url) }
        }
      }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { toggle(url) }
        .accessibilityAction(named: "快速查看") {
          preview.open(url, in: model.shelf, selection: selected)
        }
        .accessibilityAction(named: "在访达显示") { model.revealFiles([url]) }
        .panelHint(hint)
        .contextMenu { itemMenu(url, active: active, canRelink: content == nil && !promised) }
    }
  }

  private func dragItem(_ url: URL) -> NSItemProvider {

    guard origin == model.deck.selected, model.shelf.urls.contains(url),
      !model.shelf.missing.contains(url)
    else { return NSItemProvider() }
    if let access = model.shelf.accesses[url] {
      if access.isPromised { return promisedProvider(access, url: url) }
      if access.content != nil { return ShelfContentExport.provider(access, url: url) }
    }
    return NSItemProvider(object: url as NSURL)
  }

  private func tileLabel(
    _ url: URL, content: ShelfContent?, label: ShelfFileLabel, disposition: ShelfItemDisposition, active: Bool
  ) -> some View {
    let layout = list ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout())
    return layout {
      if let content {
        ShelfContentIcon(content: content, list: list)
      } else {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(
          width: list ? 20 : 52, height: list ? 20 : 52)
      }
      label
      Text(disposition.badge)
        .font(.caption.bold()).lineLimit(1).fixedSize().padding(.horizontal, 6).padding(.vertical, 2)
        .foregroundStyle(disposition == .ephemeral ? Color.studioAccent : Color.studioDetail)
        .background(
          (disposition == .ephemeral ? Color.honey.opacity(0.22)
            : disposition == .savedCopy ? Color.studioAccent.opacity(0.12)
            : Color.studioDetail.opacity(0.10)),
          in: Capsule()
        )
      if list {
        Spacer()
        if active { Image(systemName: "checkmark.circle.fill") }
      }
    }.frame(width: list ? nil : 112).padding(7).background(
      RoundedRectangle(cornerRadius: 13).fill(active ? Color.honey.opacity(0.24) : Color.clear)
    )
    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(active ? Color.honey : .clear))
    .contentShape(Rectangle())
  }

  @ViewBuilder private func itemMenu(_ url: URL, active: Bool, canRelink: Bool) -> some View {

    ShelfTransferMenu(model: model, origin: origin, urls: Set(active ? files : [url])) {
      selected.removeAll()
    }
    actions([url], single: true)
    if active && files.count > 1 {
      Menu("对所选 " + String(files.count) + " 项执行") { actions(files) }
    }
    Divider()
    let request = ShelfMenuRequest(model: model, origin: origin, selection: selected, clicked: url)
    destinations(request)
    readingCommand(request)
    let single = ShelfMenuRequest(model: model, origin: origin, selection: [url])
    Button("导出此图片副本…") { single.export(in: model, pending: pending) }
      .disabled(single.files.isEmpty || pending || !model.acceptsShelfFiles)
    if canRelink { Button("重新定位…") { model.relink(url) } }
    Button("从暂存架移出") { removeItem(url) }

  }
}

struct ShelfContentIcon: View {
  let content: ShelfContent
  let list: Bool
  @State private var thumbnail: CGImage?

  var body: some View {
    let edge: CGFloat = list ? 20 : 52
    Group {
      if let thumbnail {
        Image(decorative: thumbnail, scale: 2).resizable().scaledToFit()
          .clipShape(RoundedRectangle(cornerRadius: list ? 4 : 9))
          .overlay(RoundedRectangle(cornerRadius: list ? 4 : 9).strokeBorder(Color.studioLine, lineWidth: 0.5))
      } else {
        Image(systemName: content.symbol)
          .font(.system(size: list ? 15 : 26, weight: .semibold, design: .rounded))
          .foregroundStyle(color)
          .frame(width: edge, height: edge)
          .background {
            if !list {
              RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(color.opacity(0.10))
            }
          }
      }
    }
    .frame(width: edge, height: edge)
    .task {
      guard case .png(let bytes) = content, thumbnail == nil else { return }
      let image = await Self.render(bytes)
      if !Task.isCancelled { thumbnail = image }
    }
  }

  private var color: Color {
    switch content {
    case .link: .blue
    case .text: .honey
    case .png: .green
    }
  }

  @concurrent private static func render(_ bytes: Data) async -> CGImage? {
    guard !Task.isCancelled, let source = CGImageSourceCreateWithData(bytes as CFData, nil)
    else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(
      source, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: 104,
      ] as CFDictionary)
  }
}
