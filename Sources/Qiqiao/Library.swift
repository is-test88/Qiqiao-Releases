import AppKit
import CoreServices
import SwiftUI

enum Module: String, CaseIterable {
  case bar = "菜单栏"
  case paste = "剪贴板"
  case capture = "截图"
  case awake = "保持唤醒"
  case shelf = "暂存架"
  case mouse = "鼠标增强"
  case windows = "窗口切换"
}
struct Clip: Identifiable, Codable, Sendable {
  typealias Part = [String: Data]
  fileprivate(set) var id = UUID()
  private(set) var created = Date()
  @ClipPayload var parts: [Part]
  var contentKey: ClipPayload { _parts }
  var compactText: SheetBlocks? { _parts.text }
  var partCount: Int { compactText == nil ? parts.count : 1 }
  let title: String
  let source: String
  let size: Int
  var nickname: String?
  var cardName: String { nickname ?? (source.isEmpty ? "未知来源" : source) }
  var validNickname: Bool {
    guard let nickname else { return true }
    return !nickname.isEmpty && nickname.count <= 80 && nickname.utf8.count <= 512
      && nickname.rangeOfCharacter(from: .controlCharacters) == nil
  }
  var pinned = false { didSet { if !pinned { boardID = nil; explicitStar = nil } } }
  var boardID: UUID?
  // Earlier versions pinned every filed clip. Only standalone pins imply a legacy star.
  var explicitStar: Bool?
  var starred: Bool {
    get { pinned && (explicitStar ?? (boardID == nil)) }
    set {
      if newValue { pinned = true }
      else if boardID == nil { pinned = false }
      explicitStar = newValue ? true : nil
    }
  }
  mutating func fileKeepingStar(in board: UUID?) {
    let wasStarred = starred
    pinned = true
    boardID = board
    explicitStar = wasStarred ? true : nil
  }
  func replacing(parts: [Part], title: String, size: Int) -> Clip {
    var copy = Clip(parts: parts, title: title, source: source, size: size)
    copy.nickname = nickname
    copy.id = id
    copy.created = created
    copy.pinned = pinned
    copy.boardID = boardID
    copy.explicitStar = explicitStar
    return copy
  }
  var ordinaryDeadline: Date { HistoryLifetime.active.deadline(created) }
  var expires: Date? { pinned || HistoryLifetime.active == .unlimited ? nil : ordinaryDeadline }
  func expired(at now: Date) -> Bool { expires.map { $0 <= now } ?? false }
  static let supported: [NSPasteboard.PasteboardType] = [
    .string, .fileURL, .URL, .rtf, .html, .png, .tiff, .color,
  ]
  // Advertise rich, file, and lossless image flavors in a deterministic priority
  // order so chat apps (WeChat/WeCom/Feishu), editors (Word/Figma), and terminals
  // always see the richest payload first instead of a randomized Dictionary order.
  static let preferredWriteOrder: [NSPasteboard.PasteboardType] = [
    .fileURL, .png, .tiff, .rtf, .html, .URL, .color, .string,
  ]
  // Persist only bounded components. Never forward an archive supplied by another app.
  static let nativeColorTag = "local.qiqiao.srgb8.v1"
  static func nativeColorPart(_ rgba: Data) -> Part? {
    guard let color = NativeClipColor(rgba: rgba) else { return nil }
    return [nativeColorTag: rgba, NSPasteboard.PasteboardType.string.rawValue: Data(color.hex.utf8)]
  }
  static func validColorPart(_ part: Part) -> Bool {
    guard part[NSPasteboard.PasteboardType.color.rawValue] == nil,
      part["NSColor pasteboard type"] == nil else { return false }
    guard let rgba = part[nativeColorTag] else { return true }
    guard part.count == 2, let color = NativeClipColor(rgba: rgba),
      let text = part[NSPasteboard.PasteboardType.string.rawValue] else { return false }
    return text.elementsEqual(color.hex.utf8)
  }
  // NSData.bytes stays valid for the lifetime of this immutable snapshot.
  // Only its final release can occur on a different queue.
  private struct PasteboardStorage: @unchecked Sendable {
    let data: NSData
  }

  // The pasteboard service can take page-backed dispatch data without an
  // extra serialized copy. Snapshot only whole, aligned pages of this
  // process's immutable value. The last partial page is fresh zeroed memory
  // so adjacent bytes from the original allocation never leave the app.
  private static func pageSnapshot(_ value: NSData) -> NSData? {
    let page = Int(getpagesize()), size = value.length
    let full = size / page * page
    guard full > 0, Int(bitPattern: value.bytes) % page == 0,
      let memory = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
      memory != MAP_FAILED else { return nil }
    guard mach_vm_copy(mach_task_self_, mach_vm_address_t(UInt(bitPattern: value.bytes)),
      mach_vm_size_t(full), mach_vm_address_t(UInt(bitPattern: memory))) == KERN_SUCCESS else {
      munmap(memory, size)
      return nil
    }
    if full < size { (memory + full).copyMemory(from: value.bytes + full, byteCount: size - full) }
    let bytes = UnsafeRawBufferPointer(start: memory, count: size)
    let buffer = DispatchData(bytesNoCopy: bytes, deallocator: .unmap)
    guard let snapshot = (buffer as AnyObject) as? NSData, snapshot.length == size else { return nil }
    return snapshot
  }

  /// AppKit otherwise makes a second large allocation when converting Swift
  /// Data to dispatch data for the pasteboard service. Keep the contents eager
  /// so the receiver can still paste after the window or the app has closed.
  static func pasteboardBytes(_ data: Data) -> NSData {
    let owner = PasteboardStorage(data: data as NSData)
    guard data.count >= 256 * 1024 else { return owner.data }
    if let snapshot = pageSnapshot(owner.data) { return snapshot }
    let bytes = UnsafeRawBufferPointer(start: owner.data.bytes, count: owner.data.length)
    let buffer = DispatchData(bytesNoCopy: bytes, deallocator: .custom(nil) {
      withExtendedLifetime(owner) {}
    })
    guard let bridged = (buffer as AnyObject) as? NSData, bridged.length == data.count else { return owner.data }
    return bridged
  }

  // Keep the bridge at the Objective-C call. A Swift Data return value
  // loses the dispatch backing, including in optimized builds.
  static func put(_ data: Data, as type: NSPasteboard.PasteboardType, on item: NSPasteboardItem) -> Bool {
    item.setData(pasteboardBytes(data) as Data, forType: type)
  }

  @MainActor static func put(_ data: Data, as type: NSPasteboard.PasteboardType, on board: NSPasteboard) -> Bool {
    board.setData(pasteboardBytes(data) as Data, forType: type)
  }

