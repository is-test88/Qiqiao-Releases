import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct PinImage: Sendable {
  // PNG and preview share the same budget across live and recently closed pins.
  static let maximumBytes = 256 * 1024 * 1024
  // The display layer may outlive a window for one animation transaction.
  // Give it only the preview, never the full-resolution PNG.
  enum Preview: Sendable {
    case pixels(CGImage)
    case shared(PinSurface)

    var image: CGImage {
      switch self {
      case .pixels(let image): image
      case .shared(let surface): surface.image
      }
    }
    var byteCount: Int {
      switch self {
      case .pixels(let image): image.bytesPerRow * image.height
      case .shared(let surface): surface.byteCount
      }
    }
  }

  let png: Data
  let display: Preview
  var preview: CGImage { display.image }
  let cost: Int
  init(png: Data, preview: CGImage, rebuiltBytes: Int = 0) {
    self.init(png: png, display: .pixels(preview), rebuiltBytes: rebuiltBytes)
  }
  private init(png: Data, display: Preview, rebuiltBytes: Int) {
    self.png = png
    self.display = display
    cost = max(png.count, rebuiltBytes) + display.byteCount
  }

  @MainActor func copy(to board: NSPasteboard) -> Bool {
    autoreleasepool {
      board.clearContents()
      return Clip.put(png, as: .png, on: board)
    }
  }
  // A new pin has no file destination. Choose the storage policy here,
  // before encoding, so the capture and editor cannot pin a delivery buffer.
  @concurrent static func render(_ source: CGImage, marks: [Mark],
                                 style: EditorCanvasStyle = EditorCanvasStyle(),
                                 isScroll: Bool = false) async throws -> Self {
    let png = try await EditorExport.encode(source, marks: marks, style: style,
      options: ShelfImages(format: .png), isScroll: isScroll, storage: .memoryOnly)
    return try await make(png, isScroll: isScroll)
  }

  // Only newly rendered pins or an explicitly restored and sanitized
  // PinCacheFile belong here.
  @concurrent static func make(_ png: Data, isScroll: Bool = false) async throws -> Self {
    try Task.checkCancellation()
    guard png.count <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
    let display: Preview
    var rebuiltBytes = 0
    if let raster = PinRaster16(png) {
      let (thumbnail, count) = try raster.prepare()
      display = .pixels(thumbnail)
      rebuiltBytes = count
    } else if let rows = try PNGStripSource(pin: png, isScroll: isScroll) {
      if rows.width > 50_000_000 / rows.height {
        try ScrollDelivery.verify(png, width: rows.width, height: rows.height)
      }
      if let surface = try PinSurface.preview(rows, edge: 2048) {
        display = .shared(surface)
      } else {
        guard let thumbnail = try PNGStripThumbnail.image(rows, edge: 2048, name: "贴图", transparent: true)
        else { throw CocoaError(.fileReadCorruptFile) }
        display = .pixels(thumbnail)
      }
    } else {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2048,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      // The larger budget applies only to a verified, strip-readable long
      // capture. A different encoding must never fall back to a huge decode.
      guard let src = CGImageSourceCreateWithData(png as CFData, nil),
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
        let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
        w > 0, h > 0, w <= 50_000_000 / h,
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
      else { throw CocoaError(.fileReadCorruptFile) }
      display = .pixels(thumbnail)
    }
    try Task.checkCancellation()
    let item = Self(png: png, display: display, rebuiltBytes: rebuiltBytes)
    guard item.cost <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
    return item
  }
  func fit(_ available: CGSize) -> CGSize {
    let w = CGFloat(preview.width)
    let h = CGFloat(preview.height)
    let scale = min(1, available.width * 0.55 / w, available.height * 0.6 / h)
    return CGSize(width: max(420, w * scale), height: max(145, h * scale + 44))
  }
}

@MainActor @Observable final class PinBoard: NSObject, NSWindowDelegate {
  static let restoreKey = "pins.restoreOnLaunch.v1"

  struct SavedPin: Codable, Sendable {
    let id: UUID
    let frame: CGRect
    let alpha: CGFloat
    let pinned: Bool
    let clickThrough: Bool
    var cacheVersion: Int?
    var file: PinCacheFile?
  }

  @MainActor @Observable final class Record {
    let id: UUID
    let item: PinImage
    var alpha: CGFloat = 1
    var pinned = true
    var clickThrough = false
    var zoom = PinZoom()
    @ObservationIgnored fileprivate var file: PinCacheFile?
    init(id: UUID, item: PinImage, alpha: CGFloat, pinned: Bool, clickThrough: Bool) {
      self.id = id
      self.item = item
      self.alpha = alpha.isFinite ? max(0.25, min(1, alpha)) : 1
      self.pinned = pinned
      self.clickThrough = clickThrough
    }
  }

  private let defaults: UserDefaults
  private let storageDirectory: URL
  private let removeFile: (URL) throws -> Void
  private static let cleanupKey = "pins.pendingCleanup.v1"
  private static let allFiles = "*"
  // On an I/O failure a stale manifest might still refer to a deleted pin.
  // Only remember its random identifier (or a purge flag), never its pixels.
  private var blocked: Set<String> {
    didSet {
      guard blocked != oldValue else { return }
      if blocked.isEmpty { defaults.removeObject(forKey: Self.cleanupKey) }
      else { defaults.set(Array(blocked), forKey: Self.cleanupKey) }
      if !blocked.isSubset(of: oldValue) { cleanupFailed?() }
    }
  }
  var cleanupPending: Bool { !blocked.isEmpty }
  @ObservationIgnored var cleanupFailed: (() -> Void)?
  private static let maximumCount = 12
  // An unreadable launch manifest is never equivalent to an empty session.
  private enum ManifestState { case unchecked, ready, unreadable }
  private var manifestState: ManifestState = .ready
  private var awaitingRestore: [UUID: SavedPin] = [:]
  private var saveFailed = false
  var restorePending: Bool {
    restoreOnLaunch && restoration == nil && !shuttingDown &&
      (manifestState == .unreadable || !awaitingRestore.isEmpty || saveFailed)
  }
  @ObservationIgnored var restoreFailed: (() -> Void)?
  private var records: [NSPanel: Record] = [:]
  // Keep no windows, views or extra files for accidental closes. Open pins
  // have priority and share the same count and byte limits with this stack.
  private var closed: [(record: Record, frame: CGRect)] = []
  private var hiddenOrder: [UUID] = []
  private var restoration: UUID?
  private var shuttingDown = false
  var count: Int { records.count }
  var canReopen: Bool { !closed.isEmpty }
  private(set) var hiddenAll = false
  var pinCompletion: ShotCompletion { hiddenAll ? .pinnedHidden : .pinned }
  var pinMessage: String { hiddenAll ? ShotSignals.hiddenPinMessage : "已置顶贴图" }
  var clickThroughCount: Int { records.values.count(where: { $0.clickThrough }) }

  var restoreOnLaunch: Bool {
    didSet {
      guard restoreOnLaunch != oldValue else { return }
      defaults.set(restoreOnLaunch, forKey: Self.restoreKey)
      if restoreOnLaunch {
        persistIfEnabled()
      } else {
        restoration = nil
        clearSavedPins()
      }
    }
  }

  convenience init(defaults: UserDefaults = .standard, storageDirectory: URL? = nil) {
    self.init(defaults: defaults, storageDirectory: storageDirectory, removeFile: FileManager.default.removeItem(at:))
  }

  init(defaults: UserDefaults, storageDirectory: URL?, removeFile: @escaping (URL) throws -> Void) {
    self.defaults = defaults
    self.removeFile = removeFile
    blocked = Set(defaults.stringArray(forKey: Self.cleanupKey) ?? [])
    if let storageDirectory {
      self.storageDirectory = storageDirectory
    } else {
      let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory
      self.storageDirectory = base
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.qiqiao.preview", isDirectory: true)
        .appendingPathComponent("PinnedImages", isDirectory: true)
    }
    restoreOnLaunch = defaults.bool(forKey: Self.restoreKey)
    super.init()
    if restoreOnLaunch { manifestState = .unchecked }
  }

  @discardableResult
  func show(_ item: PinImage, id: UUID = UUID(), savedFrame: CGRect? = nil,
            alpha: CGFloat = 1, pinned: Bool = true, clickThrough: Bool = false) -> Bool {
    let record = Record(id: id, item: item, alpha: alpha, pinned: pinned, clickThrough: clickThrough)
    return present(record, savedFrame: savedFrame)
  }

  @discardableResult
  func reopenLast() -> Bool {
    guard let last = closed.popLast() else { return false }
    var record = last.record
    if blocked.contains(record.id.uuidString) {
      // A failed deletion still owns the old cache ID. Reopen the in-memory
      // raster under a new ID so retrying that deletion can never erase it.
      record = Record(id: UUID(), item: record.item, alpha: record.alpha,
                      pinned: record.pinned, clickThrough: record.clickThrough)
      record.zoom = last.record.zoom
    }
    if present(record, savedFrame: last.frame) { return true }
    closed.append(last)
    return false
  }