  @MainActor static func writer(
    for part: Part, order: [NSPasteboard.PasteboardType]? = nil
  ) -> NSPasteboardItem? {
    guard !part.isEmpty, validColorPart(part) else { return nil }
    let item = NSPasteboardItem()
    if let packed = part[SheetBlocks.tag] {
      guard part.count == 1, let bytes = SheetBlocks(packed)?.unpack(),
        put(bytes, as: .string, on: item) else { return nil }
      return item
    }
    if let rgba = part[nativeColorTag] {
      guard let data = NativeClipColor(rgba: rgba)?.encoded(),
        item.setData(data, forType: .color) else { return nil }
    }
    let types: [NSPasteboard.PasteboardType]
    if let order {
      types = order
    } else {
      let preferred = Set(preferredWriteOrder.map(\.rawValue))
      let extras = part.keys.filter { !preferred.contains($0) && $0 != nativeColorTag }
        .sorted().map { NSPasteboard.PasteboardType($0) }
      types = preferredWriteOrder + extras
    }
    for type in types where type.rawValue != nativeColorTag {
      guard let data = part[type.rawValue] else { continue }
      guard put(data, as: type, on: item) else { return nil }
    }
    return item
  }

  static func normalizeFileURL(_ data: Data) -> Data? {
    guard data.count <= 16 * 1024, let raw = String(data: data, encoding: .utf8),
      raw.hasPrefix("file:///.file/id="),
      let url = URL(string: raw, encodingInvalidCharacters: false), url.isFileURL
    else { return nil }
    let resolved = (CFURLCreateFilePathURL(nil, url as CFURL, nil)?.takeRetainedValue() as URL?)
      ?? url.standardizedFileURL
    guard !resolved.absoluteString.hasPrefix("file:///.file/id=") else { return nil }
    return resolved.absoluteString.data(using: .utf8)
  }
  static func isMarkedPrivateOrTransient(_ tags: [String]) -> Bool {
    tags.contains { tag in
      ["transient", "concealed", "autogenerated", "password", "org.nspasteboard.sourcetype.secret"]
        .contains { tag.lowercased().contains($0) }
    }
  }
  static func allowsTags(_ tags: [String], scope: ClipRecordingScope = ClipRecordingScope.active) -> Bool {
    switch scope {
    case .allReadable: return true
    case .skipMarked: return !isMarkedPrivateOrTransient(tags)
    }
  }
  static func safe(_ tags: [String]) -> Bool {
    !isMarkedPrivateOrTransient(tags)
  }
  private static let tsv = NSPasteboard.PasteboardType("public.tab-separated-values-text")
  private static let utf16 = NSPasteboard.PasteboardType("public.utf16-plain-text")
  private static let externalUTF16 = NSPasteboard.PasteboardType("public.utf16-external-plain-text")

  // AppKit may advertise synthesized UTF-8 even when the raw pasteboard only
  // contains UTF-16. Read the original flavor if the UTF-8 lookup misses.
  private static func sheetText(_ board: NSPasteboard, types: [NSPasteboard.PasteboardType],
                                limit: Int) -> Data? {
    var reference: Pasteboard?
    var identifier: PasteboardItemID?
    guard PasteboardCreate(board.name.rawValue as CFString, &reference) == noErr,
      let reference, PasteboardGetItemIdentifier(reference, 1, &identifier) == noErr,
      let identifier else { return nil }
    for type in [NSPasteboard.PasteboardType.string, tsv, utf16, externalUTF16] where types.contains(type) {
      var buffer: CFData?
      guard PasteboardCopyItemFlavorData(reference, identifier, type.rawValue as CFString,
        &buffer) == noErr, let buffer else { continue }
      guard CFDataGetLength(buffer) <= limit else { return nil }
      let data = sheetBytes(buffer)
      if type == .string || type == tsv { return data }
      let encoding: String.Encoding = type == externalUTF16 ? .utf16 : .utf16LittleEndian
      guard let text = String(data: data, encoding: encoding), text.utf8.count <= limit else { return nil }
      return Data(text.utf8)
    }
    return nil
  }