  static func screenIndex(for frame: CGRect, in screens: [CGRect]) -> Int? {
    func area(_ index: Int) -> CGFloat {
      let overlap = screens[index].intersection(frame)
      return overlap.isEmpty ? 0 : overlap.width * overlap.height
    }
    guard let index = screens.indices.max(by: { area($0) < area($1) }), area(index) > 0 else { return nil }
    return index
  }

  private func present(_ record: Record, savedFrame: CGRect?, restoring: Bool = false) -> Bool {
    // A new pin may arrive before the launch task runs. Reserve the existing
    // slots before it can write a replacement manifest.
    if restoreOnLaunch && manifestState == .unchecked { readManifest() }
    let item = record.item
    var bytes = records.values.reduce(item.cost) { $0 + $1.item.cost }
    let reserved = awaitingRestore.count - (restoring ? 1 : 0)
    guard !shuttingDown, count + reserved < Self.maximumCount, bytes <= PinImage.maximumBytes,
      (awaitingRestore[record.id] != nil) == restoring,
      !records.values.contains(where: { $0.id == record.id }) else { return false }
    closed.removeAll { $0.record.id == record.id }
    bytes += closed.reduce(0) { $0 + $1.record.item.cost }
    while count + closed.count + 1 > Self.maximumCount || bytes > PinImage.maximumBytes {
      bytes -= closed.removeFirst().record.item.cost
    }
    let screens = NSScreen.screens
    let preferred = savedFrame.flatMap { Self.screenIndex(for: $0, in: screens.map(\.visibleFrame)) }
    let screen = preferred.map { screens[$0] }
      ?? screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    let frame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 900, height: 600)
    let size = item.fit(frame.size)
    let panel = PinPanel(
      contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.title = "贴图"
    // Group hide and restoration must take effect immediately. AppKit's
    // window animations can otherwise wait indefinitely on a locked display.
    panel.animationBehavior = .none
    panel.level = record.pinned ? .floating : .normal
    panel.isFloatingPanel = record.pinned
    panel.becomesKeyOnlyIfNeeded = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isMovableByWindowBackground = true
    panel.isRestorable = false // Only the explicit, opt-in pin session may restore images.
    panel.isReleasedWhenClosed = false
    panel.alphaValue = record.alpha
    panel.ignoresMouseEvents = record.clickThrough
    panel.delegate = self

    let view = NSHostingView(
      rootView: PinContent(
        state: record,
        opacity: { [weak self, weak panel] value in
          guard let panel else { return }
          panel.alphaValue = value
          self?.records[panel]?.alpha = value
          self?.persistIfEnabled()
        },
        setPinned: { [weak self, weak panel] value in
          guard let panel else { return }
          panel.isFloatingPanel = value
          panel.level = value ? .floating : .normal
          self?.records[panel]?.pinned = value
          self?.persistIfEnabled()
        },
        setClickThrough: { [weak self, weak panel] value in
          guard let panel else { return }
          self?.setClickThrough(value, for: panel)
        },
        close: { [weak panel] in panel?.close() },
        hideAll: { [weak self] in self?.hideAll() },
        delete: { [weak self, weak panel] in
          guard let panel else { return }
          self?.delete(panel)
        }))
    view.sizingOptions = [.minSize]
    panel.contentView = view
    panel.contentMinSize = CGSize(width: 420, height: 145)
    if let savedFrame, !savedFrame.isEmpty, !savedFrame.isInfinite, preferred != nil {
      panel.setFrame(panel.constrainFrameRect(savedFrame, to: screen), display: false)
    } else {
      if let savedFrame, !savedFrame.isEmpty, !savedFrame.isInfinite {
        // A display has gone away. Keep the original size where possible.
        panel.setFrame(CGRect(origin: .zero, size: CGSize(
          width: min(frame.width, savedFrame.width), height: min(frame.height, savedFrame.height))), display: false)
      } else {
        panel.setContentSize(size)
      }
      let offset = CGFloat(count % 5) * 20
      panel.setFrameOrigin(
        CGPoint(x: frame.midX - panel.frame.width / 2 + offset, y: frame.midY - panel.frame.height / 2 - offset))
      panel.setFrame(panel.constrainFrameRect(panel.frame, to: screen), display: false)
    }
    if restoring { awaitingRestore.removeValue(forKey: record.id) }
    records[panel] = record
    if !hiddenAll {
      panel.orderFrontRegardless()
    }
    // A decoded entry is already in the manifest. New or reopened pins must
    // be committed immediately, even if other entries are still decoding.
    if !restoring { persistIfEnabled() }
    return true
  }

  func setClickThrough(_ enabled: Bool, for panel: NSPanel) {
    guard let record = records[panel] else { return }
    record.clickThrough = enabled
    panel.ignoresMouseEvents = enabled
    if enabled && panel.alphaValue > 0.85 {
      panel.alphaValue = 0.72
      record.alpha = 0.72
    }
    persistIfEnabled()
  }

  func restoreClickThroughAll() {
    for (panel, record) in records where record.clickThrough {
      record.clickThrough = false
      panel.ignoresMouseEvents = false
    }
    persistIfEnabled()
  }

  func hideAll() {
    guard !records.isEmpty, !hiddenAll else { return }
    hiddenOrder = NSApp.orderedWindows.reversed().compactMap {
      guard let panel = $0 as? NSPanel else { return nil }
      return records[panel]?.id
    }
    hiddenAll = true
    for panel in records.keys {
      panel.orderOut(nil)
    }
  }

  func showAll() {
    hiddenAll = false
    let order = hiddenOrder
    hiddenOrder.removeAll()
    for (panel, _) in records.sorted(by: {
      (order.firstIndex(of: $0.value.id) ?? order.count) < (order.firstIndex(of: $1.value.id) ?? order.count)
    }) { panel.orderFrontRegardless() }
  }

  func toggleHideAll() {
    if hiddenAll { showAll() } else { hideAll() }
  }

  func windowDidMove(_ notification: Notification) {
    if let panel = notification.object as? NSPanel, records[panel] != nil { persistIfEnabled() }
  }
  func windowDidResize(_ notification: Notification) { windowDidMove(notification) }

  func windowWillClose(_ notification: Notification) {
    guard let panel = notification.object as? NSPanel else { return }
    remove(panel, recoverable: !shuttingDown)
  }

  func delete(_ panel: NSPanel) {
    guard records[panel] != nil else { return }
    remove(panel, recoverable: false)
    panel.close()
  }

  private func remove(_ panel: NSPanel, recoverable: Bool) {
    guard let record = records.removeValue(forKey: panel) else { return }
    if recoverable {
      record.file = nil
      closed.append((record, panel.frame))
      if closed.count > 3 { closed.removeFirst() }
    }
    panel.delegate = nil
    panel.contentView = nil
    hiddenOrder.removeAll { $0 == record.id }
    if records.isEmpty { hiddenAll = false }
    if restoreOnLaunch, !shuttingDown {
      // A manifest write can fail. Remove this original immediately so the
      // launch session cannot bring it back.
      removeSavedImage(record.id)
    }
    persistIfEnabled()
  }

  func shutdown() {
    guard !shuttingDown else { return }
    // Invalidate the reader first. Save the live windows together with the
    // untouched pending entries before closing panels empties the live set.
    let interrupted = restoration != nil
    restoration = nil
    if interrupted || saveFailed { persistIfEnabled() }
    shuttingDown = true
    closed.removeAll()
    for window in Array(records.keys) { window.close() }
  }

  func closeAll() {
    // Explicit deletion, including pins that were already closed by mistake.
    restoration = nil
    closed.removeAll()
    for panel in records.keys {
      panel.delegate = nil
      panel.contentView = nil
      panel.close()
    }
    records.removeAll()
    hiddenOrder.removeAll()
    hiddenAll = false
    clearSavedPins()
  }

  func persistIfEnabled(reportFailure: Bool = false) {
    guard restoreOnLaunch, !shuttingDown, !blocked.contains(Self.allFiles) else { return }
    if manifestState == .unchecked { readManifest() }
    guard manifestState == .ready else { return }
    let fm = FileManager.default
    do {
      // A failed read or an exhausted memory budget leaves the original record
      // and its PNG intact, even when another window moves, closes or is added.
      var manifest = awaitingRestore.values.filter { !blocked.contains($0.id.uuidString) }
      guard manifest.count + records.count <= Self.maximumCount else { throw CocoaError(.fileWriteOutOfSpace) }
      try fm.createDirectory(at: storageDirectory, withIntermediateDirectories: true,
                             attributes: [.posixPermissions: 0o700])
      for (panel, record) in records where !blocked.contains(record.id.uuidString) {
        let pngName = "\(record.id.uuidString).png"
        let pngURL = storageDirectory.appendingPathComponent(pngName)
        if record.file == nil || !fm.fileExists(atPath: pngURL.path) {
          record.file = try PinCacheFile.store(record.item.png, at: pngURL)
        }
        manifest.append(SavedPin(
          id: record.id, frame: panel.frame, alpha: record.alpha,
          pinned: record.pinned, clickThrough: record.clickThrough, cacheVersion: 2, file: record.file))
      }
      let data = try JSONEncoder().encode(manifest)
      try data.write(to: storageDirectory.appendingPathComponent("manifest.json"), options: .atomic)
      saveFailed = false
    } catch {
      let notify = reportFailure || !saveFailed
      saveFailed = true
      if notify { restoreFailed?() }
    }
  }