  private static func sheetBytes(_ buffer: CFData) -> Data {
    // Bridge-free, read-only view for the packer. A CFData -> Data cast here
    // copies the whole sheet before compression on macOS.
    let count = CFDataGetLength(buffer)
    guard count > 0, let bytes = CFDataGetBytePtr(buffer) else { return Data() }
    return Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: count,
      deallocator: .custom { _, _ in withExtendedLifetime(buffer) {} })
  }

  // Inspect only advertised identifiers. During a fast app switch the foreground
  // process may already have changed by the time the poll sees the copy.
  private static func isSheet(_ source: String, _ board: NSPasteboard) -> Bool {
    if ["com.microsoft.excel", "com.apple.iwork.numbers"].contains(source.lowercased()) {
      return true
    }
    return board.types?.contains {
      // A tabular provider can outlive its source window and offer no private
      // Excel tags. Never request its rich previews just to identify the grid.
      if $0 == tsv { return true }
      let tag = $0.rawValue.lowercased()
      return tag.hasPrefix("com.microsoft.excel.") || tag.hasPrefix("com.microsoft.biff")
        || tag == "org.openxmlformats.spreadsheetml.sheet"
    } == true
  }

  // An empty list means that the owner cleared the board but hasn't published yet.
  // nil means rejected. Never retry a rejected generation or publish a partial copy.
  static func payload(_ board: NSPasteboard, version: Int, sourceID: String = "",
                      scope: ClipRecordingScope = ClipRecordingScope.active) -> [Part]? {
    guard board.changeCount == version else { return nil }
    guard let items = board.pasteboardItems, !items.isEmpty else { return [] }
    guard items.count <= 64, items.allSatisfy({ allowsTags($0.types.map(\.rawValue), scope: scope) }) else { return nil }
    // A range can advertise several expensive lazy renderings of the same cells.
    // Select a complete TSV representation before asking the owner for any of them.
    let sheet = items.count == 1 && isSheet(sourceID, board)
    var parts: [Part] = []
    var remaining = 16 * 1024 * 1024
    for item in items {
      let types = item.types
      if types.contains(.color),
        supported.contains(where: { $0 != .color && $0 != .string && types.contains($0) }) {
        return nil
      }
      var part: Part = [:]
      var gridFallback: Part?
      let alternateText = items.count == 1 && !types.contains(.color) && !types.contains(.fileURL)
        && types.contains { $0 == tsv || $0 == utf16 || $0 == externalUTF16 }
      for type in supported where types.contains(type) || (type == .string && alternateText) {
        guard board.changeCount == version else { return nil }
        let value = (sheet || (alternateText && !types.contains(.string))) && type == .string
          ? sheetText(board, types: types, limit: SheetBlocks.maxInput) : item.data(forType: type)
        // A suite may publish only plain text and a huge HTML rendering.
        // After a switch the foreground bundle ID may already be the paste target.
        if type == .string, let value, items.count == 1,
          !types.contains(.fileURL), !types.contains(.URL), !types.contains(.color),
          SheetBlocks.prefersText(value), sheet || SheetBlocks.looksLikeGrid(value) {
          // Narrow ranges can resemble ordinary formatted text. Keep all
          // representations when they fit, falling back to complete text only.
          if sheet || value.count > remaining || SheetBlocks.looksLikeGrid(value, minimumTabs: 3) {
            if let packed = SheetBlocks.pack(value) {
              return board.changeCount == version ? [[SheetBlocks.tag: packed]] : nil
            }
            guard value.count <= remaining, String(validating: value, as: UTF8.self) != nil,
              board.changeCount == version else { return nil }
            return [[type.rawValue: value]]
          }
          gridFallback = [type.rawValue: value]
        }
        guard var data = value, data.count <= remaining,
          type != .color || data.count <= 65536 else {
          guard let gridFallback, let text = gridFallback[NSPasteboard.PasteboardType.string.rawValue],
            String(validating: text, as: UTF8.self) != nil, board.changeCount == version else { return nil }
          return [gridFallback]
        }
        if type == .fileURL, let normalized = normalizeFileURL(data), normalized.count <= remaining {
          data = normalized
        }
        remaining -= data.count
        part[type.rawValue] = data
      }
      guard !part.isEmpty else { return nil }
      parts.append(part)
    }
    return board.changeCount == version ? parts : nil
  }

  // A delayed provider may synchronously render RTF, HTML or TIFF. Serialize requests
  // off the UI thread and keep AppKit objects on the queue that obtained them.
  private static let reader = DispatchQueue(label: "local.qiqiao.clip-reader", qos: .utility)
  static func observe(name: String, version: Int, sourceID: String = "",
                      scope: ClipRecordingScope = ClipRecordingScope.active) async -> [Part]? {
    await withCheckedContinuation { continuation in
      reader.async {
        let parts = autoreleasepool {
          let board = NSPasteboard(name: .init(name))
          guard board.changeCount == version else { return [Part]?.none }
          if isSheet(sourceID, board), let binary = Bundle.main.executableURL, binary.lastPathComponent == "Qiqiao" {
            return isolatedSheet(binary, name: name, version: version)
          }
          return payload(board, version: version, sourceID: sourceID, scope: scope)
        }
        continuation.resume(returning: parts)
      }
    }
  }

  @MainActor static func read(_ board: NSPasteboard, source: String,
                              scope: ClipRecordingScope = ClipRecordingScope.active) -> Clip? {
    guard let parts = payload(board, version: board.changeCount, scope: scope) else { return nil }
    return assemble(parts, source: source)
  }

  @MainActor static func assemble(_ raw: [Part], source: String) -> Clip? {
    guard !raw.isEmpty else { return nil }
    var parts = raw
    for i in parts.indices {
      guard let bytes = parts[i][NSPasteboard.PasteboardType.color.rawValue] else { continue }
      let key = NSPasteboard.PasteboardType.string.rawValue
      guard let value = NativeClipColor.read(bytes), let color = nativeColorPart(value.rgba),
        parts[i][key] == nil || parts[i][key] == color[key] else { return nil }
      parts[i] = color
    }
    let size = parts.reduce(0) { total, part in total + part.values.reduce(0) { $0 + $1.count } }
    guard size <= 16 * 1024 * 1024 else { return nil }
    let first = parts[0]
    let textTypes: [NSPasteboard.PasteboardType] = [.string, .fileURL, .URL]
    let preview = textTypes.lazy.compactMap { first[$0.rawValue] }.first
      ?? first[SheetBlocks.tag].flatMap { SheetBlocks($0)?.block(0) }
    // Bound even a single grapheme with thousands of combining marks.
    let image = first[NSPasteboard.PasteboardType.png.rawValue] != nil
      || first[NSPasteboard.PasteboardType.tiff.rawValue] != nil
    let text = preview.map { String(decoding: $0.prefix(4096), as: UTF8.self) }
      ?? (image ? "图片" : "富文本")
    return Clip(parts: parts,
      title: Self.titlePrefix(count: parts.count) + String(text.prefix(180)),
      source: source, size: size)
  }
  static func titlePrefix(count: Int) -> String { count > 1 ? "\(count) 项　" : "" }

  @MainActor func restore(to board: NSPasteboard) -> Bool {
    restoreVersion(to: board) != nil
  }
  var hasTextRepresentation: Bool {
    compactText != nil || parts.allSatisfy {
      $0[SheetBlocks.tag] != nil || $0[NSPasteboard.PasteboardType.string.rawValue] != nil
        || $0[NSPasteboard.PasteboardType.URL.rawValue] != nil
    }
  }
  var plainText: String? {
    _parts.resolved.flatMap(Self.decodeText)
  }
  private static func decodeText(_ parts: [Part]) -> String? {
    let strings = parts.compactMap { part in
      (part[SheetBlocks.tag].flatMap { SheetBlocks($0)?.unpack() } ?? part[NSPasteboard.PasteboardType.string.rawValue]
        ?? part[NSPasteboard.PasteboardType.URL.rawValue]).flatMap {
          String(data: $0, encoding: .utf8)
        }
    }
    if parts.count == 1 { return strings.first }
    return strings.count == parts.count ? strings.joined(separator: "\n") : nil
  }
  @MainActor static func writePlain(_ text: String, to board: NSPasteboard) -> Int? {
    let version = board.clearContents()
    return board.setString(text, forType: .string) && board.changeCount == version ? version : nil
  }
  // Capture ownership at clear time. Sampling after writing could adopt another app's copy.
  @MainActor func restoreVersion(to board: NSPasteboard, plainOnly: Bool = false) -> Int? {
    guard let parts = _parts.resolved, !parts.isEmpty, parts.allSatisfy(Self.validColorPart) else { return nil }
    if plainOnly && sheetBlocks == nil {
      guard let text = Self.decodeText(parts) else { return nil }
      return Self.writePlain(text, to: board)
    }
    var items: [NSPasteboardItem] = []
    for part in parts {
      guard let item = Self.writer(for: part) else { return nil }
      items.append(item)
    }
    let version = board.clearContents()
    return board.writeObjects(items) && board.changeCount == version ? version : nil
  }
}
struct History {
  static let capacity = 10_000
  static let byteLimit = 64 * 1024 * 1024
  var entries: [Clip] = []
  var boards: [ClipBoard] = []
  var nearCapacity: Bool {
    if entries.count >= Self.capacity * 9 / 10 { return true }
    var remaining = Self.byteLimit * 9 / 10
    for clip in entries {
      remaining -= clip.size
      if remaining <= 0 { return true }
    }
    return false
  }
  mutating func add(_ clip: Clip) -> Bool {
    var next = entries
    var item = clip
    if let i = next.firstIndex(where: { $0.size == clip.size && $0.contentKey == clip.contentKey }) {
      item.id = next[i].id
      let old = next.remove(at: i)
      item.pinned = old.pinned
      item.boardID = old.boardID
      item.explicitStar = old.explicitStar
      item.nickname = old.nickname ?? item.nickname
    }
    next.insert(item, at: 0)
    var bytes = next.reduce(0) { $0 + $1.size }
    // A large incoming item can displace thousands of ordinary entries interleaved
    // with favorites. Find the cutoff once, then compact the suffix in one pass.
    var cutoff = next.endIndex
    var count = next.count
    while count > Self.capacity || bytes > Self.byteLimit {
      guard cutoff > 1 else { return false }
      cutoff -= 1
      if !next[cutoff].pinned {
        bytes -= next[cutoff].size
        count -= 1
      }
    }
    if cutoff < next.endIndex {
      let favorites = next[cutoff...].filter(\.pinned)
      next.replaceSubrange(cutoff..., with: favorites)
    }
    entries = next
    return true
  }
}
struct Shelf {
  var urls: [URL] = [] {
    didSet {
      guard urls.count <= oldValue.count, !accesses.isEmpty else { return }
      let retained = Set(urls)
      accesses = accesses.filter { retained.contains($0.key) }
    }
  }
  var missing: Set<URL> = []
  var accesses: [URL: ShelfAccess] = [:]
  struct Intake {
    var added = 0
    var unavailable = 0
  }
  mutating func insert(_ incoming: [URL]) -> Int { receive(incoming).added }
  mutating func receive(_ incoming: [URL], retained: [URL: ShelfAccess] = [:]) -> Intake {
    var result = Intake()
    var known = Set(urls)
    for url in incoming {
      guard url.isFileURL else {
        result.unavailable += 1
        continue
      }
      let key = url.standardizedFileURL
      let fresh = !known.contains(key)
      guard fresh || missing.contains(key) else { continue }
      let access: ShelfAccess?
      do { access = try retained[key] ?? ShelfAccess.intake(url) }
      catch {
        result.unavailable += 1
        continue
      }
      guard access?.content != nil || !ShelfScratch.isTemporary(key),
        access?.isPromised == true || !ShelfLink.referencesPromise(key),
        FileManager.default.isReadableFile(atPath: key.path) else {
        result.unavailable += 1
        continue
      }
      if fresh {
        urls.append(key)
        known.insert(key)
      }
      missing.remove(key)
      accesses[key] = access
      result.added += 1
    }
    return result
  }
  enum Replacement { case updated, conflict, unavailable }
  mutating func replace(_ old: URL, with url: URL) -> Replacement {
    guard let index = urls.firstIndex(of: old), url.isFileURL, !ShelfScratch.isTemporary(url),
      !ShelfLink.referencesPromise(url) else { return .unavailable }
    let key = url.standardizedFileURL
    guard key == old || !urls.contains(key) else { return .conflict }
    let access: ShelfAccess?
    do { access = try ShelfAccess.intake(url) }
    catch { return .unavailable }
    guard FileManager.default.isReadableFile(atPath: key.path) else { return .unavailable }
    urls[index] = key
    missing.remove(old)
    accesses[key] = access ?? accesses[key]
    return .updated
  }
  mutating func mergeSession(_ session: Shelf) {
    var known = Set(urls)
    for url in session.urls {
      let fresh = known.insert(url).inserted
      if fresh { urls.append(url) }
      if session.missing.contains(url) {
        if fresh { missing.insert(url) }
      } else {
        missing.remove(url)
        if let access = session.accesses[url] { accesses[url] = access }
      }
    }
  }
}
@MainActor @Observable final class Model {
  let issueComposer = IssueComposer()
  var tab: Module = .shelf
  var query = "" {
    didSet { if oldValue.isEmpty && !query.isEmpty { leaveReading() } }
  }
  private func leaveReading() {
    guard reading.active else { return }
    let interrupted = reading.task != nil
    reading.close()
    if interrupted { say("已取消识别") }
  }
  let reading = ReadingSession()
  let toolNotice = ShotResultPanel()
  let shotResult = ShotResultPanel()
  let imageJob = ShelfImageJob()
  let shelfStorage = Retention(.shelf)
  let shelfActions: ShelfActions
  let shelfActionRunner = ShelfActionRunner()
  let shelfTrash = ShelfTrashSession()
    #if !QIQIAO_STORE
  let cloudSharing = CloudSharing()
    #endif
  var shelfSharing: ShelfSharing?
  var shareReceipts: [ShelfShareReceipt] = []
  enum ShelfPreferences { case triggers, exclusions, autoHide, watch, actions }
  var shelfPreferences: ShelfPreferences?
  let shelfAutoHide: ShelfAutoHide = {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        let defaults = UserDefaults(suiteName: "local.qiqiao.fixture." + UUID().uuidString)!
        if CommandLine.arguments.contains("--retract-enabled") {
          defaults.setVolatileDomain(["shelf.autoHide.afterCopy.v1": true, "shelf.autoHide.delay.v1": 60], forName: UserDefaults.argumentDomain)
        }
        return ShelfAutoHide(defaults: defaults)
      }
    #endif
    return ShelfAutoHide()
  }()
  let shelfTriggers: ShelfTriggerSettings = {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        let defaults = UserDefaults(suiteName: "local.qiqiao.fixture." + UUID().uuidString)!
        if CommandLine.arguments.contains("--trigger-exclusions") {
          defaults.setVolatileDomain(["shelf.trigger.exclusions.v1": ["example.reader", "example.canvas", "example.studio", "example.notes"]], forName: UserDefaults.argumentDomain)
        } else if CommandLine.arguments.contains("--trigger-enabled") {
          defaults.setVolatileDomain(["shelf.trigger.shift.v1": true, "shelf.trigger.shake.v1": true,
            "shelf.trigger.corner.v1": 2, "shelf.trigger.notch.v1": true], forName: UserDefaults.argumentDomain)
        }
        return ShelfTriggerSettings(defaults: defaults)
      }
    #endif
    return ShelfTriggerSettings()
  }()
  let clipMCP = ClipMCP()
  let clipMigration = ClipMigration()
  let clipExchange = ClipExchange()
  let historyStorage: Retention
  init(historyStore: Vault? = nil, clipDefaults: UserDefaults = .standard,
       menuDefaults: UserDefaults = .standard, shelfActions: ShelfActions? = nil,
       launchOptions: LaunchOptions? = nil) {
    var menu = menuDefaults
    var options = launchOptions
    var preferences = clipDefaults
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        // An injected LaunchOptions may still refer to the user’s persistent suite.
        options = nil
        menu = UserDefaults(suiteName: UUID().uuidString)!
        preferences = UserDefaults(suiteName: UUID().uuidString)!
        let damaged = CommandLine.arguments.contains("--clip-damaged")
        preferences.setVolatileDomain(["clipExcluded.v1": damaged ? ["invalid/path"] :
          ["example.reader", "example.canvas", "example.studio", "example.notes"]],
          forName: UserDefaults.argumentDomain)
      }
    #endif
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") && CommandLine.arguments.contains("--action-damaged") {
        let suite = "local.qiqiao.fixture." + UUID().uuidString
        let broken = UserDefaults(suiteName: suite)!
        broken.set(Data([0xff]), forKey: ShelfActions.key)
        self.shelfActions = ShelfActions(defaults: broken)
        broken.removePersistentDomain(forName: suite)
      } else {
        self.shelfActions = shelfActions ?? ShelfActions(defaults: menu)
      }
    #else
      self.shelfActions = shelfActions ?? ShelfActions(defaults: menu)
    #endif
    self.menuDefaults = menu
    self.clipDefaults = preferences
    recordingScope = ClipRecordingScope.load(preferences)
    recordingScopeConfirmed = ClipRecordingScope.isConfirmed(preferences)
    divider = BarDivider(defaults: menu)
    launch = options ?? LaunchOptions(defaults: menu)
    updater = UpdateController(defaults: menu)
    useBarPopover = menu.bool(forKey: "bar.popover.v1")
    statusClick = StatusClick.load(menu).menuBarChoice
    exclusions = ShelfExclusions(defaults: preferences, clipboard: true)
    historyStorage = Retention(.history, store: historyStore)
    exclusions.changed = { [weak self] in self?.skipPendingCopy(); self?.clipMCP.invalidate() }
  }
  @ObservationIgnored private var expiry: Task<Void, Never>?
  @ObservationIgnored private var deadline: Date?
  private func scheduleExpiry() {
    let policy = HistoryLifetime.active
    let next = policy == .unlimited ? nil : history.entries.lazy.filter { !$0.pinned }
      .map { policy.deadline($0.created) }.min()
    guard next != deadline else { return }
    deadline = next
    expiry?.cancel()
    expiry = nil
    guard let next else { return }
    expiry = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(max(0, min(30 * 86400, next.timeIntervalSinceNow))))
      } catch { return }
      guard !Task.isCancelled else { return }
      self?.expireHistory()
    }
  }
  func expireHistory(at now: Date = Date()) {
    expiry?.cancel()
    deadline = nil
    if history.entries.contains(where: { $0.expired(at: now) }) {
      history.entries.removeAll { $0.expired(at: now) }
    } else {
      scheduleExpiry()
    }
  }
  var editingShelfName = false
  var floatShelf: (UUID) -> Void = { _ in }
  var pruneShelves: () -> Void = {}
  var contentTask: Task<Void, Never>?
  var contentPage: UUID?
  var promiseProgress: Int?
  var shelfIntakeIssue: String?
  @ObservationIgnored var promiseID: UUID?
  let folderWatch = FolderWatch()
  @ObservationIgnored var terminationPending = false
  @ObservationIgnored private(set) var shelfSelectionRevision = UUID()
  var deck = ShelfDeck() {
    didSet {
      if oldValue.selected != deck.selected { shelfSelectionRevision = UUID() }
      shelfStorage.update(self)
      if let contentPage, !deck.pages.contains(where: { $0.id == contentPage }) {
        contentTask?.cancel()
      }
      folderWatch.prune(deck)
      pruneShelves()
    }
  }
  var shelf: Shelf {
    get { deck.shelf }
    set { deck.shelf = newValue }
  }
  var alwaysPlain = PasteFormat.load() {
    didSet { PasteFormat.save(alwaysPlain) }
  }
  var queue = PasteQueue()
  var collectingCopies = false
  let clipSearch = ClipSearch()
  let imageTextIndex = ClipImageTextIndex()
  private(set) var imageTexts: [UUID: String] = [:]
  @ObservationIgnored private var indexing: Task<Void, Never>?
  @ObservationIgnored private var ocrSyncTask: Task<Void, Never>?
  @ObservationIgnored private var imageInputs: [UUID: Data] = [:]
  private(set) var historyGeneration = 0

  private func refreshSearch() {
    historyGeneration &+= 1
    let gen = historyGeneration, entries = history.entries, texts = imageTexts
    indexing?.cancel()
    indexing = Task(priority: .utility) { [clipSearch] in
      await clipSearch.replaceHistory(entries, generation: gen, texts: texts)
    }
  }

  func historyPage(
    _ request: ClipRequest, newestFirst: Bool = false,
    onFirstMatches: (@MainActor (ClipPage) -> Void)? = nil
  ) async -> ClipPage? {
    // Browsing must remain independent of an in-flight text index.
    if !request.text.isEmpty { await indexing?.value }
    guard !Task.isCancelled, request.generation == historyGeneration else { return nil }
    func result() async -> ClipPage? {
      let page = await clipSearch.page(request, entries: history.entries)
      guard newestFirst, let page else { return page }
      // Keep all visible picker results in recency order, including pins.
      return ClipPage(request: request, offsets: page.offsets.sorted(),
                      removable: page.removable, sources: page.sources)
    }
    guard let onFirstMatches, !request.text.isEmpty, history.entries.count > 256 else {
      return await result()
    }
    // Give a warm lookup one display frame. A cold phonetic lookup can
    // then show its first exact matches while the full pass is still busy.
    // A new keystroke cancels the short scan independently of the index.
    let first = Task {
      do { try await Task.sleep(for: .milliseconds(17)) } catch { return }
      guard !Task.isCancelled, request.generation == historyGeneration,
        let page = await ClipSearch.firstMatches(
          request, entries: history.entries, texts: imageTexts, newestFirst: newestFirst),
        !Task.isCancelled, request.generation == historyGeneration else { return }
      onFirstMatches(page)
    }
    defer { first.cancel() }
    return await withTaskCancellationHandler {
      await result()
    } onCancel: { first.cancel() }
  }

  private func syncImages() {
    var inputs = [UUID: Data]()
    var images = [Clip]()
    for clip in history.entries {
      guard let data = ClipImageTextIndex.imageData(for: clip) else { continue }
      inputs[clip.id] = data
      images.append(clip)
    }
    // A burst of plain text copies or a pin change must not cancel and
    // restart Vision, retain unrelated history payloads or requeue the batch.
    guard inputs != imageInputs else { return }
    imageTexts = imageTexts.filter { id, _ in
      inputs[id] != nil && inputs[id] == imageInputs[id]
    }
    imageInputs = inputs
    ocrSyncTask?.cancel()
    ocrSyncTask = Task(priority: .background) { [weak self, imageTextIndex, images] in
      _ = await imageTextIndex.sync(entries: images) { [weak self] batch in
        guard !Task.isCancelled, let self, self.imageInputs == inputs else { return }
        let merged = self.imageTexts.merging(batch) { _, latest in latest }
        guard merged != self.imageTexts else { return }
        self.imageTexts = merged
        self.refreshSearch()
      }
    }
  }

  func imageText(for clip: Clip) -> String? {
    imageTexts[clip.id]
  }

  func imageTextSnippet(for clip: Clip, query: String) -> String? {
    guard let text = imageTexts[clip.id] else { return nil }
    return ClipImageTextSnippet.excerpt(in: text, query: query)
  }

  func copyImageText(_ clip: Clip) {
    guard let input = ClipImageTextIndex.imageData(for: clip), imageInputs[clip.id] == input else { return }
    if let cached = imageTexts[clip.id], !cached.isEmpty {
      if let version = Clip.writePlain(cached, to: .general) {
        markCopy(version: version)
        say("已复制图中文字")
      }
      return
    }
    let original = NSPasteboard.general.changeCount
    Task { [weak self, imageTextIndex] in
      let recognized = await imageTextIndex.read(clip)
      guard let self, imageInputs[clip.id] == input else { return }
      guard let recognized, !recognized.isEmpty else {
        say("未识别到文字")
        return
      }
      if imageTexts[clip.id] != recognized {
        imageTexts[clip.id] = recognized
        refreshSearch()
      }
      guard NSPasteboard.general.changeCount == original else {
        say("剪贴板已变化，请重新复制图中文字")
        return
      }
      if let version = Clip.writePlain(recognized, to: .general) {
        markCopy(version: version)
        say("已提取并复制图中文字")
      }
    }
  }
  var clipEditor: ClipEditor? {
    didSet {
      // A context menu can outlive the source record.
      if clipEditor?.valid(in: history) == false { clipEditor = nil }
    }
  }
  var history = History() {
    didSet {
      if let board = clipExchange.running {
        let current = Set(history.entries.lazy.filter { $0.boardID == board.id }.map(\.id))
        if !history.boards.contains(board) || oldValue.entries.contains(where: {
          $0.boardID == board.id && !current.contains($0.id)
        }) { clipExchange.stop() }
      }
      if clipEditor?.valid(in: history) == false { clipEditor = nil }
      scheduleExpiry()
      clipMCP.invalidate()
      syncImages()
      refreshSearch()
      queue.reconcile(history.entries)
      historyStorage.update(self)
    }
  }
  @ObservationIgnored private var clipDefaults: UserDefaults
  @ObservationIgnored private var recordingDefaults: UserDefaults?
  private static let pausedKey = "history.paused.v1"
  private static let resumeKey = "history.resumeAt.v1"
  private(set) var recordingScope: ClipRecordingScope = .skipMarked
  private(set) var recordingScopeConfirmed: Bool = true

  func setRecordingScope(_ scope: ClipRecordingScope) {
    recordingScope = scope
    recordingScopeConfirmed = true
    let store = recordingDefaults ?? clipDefaults
    store.set(scope.rawValue, forKey: ClipRecordingScope.key)
    store.set(true, forKey: ClipRecordingScope.confirmedKey)
    if store === UserDefaults.standard {
      ClipRecordingScope.install(scope)
    }
  }

  func restoreClipboard(_ defaults: UserDefaults, board: NSPasteboard = .general) {
    recordingDefaults = defaults
    recordingScope = ClipRecordingScope.load(defaults)
    recordingScopeConfirmed = ClipRecordingScope.isConfirmed(defaults)
    if defaults === UserDefaults.standard {
      ClipRecordingScope.install(recordingScope)
    }
    historyStorage.restore(self, historyPreferences: defaults)
    guard !defaults.bool(forKey: Self.pausedKey), !exclusions.invalid else { return }
    if let date = defaults.object(forKey: Self.resumeKey) as? Date, date > .now {
      scheduleResume(date) { [weak self] in self?.watchCopies(board) }
    } else {
      watchCopies(board)
    }
  }
  func restoreLibraries() {
    #if PREVIEW_FIXTURES
      historyStorage.restore(self)
    #else
      restoreClipboard(.standard)
    #endif
    shelfStorage.restore(self)
  }
  func remove(_ url: URL) {
    var copy = shelf
    copy.urls.removeAll { $0 == url }
    copy.missing.remove(url)
    shelf = copy
  }
  func relink(_ url: URL) {
    let origin = deck.selected
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.level = .floating
    panel.message = "重新定位 " + url.lastPathComponent
    if panel.runModal() == .OK, let newURL = panel.url {
      guard deck.selected == origin, !shelfStorage.restoring else { say("暂存架已变化，请重新选择"); return }
      var copy = shelf
      switch copy.replace(url, with: newURL) {
      case .updated:
        shelf = copy
        say("已重新定位，位置不变")
      case .conflict: say("所选文件已在暂存架中，原项已保留")
      case .unavailable: say("无法读取所选文件，原项已保留")
      }
    }
  }
  var pasteTarget: PasteTarget?
  var pasteTask: Task<Void, Never>?
  var resumeTime: Date?
  private var resumeTask: Task<Void, Never>?
  let exclusions: ShelfExclusions
  var clipPreview: ClipVersion?
  #if PREVIEW_FIXTURES
    @ObservationIgnored var fixtureCopyBoard: NSPasteboard?
  #endif
  var copyDestination: NSPasteboard {
    #if PREVIEW_FIXTURES
      if let fixtureCopyBoard { return fixtureCopyBoard }
    #endif
    return .general
  }
  var editingClipPrivacy = false
  private struct Watch {
    let board: NSPasteboard
    let trackForeground: Bool
    let source: @MainActor () -> (String, String)?
  }
  @ObservationIgnored private var watch: Watch?
  @ObservationIgnored private var copyRevision: UInt64 = 0
  @ObservationIgnored private var foregroundRevision: UInt64 = 0
  @ObservationIgnored private var foregroundID: String?
  private struct EmptyCopy {
    let source: String
    let deadline: ContinuousClock.Instant
    var remaining: Int
  }
  @ObservationIgnored private var pendingEmptyCopy: EmptyCopy?
  func pauseRecording(minutes: Int) {
    guard (1...1440).contains(minutes) else { return }
    pauseRecording(seconds: minutes * 60)
  }
  func pauseRecording(seconds: Int) {
    guard recording, (1...86400).contains(seconds) else { return }
    let previous = watch
    record(false)
    let date = Date().addingTimeInterval(Double(seconds))
    recordingDefaults?.set(date, forKey: Self.resumeKey)
    scheduleResume(date) { [weak self] in
      guard let self, let previous else { return }
      startWatching(previous.board, trackForeground: previous.trackForeground, source: previous.source)
    }
  }
  private func scheduleResume(_ date: Date, resume: @escaping @MainActor () -> Void) {
    resumeTime = date
    resumeTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) } catch { return }
      guard !Task.isCancelled, let self, !historyStorage.locked, historyStorage.error.isEmpty else { return }
      recordingDefaults?.removeObject(forKey: Self.resumeKey)
      resume()
    }
  }
  var recording = false
  var note = ""
  var settings = false {
    didSet { if settings && !oldValue { leaveReading() } }
  }
  var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var lastShot: ShotArea?
  var shotOptions = ShotOptions()
  var editingFeedback = false
  let shotFeedback: ShotFeedback = {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        let defaults = UserDefaults(suiteName: "local.qiqiao.fixture." + UUID().uuidString)!
        let denied = CommandLine.arguments.contains("--feedback-denied")
        defaults.setVolatileDomain(["shot.sound.v1": true, "shot.haptic.v1": !denied,
          "shot.notify.v1": true], forName: UserDefaults.argumentDomain)
        return ShotFeedback(defaults: defaults, services: .init(
          permission: { denied ? .denied : .authorized }, request: { false },
          sound: {}, haptic: {}, post: { _ in }))
      }
    #endif
    return ShotFeedback()
  }()
  var shotTask: Task<Void, Never>?
  var shotBatch: ShotBatch?
  var scrolling: LongCapture?
  @ObservationIgnored var whenReady: (() -> Void)?
  var preserveWorkspaceAppearance = false
  var busy = false {
    didSet {
      if !busy {
        preserveWorkspaceAppearance = false
        toolNotice.finishCapture()
      }
      if oldValue != busy { barStrip.captureChanged(busy || editing != nil) }
      if oldValue && !busy { finishShotPresentation() }
      if oldValue && !busy, let resume = whenReady {
        whenReady = nil
        resume()
      }
    }
  }
  var editing: NSWindow? {
    didSet {
      barStrip.captureChanged(busy || editing != nil)
      if editing == nil {
        shotBatch?.editorClosed()
        finishShotPresentation()
      }
    }
  }
  let editorDelegate = EditorDelegate()
  let shortcut = Shortcut()
  let cycleRules = CycleRuleSettings()
  @ObservationIgnored lazy var cycleProfile = CycleProfileSession(defaults: menuDefaults) { [weak self] in
    self?.shortcut.refreshCycleRules()
    NotificationCenter.default.post(name: CycleOrder.changed, object: nil)
  }
  let launch: LaunchOptions
  let updater: UpdateController
  var editingStartup = false
  var editingUpdate = false
  let power = Power()
  private let menuDefaults: UserDefaults
  let colorPowerIcon = true
  var presentsBarStrip: Bool {
    useBarPopover || (divider.compact && (AppEnvironment.sandboxed
      || ProcessInfo.processInfo.operatingSystemVersion.majorVersion != 27))
  }
  var useBarPopover: Bool {
    didSet {
      guard oldValue != useBarPopover else { return }
      barStrip.close()
      menuDefaults.set(useBarPopover, forKey: "bar.popover.v1")
      power.changed?()
    }
  }
  var statusClick: StatusClick {
    didSet {
      guard statusClick != oldValue else { return }
      statusClick.save(menuDefaults)
      power.changed?()
    }
  }
  func useDefaultBarClick() {
    if statusClick != .menu && statusClick != .divider {
      statusClick = .divider
    }
  }
  var clickForPower: Bool {
    get { statusClick == .wake }
    set {
      if newValue { statusClick = .wake }
      else if clickForPower { statusClick = .panel }
    }
  }
  var clickForBar: Bool {
    get { statusClick == .divider }
    set {
      if newValue { statusClick = .divider }
      else if clickForBar { statusClick = .panel }
    }
  }
  @discardableResult func togglePower() -> Bool {
    if power.active {
      power.stop()
      say("已停止唤醒")
      return true
    }
    startPower(60, display: power.keepDisplay)
    return power.active
  }
  let pins = PinBoard()
  let quickDestination = QuickDestination()
  let wheel = Wheel()
  let divider: BarDivider
  let catalog = Catalog()
  @ObservationIgnored lazy var barStrip = BarStrip(source: catalog, defaults: menuDefaults)
  var toggleBarStrip: () -> Void = {}
  var recoverBar: () -> Void = {}
  private(set) var modulePreferences = false
  var configuring: Bool { modulePreferences && !settings }
  var observingCatalog: Bool {
    browsingCatalog || (configuring && tab == .bar && query.isEmpty && catalog.isBar)
  }
  var browsingCatalog: Bool {
    !configuring && !settings && query.isEmpty && (tab == .bar || tab == .windows)
  }
  @ObservationIgnored private(set) var invokingFromPreferences = false
  func runFromPreferences(_ action: QuickAction) {
    pasteTarget = nil
    invokingFromPreferences = true
    defer { invokingFromPreferences = false }
    shortcut.invoke?(action)
  }
  func configure(_ module: Module) {
    navigate(module, preferences: true)
    pasteTarget = nil
  }
  var hide: () -> Void = {}
  var hideForShot: (Bool) -> Void = { _ in }
  @ObservationIgnored var restoreAfterShot: (() -> Void)?
  @ObservationIgnored var reclaimAfterCapture = false
  @ObservationIgnored private var releaseShotMemory: Task<Void, Never>?
  private func finishShotPresentation() {
    guard !busy, editing == nil, reclaimAfterCapture || restoreAfterShot != nil else { return }
    reclaimAfterCapture = false
    // Let AppKit retire backing stores and the last image tasks unwind first.
    releaseShotMemory?.cancel()
    releaseShotMemory = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
      guard let self, !self.busy, self.editing == nil else { return }
      Task.detached(priority: .utility) { _ = malloc_zone_pressure_relief(nil, 0) }
    }
    guard let restore = restoreAfterShot else { return }
    restoreAfterShot = nil
    restore()
  }
  var reveal: () -> Void = {}
  private var notice: Task<Void, Never>?
  private var watcher: Task<Void, Never>?
  private var change = 0
  func select(_ module: Module) { navigate(module, preferences: false) }
  private func navigate(_ module: Module, preferences: Bool) {
    modulePreferences = preferences
    catalog.collectionPlan = nil
    divider.editingPrivate = false
    reading.close()
    query = ""
    tab = module
    clipPreview = nil
    editingClipPrivacy = false
    if cycleProfile.editing { cycleProfile.close() }
    cycleRules.editing = false
    editingFeedback = false
    settings = false
    editingStartup = false
    editingUpdate = false
    if preferences && module == .bar && catalog.isBar {
      catalog.barQuery = ""
      catalog.section = .always
    } else if !preferences && (module == .bar || module == .windows) {
      catalog.refresh(bar: module == .bar)
    } else {
      catalog.clear()
    }
  }
  func say(_ text: String) {
    note = text
    notice?.cancel()
    notice = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      if !Task.isCancelled { self?.note = "" }
    }
  }
  @discardableResult func add(_ urls: [URL]) -> Bool {
    add(urls, to: .page(deck.selected))
  }
  func pick() {
    guard !shelfArchiveBlocked else {
      reportShelfIssue(ShelfIntakeError.archive.rawValue)
      return
    }
    let target = ShelfTarget.page(deck.selected)
    let dialog = NSOpenPanel()
    dialog.canChooseDirectories = true
    dialog.allowsMultipleSelection = true
    dialog.level = .floating
    if dialog.runModal() == .OK { add(dialog.urls, to: target) }
  }
  private(set) var unobservedChanges = 0
  private func stopWatching() {
    collectingCopies = false
    resumeTask?.cancel()
    resumeTask = nil
    resumeTime = nil
    watcher?.cancel()
    watcher = nil
    watch = nil
    foregroundID = nil
    pendingEmptyCopy = nil
    recording = false
  }
  // Only an explicit user action changes the next launch. Shutdown and storage
  // errors stop the watcher without opting the user out.
  func setRecording(_ enabled: Bool) {
    recordingDefaults?.set(!enabled, forKey: Self.pausedKey)
    recordingDefaults?.removeObject(forKey: Self.resumeKey)
    record(enabled)
  }
  func record(_ enabled: Bool) {
    guard enabled else { stopWatching(); return }
    watchCopies(.general)
  }
  private func watchCopies(_ board: NSPasteboard) {
    guard !historyStorage.locked else { return }
    startWatching(board, trackForeground: true) {
      guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else {
        return nil
      }
      return (id, app.localizedName ?? "")
    }
  }
  private func skipPendingCopy() {
    copyRevision &+= 1
    pendingEmptyCopy = nil
    guard let watch else { return }
    let version = watch.board.changeCount
    if version != change { markCopy(version: version) }
  }
  func recordingForegroundChanged(_ id: String?) {
    guard watch?.trackForeground == true else { return }
    if foregroundID != id {
      foregroundRevision &+= 1
      pendingEmptyCopy = nil
    }
    if !exclusions.allows(id) || !exclusions.allows(foregroundID) { skipPendingCopy() }
    foregroundID = id
  }
  func startWatching(_ board: NSPasteboard, trackForeground: Bool = false,
                     source: @escaping @MainActor () -> (String, String)?) {
    stopWatching()
    guard !exclusions.invalid else {
      editingClipPrivacy = true
      say("请先修复剪贴板忽略列表")
      return
    }
    watch = Watch(board: board, trackForeground: trackForeground, source: source)
    foregroundID = trackForeground ? source()?.0 : nil
    recording = true
    change = board.changeCount
    watcher = Task { [weak self] in
      var lastActivity = ContinuousClock.now
      while !Task.isCancelled {
        let active = lastActivity.duration(to: .now) < (.seconds(2))
        do {
          try await Task.sleep(for: .milliseconds(active ? 40 : 240),
            tolerance: .milliseconds(active ? 2 : 30))
        } catch { return }
        guard !Task.isCancelled, let self, recording else { return }
        if terminationPending || historyStorage.merging { continue }
        let current = board.changeCount
        // clearContents advances the generation before the owner publishes its items.
        // Only retry an empty generation, on existing poll ticks. Never retry a blocked
        // or malformed item, or count the same generation as another copy.
        let retry: EmptyCopy?
        if change == current {
          guard let pending = pendingEmptyCopy else { continue }
          pendingEmptyCopy = nil
          guard .now < pending.deadline else { continue }
          retry = pending
        } else {
          retry = nil
          pendingEmptyCopy = nil
          lastActivity = .now
          if current > change { unobservedChanges += current - change - 1 }
          change = current
          queue.invalidate()
        }
        // A poll can beat the activation notification. Treat an unobserved
        // transition out of a private app as ambiguous, even for unmarked text.
        let previous = foregroundID
        let app = source()
        if trackForeground { foregroundID = app?.0 }
        guard let (id, name) = app, exclusions.allows(id),
          !trackForeground || exclusions.allows(previous),
          retry == nil || retry?.source == id, current == board.changeCount
        else { continue }
        let revision = copyRevision
        let activation = foregroundRevision
        let activeScope = recordingScope
        guard let parts = await Clip.observe(name: board.name.rawValue, version: current, sourceID: id, scope: activeScope),
          !Task.isCancelled, revision == copyRevision, current == board.changeCount,
          !historyStorage.merging, exclusions.allows(id), recordingScope == activeScope else { continue }
        // An unchanged, complete grid can finish after the user switches to
        // another allowed app. Private transitions still invalidate copyRevision.
        if parts.isEmpty && activation != foregroundRevision { continue }
        if trackForeground && !parts.isEmpty {
          let currentID = source()?.0
          guard exclusions.allows(currentID) else { continue }
          if activation != foregroundRevision || currentID != id {
            guard parts.count == 1, let part = parts.first, part.count == 1,
              part[SheetBlocks.tag] != nil ||
                part[NSPasteboard.PasteboardType.string.rawValue].map({ SheetBlocks.looksLikeGrid($0) }) == true
            else { continue }
          }
        }
        if parts.isEmpty {
          var pending = retry ?? EmptyCopy(
            source: id, deadline: .now.advanced(by: .milliseconds(160)), remaining: 2)
          if pending.remaining > 0 {
            pending.remaining -= 1
            pendingEmptyCopy = pending
          }
        }
        guard let item = Clip.assemble(parts, source: name), current == board.changeCount
        else { continue }
        if !history.add(item) {
          record(false)
          say("收藏已满，记录已暂停")
        } else if collectingCopies, let id = history.entries.first?.id {
          queue.enqueue(id)
        }
      }
    }
  }
  func markCopy(version: Int? = nil) {
    copyRevision &+= 1
    pendingEmptyCopy = nil
    change = version ?? NSPasteboard.general.changeCount
    queue.invalidate()
  }
  @discardableResult func copy(_ item: Clip) -> Bool {
    copyForPaste(item) != nil
  }
  func startPower(_ minutes: Int, display: Bool) {
    let wasActive = power.active
    guard power.start(minutes: minutes, display: display) else {
      say("未能启动，请检查电量保护或系统唤醒限制")
      return
    }
    if let end = power.end {
      say((wasActive ? "已重新计时至 " : "已开启唤醒至 ") + Power.cutoff(end))
    } else { say("已开启持续唤醒") }
  }
  func stop() {
    clipMCP.invalidate()
    contentTask?.cancel()
    folderWatch.stop()
    shelfActionRunner.stop()
    expiry?.cancel()
    indexing?.cancel()
    ocrSyncTask?.cancel()
    pasteTask?.cancel()
    shotTask?.cancel()
    shotBatch?.shutdown()
    shotBatch = nil
    pins.shutdown()
    divider.shutdown()
    shortcut.stop()
    record(false)
    power.shutdown()
    wheel.buttons.stop()
    wheel.stop()
    updater.stop()
  }
}

extension Clip {
  func matches(_ query: String) -> Bool {
    if query.isEmpty || title.localizedCaseInsensitiveContains(query)
      || source.localizedCaseInsensitiveContains(query)
    {
      return true
    }
    return parts.contains { item in
      [NSPasteboard.PasteboardType.string, .fileURL, .URL].contains { tag in
        guard let bytes = item[tag.rawValue], let value = String(data: bytes, encoding: .utf8)
        else { return false }
        return value.localizedCaseInsensitiveContains(query)
      }
    }
  }
}