  private static func imageID(_ name: String) -> UUID? {
    guard name.hasSuffix(".png"), let id = UUID(uuidString: String(name.dropLast(4))),
      name == id.uuidString + ".png" else { return nil }
    return id
  }

  private func removeIfPresent(_ url: URL) -> Bool {
    do {
      guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else { return false }
      try removeFile(url)
      return true
    } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
      return true
    } catch { return false }
  }

  private func removeSavedImage(_ id: UUID) {
    guard !blocked.contains(Self.allFiles) else { return }
    let url = storageDirectory.appendingPathComponent("\(id.uuidString).png")
    if removeIfPresent(url) { blocked.remove(id.uuidString) }
    else { blocked.insert(id.uuidString) }
  }

  private func clearSavedPins() {
    manifestState = .ready
    awaitingRestore.removeAll()
    saveFailed = false
    for record in records.values { record.file = nil }
    // Only remove files this board owns, never a manually saved image.
    do {
      let names = try FileManager.default.contentsOfDirectory(atPath: storageDirectory.path)
      var clean = true
      for name in names where name == "manifest.json" || Self.imageID(name) != nil {
        if !removeIfPresent(storageDirectory.appendingPathComponent(name)) { clean = false }
      }
      blocked = clean ? [] : [Self.allFiles]
      storageDirectory.withUnsafeFileSystemRepresentation { path in
        if let path { _ = Darwin.rmdir(path) } // succeeds only if still empty
      }
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      blocked = []
    } catch { blocked = [Self.allFiles] }
  }

  private func cleanBlockedFiles() {
    if blocked.contains(Self.allFiles) { clearSavedPins() }
    else {
      for id in blocked.compactMap(UUID.init(uuidString:)) { removeSavedImage(id) }
    }
  }

  @discardableResult
  func retryCleanup() -> Bool {
    if restoreOnLaunch, !blocked.contains(Self.allFiles), manifestState == .unchecked { readManifest() }
    let hadIndividualFiles = !blocked.isEmpty && !blocked.contains(Self.allFiles)
    cleanBlockedFiles()
    if hadIndividualFiles || !records.isEmpty { persistIfEnabled() }
    return !cleanupPending
  }

  private func readManifest() {
    do {
      let names: [String]
      do { names = try FileManager.default.contentsOfDirectory(atPath: storageDirectory.path) }
      catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
        names = []
      }
      guard names.contains("manifest.json") else {
        // A temporarily missing manifest must not orphan existing image files.
        guard !names.contains(where: { Self.imageID($0) != nil }) else { throw CocoaError(.fileReadCorruptFile) }
        manifestState = .ready
        return
      }
      let manifestURL = storageDirectory.appendingPathComponent("manifest.json")
      let data = try ShelfImageInput(manifestURL).verifiedData(maximumBytes: 128 * 1024)
      let saved = try JSONDecoder().decode([SavedPin].self, from: data)
      guard saved.count <= Self.maximumCount, Set(saved.map(\.id)).count == saved.count,
        saved.allSatisfy({ ($0.cacheVersion == nil && $0.file == nil) ||
                           ($0.cacheVersion == 2 && $0.file != nil) })
      else { throw CocoaError(.fileReadCorruptFile) }
      for entry in saved where !blocked.contains(entry.id.uuidString) {
        awaitingRestore[entry.id] = entry
      }
      manifestState = .ready
    } catch {
      manifestState = .unreadable
      restoreFailed?()
    }
  }

  func restoreSavedPins() async {
    await restoreSavedPins { try await PinCacheFile.restore($0, expected: $1) }
  }

  func restoreSavedPins(
    using readImage: @MainActor (URL, PinCacheFile?) async throws -> (image: PinImage, file: PinCacheFile?)
  ) async {
    guard restoration == nil, !shuttingDown, !Task.isCancelled else { return }
    guard restoreOnLaunch else {
      clearSavedPins()
      return
    }
    if blocked.contains(Self.allFiles) { cleanBlockedFiles() }
    guard !blocked.contains(Self.allFiles) else { return }
    // Read before retrying individual deletions so a stale manifest cannot
    // resurrect an identifier whose last cleanup just succeeded.
    if manifestState != .ready { readManifest() }
    guard manifestState == .ready else { return }
    let hadBlocked = !blocked.isEmpty
    cleanBlockedFiles()
    guard !awaitingRestore.isEmpty else {
      if hadBlocked || saveFailed || !records.isEmpty { persistIfEnabled(reportFailure: true) }
      return
    }
    let token = UUID()
    restoration = token
    defer {
      if restoration == token {
        restoration = nil
        if !Task.isCancelled {
          persistIfEnabled(reportFailure: true)
          if !awaitingRestore.isEmpty && !saveFailed { restoreFailed?() }
        }
      }
    }
    for entry in awaitingRestore.values {
      guard restoration == token, !Task.isCancelled else { return }
      guard !blocked.contains(entry.id.uuidString) else { continue }
      let pngURL = storageDirectory.appendingPathComponent("\(entry.id.uuidString).png")
      guard let restored = try? await readImage(pngURL, entry.file) else { continue }
      guard restoration == token, !Task.isCancelled else { return }
      let record = Record(id: entry.id, item: restored.image, alpha: entry.alpha,
                          pinned: entry.pinned, clickThrough: entry.clickThrough)
      record.file = restored.file
      _ = present(record, savedFrame: entry.frame, restoring: true)
    }
  }
}
private final class PinPanel: NSPanel {
  override var canBecomeKey: Bool { !ignoresMouseEvents }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) { close() }
}

struct PinZoom: Equatable {
  private(set) var scale: CGFloat = 1
  static let range: ClosedRange<CGFloat> = 0.25...8
  mutating func set(_ value: CGFloat) {
    guard value.isFinite else { return }
    scale = min(Self.range.upperBound, max(Self.range.lowerBound, value))
  }
  func size(image: CGSize, viewport: CGSize) -> CGSize {
    guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else {
      return .zero
    }
    let fit = min(viewport.width / image.width, viewport.height / image.height)
    return CGSize(width: image.width * fit * scale, height: image.height * fit * scale)
  }
}

// Keep SwiftUI's scroll geometry and gestures, but allocate backing storage
// only for the visible crop. A full-size layer at 8× can dwarf the original.
struct PinPreview: View {
  let preview: PinImage.Preview
  private var image: CGImage { preview.image }

  var body: some View {
    GeometryReader { geometry in
      let full = CGRect(origin: .zero, size: geometry.size)
      let intersection = full.intersection(geometry.bounds(of: .scrollView) ?? full)
      // Resetting zoom may leave the old scroll offset outside the new
      // frame for one layout pass. Keep the layer alive across that pass.
      let visible = intersection.isEmpty ? CGRect(x: 0, y: 0, width: 1, height: 1) : intersection
      if !full.isEmpty {
        let sx = CGFloat(image.width) / full.width
        let sy = CGFloat(image.height) / full.height
        // Round in source pixels and carry the interpolation neighbors.
        // Project that exact crop back, including its fractional offset.
        let source = CGRect(x: visible.minX * sx, y: visible.minY * sy,
          width: visible.width * sx, height: visible.height * sy)
          .insetBy(dx: -2, dy: -2).integral
          .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        Tile(preview: preview, source: source)
          .frame(width: source.width / sx, height: source.height / sy)
          .position(x: source.midX / sx, y: source.midY / sy)
      }
    }
  }

  private struct Tile: NSViewRepresentable {
    let preview: PinImage.Preview
    let source: CGRect

    final class Surface: NSView {
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Surface {
      let view = Surface()
      let layer = Raster()
      layer.needsDisplayOnBoundsChange = true
      layer.actions = ["contents": NSNull(), "contentsRect": NSNull()]
      view.layer = layer
      view.wantsLayer = true
      return view
    }

    func updateNSView(_ view: Surface, context: Context) {
      let scale = context.environment.displayScale
      guard let layer = view.layer as? Raster,
        layer.preview?.image !== preview.image || layer.source != source || layer.contentsScale != scale else { return }
      if layer.preview?.image !== preview.image {
        layer.contents = nil
        layer.preview = preview
        layer.tiles = preview.image.bitsPerComponent == 16 ? PinSurface.Tiles(preview.image) : nil
        layer.minificationFilter = preview.image.bitsPerComponent == 16 ? .linear : .trilinear
      }
      layer.source = source
      layer.contentsScale = scale
      layer.setNeedsDisplay()
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
      guard let layer = view.layer as? Raster else { return }
      NSObject.cancelPreviousPerformRequests(withTarget: layer, selector: #selector(Raster.trim), object: nil)
      NSObject.cancelPreviousPerformRequests(withTarget: layer, selector: #selector(Raster.retry), object: nil)
      layer.contents = nil
      layer.preview = nil
      layer.tiles = nil
    }
  }

  private final class Raster: CALayer {
    var preview: PinImage.Preview?
    var tiles: PinSurface.Tiles? { didSet { lastDraw = nil } }
    var source = CGRect.zero
    private var lastDraw: CFTimeInterval?
    private static let settleTime: CFTimeInterval = 0.075

    @objc func trim() { tiles?.discardSpare() }
    @objc func retry() { setNeedsDisplay() }

    override func display() {
      NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(retry), object: nil)
      guard let preview, !source.isEmpty, !bounds.isEmpty else { contents = nil; return }
      if case .shared(let surface) = preview {
        surface.display(in: self, source: source)
        return
      }
      let pixels = CGSize(width: bounds.width * contentsScale, height: bounds.height * contentsScale)
      contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
      let now = CACurrentMediaTime()
      let moving = lastDraw.map { now - $0 < Self.settleTime } ?? false
      let frame = tiles?.next(source: source, pixels: pixels, inMotion: moving)
      switch frame {
      case .ready(let tile), .needsRefinement(let tile):
        contents = tile
        lastDraw = now
        if case .needsRefinement = frame {
          // This timer is superseded by the next display. After the final
          // event redraw at the exact viewport resolution without input.
          perform(#selector(retry), with: nil, afterDelay: Self.settleTime, inModes: [.common])
        }
        // Reuse only during the gesture. A stationary pin needs one frame.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(trim), object: nil)
        perform(#selector(trim), with: nil, afterDelay: 0.25, inModes: [.common])
      case .waitingForDisplay:
        // Coalesce rapid zoom events. The next draw reads the latest crop.
        perform(#selector(retry), with: nil, afterDelay: 1.0 / 60, inModes: [.common])
      case .unsupported, nil:
        // Small images, legacy formats and system resource failures.
        contents = preview.image.cropping(to: source)
      }
    }
  }
}

struct PinContent: View {
  let state: PinBoard.Record
  let opacity: @MainActor (CGFloat) -> Void
  let setPinned: (Bool) -> Void
  let setClickThrough: (Bool) -> Void
  let close: () -> Void
  let hideAll: () -> Void
  let delete: () -> Void
  private var item: PinImage { state.item }
  private var pinned: Bool { state.pinned }
  private var clickThrough: Bool { state.clickThrough }
  private var zoom: PinZoom { state.zoom }
  @GestureState private var magnification: CGFloat = 1
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var current: PinZoom {
    var result = zoom
    result.set(zoom.scale * magnification)
    return result
  }
  private var percent: String { "\(Int((current.scale * 100).rounded()))%" }

  @State private var copied: Bool?
  private var copyResult: String { copied.map { $0 ? "已复制" : "未复制" } ?? "" }
  @State private var failure = false
  @State private var deleting = false

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    VStack(spacing: 0) {
      GeometryReader { geo in
        let size = current.size(
          image: CGSize(width: item.preview.width, height: item.preview.height), viewport: geo.size)
        ClayScroll([.horizontal, .vertical], preservesZoomFocus: true) {
          PinPreview(preview: item.display).frame(width: size.width, height: size.height)
        }.defaultScrollAnchor(.center, for: .alignment)
          .simultaneousGesture(
            MagnifyGesture().updating($magnification) { value, state, _ in
              state = value.magnification
            }.onEnded { state.zoom.set(zoom.scale * $0.magnification) }
          )
          .help("捏合缩放，放大后滚动查看。按 ⌘0 适应窗口。右键可隐藏或删除贴图")
          .contextMenu {
            Button("隐藏全部贴图", systemImage: "eye.slash", action: hideAll)
            Divider()
            Button("删除此贴图…", systemImage: "trash", role: .destructive) { deleting = true }
          }
      }
      HStack(spacing: 5) {
        Button {
          state.zoom.set(zoom.scale / 1.25)
        } label: {
          Image(systemName: "minus")
        }
        .disabled(zoom.scale <= PinZoom.range.lowerBound)
        .keyboardShortcut("-").accessibilityLabel("缩小").panelHint("缩小（⌘−）")
        Button { state.zoom.set(1) } label: { Text(percent).frame(width: 38) }
          .keyboardShortcut("0")
          .accessibilityLabel("适应窗口").accessibilityValue(percent).panelHint("适应窗口（⌘0）")
        Button {
          state.zoom.set(zoom.scale * 1.25)
        } label: {
          Image(systemName: "plus")
        }
        .disabled(zoom.scale >= PinZoom.range.upperBound)
        .keyboardShortcut("=").accessibilityLabel("放大").panelHint("放大（⌘=）")
        Button {
          setPinned(!pinned)
        } label: {
          Image(systemName: pinned ? "pin.fill" : "pin.slash")
            .foregroundStyle(pinned ? Color.studioAction : Color.primary)
        }
        .accessibilityAddTraits(pinned ? .isSelected : [])
        .accessibilityLabel(pinned ? "取消置顶" : "置顶贴图")
        .panelHint(pinned ? "取消置顶" : "置顶贴图")
        Button {
          setClickThrough(!clickThrough)
        } label: {
          Image(systemName: clickThrough ? "cursorarrow.click.badge.clock" : "cursorarrow")
            .foregroundStyle(clickThrough ? Color.studioAction : Color.primary)
        }
        .accessibilityAddTraits(clickThrough ? .isSelected : [])
        .accessibilityLabel(clickThrough ? "关闭鼠标穿透" : "开启鼠标穿透")
        .panelHint("开启鼠标穿透可点按下方窗口。右键点按七巧菜单栏图标，选择“找回穿透贴图”可恢复")
        Spacer(minLength: 0)
        PinOpacity(value: Binding(get: { state.alpha }, set: opacity))
          .frame(minWidth: 48, maxWidth: 156).accessibilityLabel("不透明度")
          .accessibilityValue("\(Int((state.alpha * 100).rounded()))%").panelHint("调整贴图不透明度")
        Button {
          copied = item.copy(to: .general)
        } label: {
          ViewThatFits(in: .horizontal) {
            Text(copied == nil ? "复制" : copyResult).frame(width: 38)
            Image(systemName: copied.map { $0 ? "checkmark" : "exclamationmark.triangle" } ?? "doc.on.doc")
              .frame(width: 14)
          }
        }.accessibilityLabel("复制贴图").accessibilityValue(copyResult)
        .panelHint(copied == nil ? "复制贴图" : copyResult)
        .task(id: copied) {
          if copied != nil {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { copied = nil }
          }
        }
        Button {
          let panel = NSSavePanel()
          panel.allowedContentTypes = [.png]
          panel.nameFieldStringValue = "七巧贴图.png"
          panel.level = .floating
          if panel.runModal() == .OK, let url = panel.url {
            guard EditorExport.accepts(url, format: .png), let destination = try? ShotSaveDestination(url)
            else { failure = true; return }
            Task {
              do { try await destination.write(item.png) }
              catch { failure = !ShotSaveDestination.offerRecovery(error) }
            }
          }
        } label: {
          ViewThatFits(in: .horizontal) {
            Text("保存…").fixedSize()
            Image(systemName: "square.and.arrow.down").frame(width: 14)
          }
        }.accessibilityLabel("保存贴图").panelHint("保存贴图")
        Button {
          if NSEvent.modifierFlags.contains(.option) { hideAll() } else { close() }
        } label: { Image(systemName: "xmark") }
          .keyboardShortcut(.cancelAction).accessibilityLabel("关闭贴图")
          .panelHint("按 Esc 关闭，可从菜单栏恢复。按住 ⌥ 点按可隐藏全部贴图")
      }.controlSize(.small).padding(8)
    }.frame(minWidth: 420, minHeight: 145).background(Color.cream).foregroundStyle(Color.ink).tint(
      .honey
    )
    .environment(\.clayQuiet, reduce)
    .buttonStyle(ClayButton())
    .alert("保存失败，请检查目标文件夹", isPresented: $failure) { Button("知道了") {} }
    .confirmationDialog("删除此贴图后无法恢复。", isPresented: $deleting, titleVisibility: .visible) {
      Button("删除贴图", role: .destructive, action: delete)
      Button("取消", role: .cancel) {}
    }
  }
}

private struct PinOpacity: View {
  @Binding var value: CGFloat
  @FocusState private var focused: Bool
  private func adjust(_ delta: CGFloat) { value = min(1, max(0.25, value + delta)) }

  var body: some View {
    GeometryReader { geo in
      let travel = max(1, geo.size.width - 16)
      let offset = travel * (value - 0.25) / 0.75
      ZStack(alignment: .leading) {
        Capsule().fill(Color.shadowClay.opacity(0.18)).frame(height: 6)
        Capsule().fill(Color.studioAction).frame(width: offset + 8, height: 6)
        Circle().fill(Color.cream).overlay(Circle().strokeBorder(Color.honey, lineWidth: 2))
          .frame(width: 16, height: 16)
          .background(Circle().fill(Color.honey.opacity(focused ? 0.18 : 0)).padding(-4))
          .offset(x: offset)
      }.frame(height: 28).contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { gesture in
            focused = true
            value = 0.25 + 0.75 * min(1, max(0, (gesture.location.x - 8) / travel))
          })
    }.frame(height: 28).focusable().focused($focused).focusEffectDisabled()
      .onKeyPress(.leftArrow) {
        adjust(-0.05)
        return .handled
      }
      .onKeyPress(.rightArrow) {
        adjust(0.05)
        return .handled
      }
      .accessibilityElement().accessibilityAdjustableAction { direction in
        adjust(direction == .increment ? 0.05 : -0.05)
      }
  }
}
