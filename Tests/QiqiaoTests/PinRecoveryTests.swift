import AppKit
import ImageIO
import SwiftUI
import Testing
import zlib
@testable import Qiqiao

@MainActor private struct PinFixture {
  let suite = "qiqiao.test.pin-recovery.\(UUID())"
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let defaults: UserDefaults
  let board: PinBoard
  let image: PinImage

  init() throws {
    _ = NSApplication.shared
    defaults = try #require(UserDefaults(suiteName: suite))
    board = PinBoard(defaults: defaults, storageDirectory: directory)
    let context = try #require(CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
    let preview = try #require(context.makeImage())
    let png = try #require(NSBitmapImageRep(cgImage: preview).representation(using: .png, properties: [:]))
    image = PinImage(png: png, preview: preview)
  }

  var panels: [NSPanel] {
    NSApp.windows.compactMap { $0 as? NSPanel }.filter { $0.delegate === board }
  }

  func clean() {
    board.closeAll()
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: directory)
  }
}

@MainActor @Test func pinRecoveryRetainsFrameAndInteractionWithoutFocusingOrWriting() throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  let board = sample.board
  try #require(board.show(sample.image, alpha: 0.5, pinned: false, clickThrough: true))
  let panel = try #require(sample.panels.first)
  let frame = panel.frame
  #expect(panel.animationBehavior == .none)
  #expect(panel.styleMask.contains(.nonactivatingPanel) && !panel.isKeyWindow && !panel.isRestorable)
  panel.cancelOperation(nil)
  #expect(board.count == 0 && board.canReopen)
  #expect(panel.contentView == nil && panel.delegate == nil)
  try #require(board.reopenLast())
  let restored = try #require(sample.panels.first)
  #expect(restored.animationBehavior == .none)
  #expect(restored !== panel && restored.frame == frame)
  #expect(!restored.isFloatingPanel && restored.level == .normal)
  #expect(restored.alphaValue == 0.5 && restored.ignoresMouseEvents)
  #expect(!restored.isKeyWindow && !board.canReopen)
  board.restoreClickThroughAll()
  #expect(!restored.ignoresMouseEvents && board.clickThroughCount == 0)
  board.setClickThrough(true, for: restored)
  board.toggleHideAll()
  #expect(!restored.isVisible && board.hiddenAll)
  board.toggleHideAll()
  #expect(restored.isVisible && !restored.isKeyWindow)
  #expect(restored.frame == frame && restored.alphaValue == 0.5 && restored.ignoresMouseEvents)
  board.delete(restored)
  #expect(board.count == 0 && !board.reopenLast())
  #expect(!FileManager.default.fileExists(atPath: sample.directory.path))
}

@MainActor @Test func pinRecoveryStaysHiddenAndRespectsSharedCapacity() throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  let board = sample.board
  try #require(board.show(sample.image))
  let first = try #require(sample.panels.first)
  // Same PNG, independent panels. Reopening a closed one must not reveal the group.
  try #require(board.show(sample.image, alpha: 0.5))
  first.close()
  board.hideAll()
  try #require(board.reopenLast())
  #expect(board.hiddenAll && sample.panels.count == 2 && sample.panels.allSatisfy { !$0.isVisible })
  for panel in sample.panels { panel.close() }
  #expect(board.canReopen)
  try #require(board.show(sample.image))
  board.hideAll()
  for _ in 1..<12 { try #require(board.show(sample.image)) }
  #expect(board.count == 12 && !board.canReopen && !board.show(sample.image))
  for panel in sample.panels { panel.close() }
  for _ in 0..<3 { try #require(board.reopenLast()) }
  #expect(!board.reopenLast() && board.count == 3)
  sample.panels.first?.close()
  board.closeAll()
  #expect(!board.hiddenAll && board.count == 0 && !board.reopenLast())
}

@MainActor @Test func pinRecoveryEvictsCachedBytesBeforeRejectingLivePins() throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  let board = sample.board
  // Share the same synthetic payload across windows. The board accounts for
  // each copy, so this exercises the 256 MiB limit without allocating it.
  let heavy = PinImage(png: Data(count: 24 * 1024 * 1024), preview: sample.image.preview)
  try #require(board.show(heavy))
  let old = try #require(sample.panels.first)
  try #require(board.show(sample.image))
  board.hideAll()
  old.close()
  for _ in 0..<9 { try #require(board.show(heavy)) }
  #expect(board.canReopen)
  try #require(board.show(heavy))
  #expect(!board.canReopen && board.count == 11)
  #expect(!board.show(heavy))
  #expect(board.show(sample.image))
}

@MainActor @Test func pinRecoveryNeverRelaunchesClosedOrDeletedCopies() async throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  let board = sample.board
  board.restoreOnLaunch = true
  let ids = [UUID(), UUID(), UUID()]
  for i in ids.indices {
    try #require(board.show(sample.image, id: ids[i], alpha: [0.5, 0.75, 1][i]))
  }
  let closed = try #require(sample.panels.first { $0.alphaValue == 0.5 })
  let deleted = try #require(sample.panels.first { $0.alphaValue == 0.75 })
  closed.close()
  board.delete(deleted)
  #expect(board.canReopen && board.count == 1)
  let saved = try FileManager.default.contentsOfDirectory(atPath: sample.directory.path)
  #expect(Set(saved) == Set(["manifest.json", ids[2].uuidString + ".png"]))
  board.shutdown()
  #expect(!board.canReopen && !board.reopenLast())
  let next = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { next.closeAll() }
  await next.restoreSavedPins()
  #expect(next.count == 1 && !next.canReopen)
  next.closeAll()
  #expect(!FileManager.default.fileExists(atPath: sample.directory.path))
  await next.restoreSavedPins()
  #expect(next.count == 0 && !next.canReopen)
}

@MainActor @Test func pinRecoveryUsesLargestScreenIntersectionAndHandlesDisconnects() {
  let screens = [CGRect(x: -1280, y: 0, width: 1280, height: 768),
                 CGRect(x: 0, y: 0, width: 1680, height: 1050)]
  let frame = CGRect(x: -410, y: 400, width: 460, height: 340)
  #expect(PinBoard.screenIndex(for: frame, in: screens) == 0)
  #expect(PinBoard.screenIndex(for: frame.offsetBy(dx: 360, dy: 0), in: screens) == 1)
  #expect(PinBoard.screenIndex(for: frame.offsetBy(dx: -200, dy: 0), in: [screens[1]]) == nil)
}

@MainActor @Test(.enabled(if: geteuid() != 0))
func pinRecoveryDeniesStaleImagesWhenTheDirectoryIsReadOnly() async throws {
  let sample = try PinFixture()
  let fm = FileManager.default
  func makeWritable(_ enabled: Bool) throws {
    try fm.setAttributes([.posixPermissions: enabled ? 0o700 : 0o500], ofItemAtPath: sample.directory.path)
  }
  defer { try? makeWritable(true); sample.clean() }
  let board = sample.board
  var warnings = 0
  board.cleanupFailed = { warnings += 1 }
  board.restoreOnLaunch = true
  let id = UUID()
  try #require(board.show(sample.image, id: id, clickThrough: true))
  try #require(board.show(sample.image))
  let stale = sample.directory.appendingPathComponent(id.uuidString + ".png")
  let panel = try #require(sample.panels.first { $0.ignoresMouseEvents })
  try makeWritable(false)
  board.delete(panel)
  #expect(warnings == 1 && board.cleanupPending && !board.canReopen)
  try #require(fm.fileExists(atPath: stale.path))
  board.shutdown()

  let next = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { next.shutdown() }
  await next.restoreSavedPins()
  #expect(next.count == 1 && next.clickThroughCount == 0 && !next.retryCleanup())
  try makeWritable(true)
  #expect(next.retryCleanup() && !next.cleanupPending)
  #expect(!fm.fileExists(atPath: stale.path))
  try makeWritable(false)
  next.closeAll()
  #expect(next.cleanupPending && !next.reopenLast())
  let final = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { final.shutdown() }
  await final.restoreSavedPins()
  #expect(final.count == 0 && final.cleanupPending)
  try makeWritable(true)
  #expect(final.retryCleanup())
  #expect(!fm.fileExists(atPath: sample.directory.path))
}

@MainActor @Test func pinRecoveryLegacyManifestTimeoutAndRetryKeepUserOriginal() async throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  try FileManager.default.createDirectory(at: sample.directory, withIntermediateDirectories: false)
  let original = sample.directory.appendingPathComponent("原始导出.png")
  try sample.image.png.write(to: original)
  let id = UUID()
  let cached = sample.directory.appendingPathComponent(id.uuidString + ".png")
  try sample.image.png.write(to: cached)
  // Old opt-in v1 manifest, including an entry from a disconnected display.
  let data = Data("""
    [{"id":"\(id.uuidString)","frame":[[-9000,250],[480,250]],"alpha":0.5,"pinned":false,"clickThrough":true}]
    """.utf8)
  try data.write(to: sample.directory.appendingPathComponent("manifest.json"))
  sample.defaults.set(true, forKey: PinBoard.restoreKey)
  let board = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory) { _ in
    throw URLError(.timedOut)
  }
  defer { board.shutdown() }
  await board.restoreSavedPins()
  try #require(board.count == 1 && board.clickThroughCount == 1)
  let panel = try #require(NSApp.windows.first { $0.delegate === board })
  #expect(NSScreen.screens.contains { $0.visibleFrame.intersects(panel.frame) })
  #expect(panel.alphaValue == 0.5 && panel.ignoresMouseEvents)
  board.restoreOnLaunch = false
  #expect(board.cleanupPending && !board.retryCleanup())
  #expect(try Data(contentsOf: original) == sample.image.png)
  board.shutdown()
  let next = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { next.shutdown() }
  #expect(next.cleanupPending)
  await next.restoreSavedPins()
  #expect(!next.cleanupPending && next.count == 0)
  #expect(!FileManager.default.fileExists(atPath: cached.path))
  #expect(try Data(contentsOf: original) == sample.image.png)
}

@MainActor @Test func pinRecoveryHiddenPinReportsHowToShowWithoutExposingOtherWindows() async throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  let board = sample.board
  try #require(board.show(sample.image))
  #expect(board.pinCompletion == .pinned)
  board.hideAll()
  let panel = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 620),
    styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
  panel.isReleasedWhenClosed = false
  let clipboard = NSPasteboard.withUniqueName()
  defer { panel.finish(); clipboard.releaseGlobally() }
  let revision = clipboard.changeCount
  let quick = QuickDestination(defaults: sample.defaults, read: { nil }, replace: { _ in
    Issue.record("A pin must not need a bookmark")
  })
  var delivered: ShotCompletion?
  var note = ""
  let editor = Editor(image: sample.image.preview, pins: board, reading: EditorReading(), quick: quick,
    activity: panel.activity, filenameDefaults: sample.defaults, copyBoard: {
      Issue.record("A pin must not touch the clipboard"); return clipboard
    }) { result, message in delivered = result; note = message }
  let view = NSHostingView(rootView: editor)
  panel.contentView = view
  view.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(120))
  // Deliver only to the test window, without posting to the system event queue.
  let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 35, keyDown: true))
  key.flags = [.maskCommand]
  let event = try #require(NSEvent(cgEvent: key))
  try #require(panel.performKeyEquivalent(with: event))
  let deadline = ContinuousClock.now + .seconds(4)
  while delivered == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
  #expect(delivered == .pinnedHidden && note == board.pinMessage)
  #expect(clipboard.changeCount == revision)
  #expect(board.count == 2 && sample.panels.allSatisfy { !$0.isVisible })
  #expect(board.pinCompletion == .pinnedHidden)
  let message = board.pinMessage
  #expect(message.contains("隐藏") && message.contains("恢复全部贴图") && !message.contains("置顶"))
  #expect(ShotSignals.request(board.pinCompletion).content.body == message + "。")
  board.showAll()
  #expect(sample.panels.count == 2 && sample.panels.allSatisfy { $0.isVisible && !$0.isKeyWindow })
  #expect(board.pinCompletion == .pinned && board.pinMessage == "已置顶贴图")
}

// A valid, safe-to-copy, private ancillary PNG chunk carrying another entire
// image. ImageIO accepts and displays the innocuous primary raster normally.
private func pinWithHiddenPNG(_ primary: Data, hidden: Data) -> Data {
  let block = Data("qpQa".utf8) + hidden
  let crc = block.withUnsafeBytes { bytes in
    crc32_z(0, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
  }
  func network(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
  var result = Data(primary.prefix(33))
  result.append(network(UInt32(hidden.count)))
  result.append(block)
  result.append(network(UInt32(crc)))
  result.append(primary.dropFirst(33))
  return result
}

@MainActor @Test func pinRecoveryStripsHiddenSourceBeforeLegacyMigrationCopyAndSave() async throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  let colors = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  let ctx = try #require(CGContext(data: nil, width: 2400, height: 72, bitsPerComponent: 16,
    bytesPerRow: 2400 * 8, space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      | CGBitmapInfo.byteOrder16Little.rawValue))
  ctx.setFillColor(red: 0.1, green: 0.8, blue: 0.9, alpha: 1)
  ctx.fill(CGRect(x: 0, y: 0, width: 2400, height: 72))
  let raster = try #require(ctx.makeImage())
  let primary = try Flatten.encodePNG(raster)
  let poisoned = pinWithHiddenPNG(primary, hidden: sample.image.png)
  let original = try #require(CGImageSourceCreateWithData(poisoned as CFData, nil))
  try #require(CGImageSourceCreateImageAtIndex(original, 0, nil) != nil)
  try #require(CGImageSourceGetStatus(original) == .statusComplete)
  try #require(poisoned.range(of: sample.image.png) != nil && !ExportRasterAudit.isCleanPNG(poisoned))
  let id = UUID()
  let cache = sample.directory.appendingPathComponent(id.uuidString + ".png")
  let manifest = sample.directory.appendingPathComponent("manifest.json")
  try FileManager.default.createDirectory(at: sample.directory, withIntermediateDirectories: false)
  try poisoned.write(to: cache)
  try Data("""
    [{"id":"\(id.uuidString)","frame":[[0,0],[480,250]],"alpha":1,"pinned":true,"clickThrough":false}]
    """.utf8).write(to: manifest)
  sample.defaults.set(true, forKey: PinBoard.restoreKey)
  let board = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { board.shutdown() }
  await board.restoreSavedPins()
  try #require(board.count == 1)
  let entries = try JSONDecoder().decode([PinBoard.SavedPin].self, from: Data(contentsOf: manifest))
  let saved = try #require(entries.first)
  let stamp = try #require(saved.file)
  #expect(saved.cacheVersion == 2 && saved.id == id && stamp.sha256.count == 32)
  let cached = try Data(contentsOf: cache)
  #expect(ExportRasterAudit.isCleanPNG(cached) && cached.range(of: sample.image.png) == nil)
  let result = try await PinCacheFile.restore(cache, expected: stamp)
  try #require(result.image.preview.width == 2048)
  let pasteboard = NSPasteboard.withUniqueName()
  defer { pasteboard.releaseGlobally() }
  try #require(result.image.copy(to: pasteboard))
  let copied = try #require(pasteboard.data(forType: .png))
  let savedURL = sample.directory.appendingPathComponent("另存副本.png")
  try await ShotSaveDestination(savedURL).write(result.image.png)
  let file = try Data(contentsOf: savedURL)
  #expect(copied == file && file == result.image.png)
  #expect(ExportRasterAudit.isCleanPNG(file) && file.range(of: sample.image.png) == nil)
  let source = try #require(CGImageSourceCreateWithData(file as CFData, nil))
  let full = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  #expect(full.width == 2400 && full.height == 72 && full.bitsPerComponent == 16)
  #expect(full.colorSpace?.name == CGColorSpace.displayP3)
}

@MainActor @Test func pinRecoveryRejectsReplacedAndModifiedCacheAndSanitizesMatchingStamp() async throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  sample.board.restoreOnLaunch = true
  let id = UUID()
  let cache = sample.directory.appendingPathComponent(id.uuidString + ".png")
  let clean = try Flatten.encodePNG(sample.image.preview)
  let poisoned = pinWithHiddenPNG(clean, hidden: sample.image.png)
  let original = try PinCacheFile.store(clean, at: cache)
  try clean.write(to: cache, options: .atomic)
  await #expect(throws: CocoaError.self) { try await PinCacheFile.restore(cache, expected: original) }

  let matching = try PinCacheFile.store(poisoned, at: cache)
  let sanitized = try await PinCacheFile.restore(cache, expected: matching)
  #expect(sanitized.image.png.range(of: sample.image.png) == nil && sanitized.file == nil)

  try #require(sample.board.show(sample.image, id: id))
  sample.board.shutdown()
  let manifest = sample.directory.appendingPathComponent("manifest.json")
  let entries = try JSONDecoder().decode([PinBoard.SavedPin].self, from: Data(contentsOf: manifest))
  let stamp = try #require(entries.first?.file)
  let handle = try FileHandle(forWritingTo: cache)
  try handle.truncate(atOffset: 0)
  try handle.write(contentsOf: poisoned)
  try handle.close()
  var info = stat()
  try #require(lstat(cache.path, &info) == 0 && info.st_ino == stamp.inode)
  await #expect(throws: CocoaError.self) { try await PinCacheFile.restore(cache, expected: stamp) }
  let next = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { next.shutdown() }
  await next.restoreSavedPins()
  #expect(next.count == 0 && !next.canReopen && next.restorePending)
  #expect(try Data(contentsOf: cache) == poisoned)
  #expect(try JSONDecoder().decode([PinBoard.SavedPin].self, from: Data(contentsOf: manifest)).first?.file == stamp)
  next.closeAll()
  #expect(!next.restorePending && !FileManager.default.fileExists(atPath: cache.path))
}

@MainActor @Test func pinRecoveryKeepsTemporarilyMissingImageAcrossOtherChangesAndRetriesOnce() async throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  let fm = FileManager.default
  let (missing, live, added) = (UUID(), UUID(), UUID())
  let original = sample.directory.appendingPathComponent(missing.uuidString + ".png")
  let parked = sample.directory.appendingPathComponent("temporarily-unavailable")
  let manifest = sample.directory.appendingPathComponent("manifest.json")
  func savedIDs() throws -> Set<UUID> {
    let entries = try JSONDecoder().decode([PinBoard.SavedPin].self, from: Data(contentsOf: manifest))
    return Set(entries.map(\.id))
  }
  sample.board.restoreOnLaunch = true
  try #require(sample.board.show(sample.image, id: missing, clickThrough: true))
  try #require(sample.board.show(sample.image, id: live))
  sample.board.shutdown()
  try fm.moveItem(at: original, to: parked)
  let next = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { next.shutdown() }
  var notices = 0
  next.restoreFailed = { notices += 1 }
  await next.restoreSavedPins()
  #expect(next.count == 1 && next.restorePending && next.clickThroughCount == 0 && notices == 1)
  #expect(try savedIDs() == Set([missing, live]))
  let current = try #require(NSApp.windows.first { $0.delegate === next } as? NSPanel)
  next.delete(current)
  try #require(next.show(sample.image, id: added))
  #expect(try savedIDs() == Set([missing, added]))
  try fm.moveItem(at: parked, to: original)
  await next.restoreSavedPins()
  #expect(next.count == 2 && !next.restorePending && next.clickThroughCount == 1)
  await next.restoreSavedPins()
  #expect(next.count == 2 && !next.restorePending && notices == 1)
  #expect(try savedIDs() == Set([missing, added]))
}

@MainActor @Test func pinRecoveryUnreadableManifestCannotBeOverwrittenByANewPin() async throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  let fm = FileManager.default
  let id = UUID()
  sample.board.restoreOnLaunch = true
  try #require(sample.board.show(sample.image, id: id, clickThrough: true))
  sample.board.shutdown()
  let cache = sample.directory.appendingPathComponent(id.uuidString + ".png")
  let manifest = sample.directory.appendingPathComponent("manifest.json")
  let parked = sample.directory.appendingPathComponent("pending-manifest")
  try fm.moveItem(at: manifest, to: parked)
  let next = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { next.shutdown() }
  // A user can pin another shot before the async launch task gets its first turn.
  try #require(next.show(sample.image))
  await next.restoreSavedPins()
  #expect(next.restorePending && next.count == 1 && !fm.fileExists(atPath: manifest.path))
  #expect(try Data(contentsOf: cache) == sample.image.png)
  try fm.moveItem(at: parked, to: manifest)
  await next.restoreSavedPins()
  #expect(!next.restorePending && next.count == 2 && next.clickThroughCount == 1)
  #expect(try JSONDecoder().decode([PinBoard.SavedPin].self, from: Data(contentsOf: manifest)).count == 2)
}

@MainActor @Test(.enabled(if: geteuid() != 0), arguments: [false, true])
func pinRecoveryUnreadableBytesSurviveUntilRetryOrExplicitOptOut(optOut: Bool) async throws {
  let sample = try PinFixture()
  let id = UUID()
  let fm = FileManager.default
  let cache = sample.directory.appendingPathComponent(id.uuidString + ".png")
  defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cache.path); sample.clean() }
  sample.board.restoreOnLaunch = true
  try #require(sample.board.show(sample.image, id: id))
  sample.board.shutdown()
  try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: cache.path)
  let next = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { next.shutdown() }
  await next.restoreSavedPins()
  try #require(next.count == 0 && next.restorePending && fm.fileExists(atPath: cache.path))
  if optOut {
    next.restoreOnLaunch = false
    #expect(!next.restorePending && !fm.fileExists(atPath: cache.path))
    await next.restoreSavedPins()
    #expect(next.count == 0)
  } else {
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cache.path)
    #expect(try Data(contentsOf: cache) == sample.image.png)
    await next.restoreSavedPins()
    #expect(next.count == 1 && !next.restorePending)
  }
}

@MainActor @Test func pinRecoveryUsesPinBudgetAbove128MiBAndStillStripsPrivateBlocks() async throws {
  let sample = try PinFixture()
  defer { sample.clean() }
  let fm = FileManager.default
  try fm.createDirectory(at: sample.directory, withIntermediateDirectories: false)
  let cache = sample.directory.appendingPathComponent(UUID().uuidString + ".png")
  // Stream a valid large input without keeping another 128 MiB fixture in RAM.
  let secret = Data(repeating: 0x67, count: 1024 * 1024)
  let privateBlock = pinWithHiddenPNG(sample.image.png, hidden: secret)[33..<(33 + 12 + secret.count)]
  try sample.image.png.prefix(33).write(to: cache)
  let file = try FileHandle(forWritingTo: cache)
  try file.seekToEnd()
  for _ in 0..<128 { try file.write(contentsOf: privateBlock) }
  try file.write(contentsOf: sample.image.png.dropFirst(33))
  try file.close()
  let size = try #require(ShelfImageInput(cache).byteCount)
  try #require(size > 128 * 1024 * 1024 && size < 256 * 1024 * 1024)
  let restored = try await PinCacheFile.restore(cache, expected: nil)
  #expect(restored.image.png.count < secret.count && ExportRasterAudit.isCleanPNG(restored.image.png))
  #expect(restored.image.preview.width == sample.image.preview.width && restored.file == nil)
}

@MainActor @Test(.enabled(if: geteuid() != 0))
func pinRecoverySaveRetryKeepsLivePinsAndDoesNotSpamOnAutomaticWrites() async throws {
  let sample = try PinFixture()
  let fm = FileManager.default
  defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sample.directory.path); sample.clean() }
  let board = sample.board
  var notices = 0
  board.restoreFailed = { notices += 1 }
  board.restoreOnLaunch = true
  try #require(board.show(sample.image))
  let manifest = sample.directory.appendingPathComponent("manifest.json")
  let before = try Data(contentsOf: manifest)
  try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: sample.directory.path)
  try #require(board.show(sample.image))
  board.persistIfEnabled()
  #expect(board.count == 2 && board.restorePending && notices == 1)
  #expect(try Data(contentsOf: manifest) == before)
  await board.restoreSavedPins()
  #expect(board.restorePending && notices == 2)
  try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sample.directory.path)
  await board.restoreSavedPins()
  #expect(!board.restorePending && notices == 2)
  board.shutdown()
  let next = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { next.shutdown() }
  await next.restoreSavedPins()
  #expect(next.count == 2 && !next.restorePending)
}

enum PinRestoreInterruption: CaseIterable, Sendable {
  case reopenAndAdd, close, delete, deleteAll, disableRestoration, tamper, missing, cancelReader, retryOnExit
  case retryAfterRemovalFailure

  var changesPermissions: Bool { self == .retryOnExit || self == .retryAfterRemovalFailure }
}

@MainActor @Test(arguments: PinRestoreInterruption.allCases.filter { !$0.changesPermissions || geteuid() != 0 })
func pinRecoveryShutdownPreservesOnlyIntendedPinsWhileTheNextImageIsDecoding(
  action: PinRestoreInterruption
) async throws {
  let sample = try PinFixture()
  let fm = FileManager.default
  func permissions(_ enabled: Bool) throws {
    try fm.setAttributes([.posixPermissions: enabled ? 0o700 : 0o500], ofItemAtPath: sample.directory.path)
  }
  defer {
    if action.changesPermissions { try? permissions(true) }
    sample.clean()
  }
  sample.board.restoreOnLaunch = true
  let initial = [UUID(), UUID()]
  for id in initial { try #require(sample.board.show(sample.image, id: id)) }
  sample.board.shutdown()

  let session = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  let (paused, signal) = AsyncStream<Void>.makeStream()
  let (release, resume) = AsyncStream<Void>.makeStream()
  var reads = [URL]()
  let reader = Task { @MainActor in
    defer { signal.finish() }
    await session.restoreSavedPins { url, stamp in
      reads.append(url)
      if reads.count == 2 {
        // Block the second read, without relying on the decoder's speed or
        // assuming which entry the manifest will yield first.
        signal.yield(())
        for await _ in release { break }
      }
      return try await PinCacheFile.restore(url, expected: stamp)
    }
  }
  defer { reader.cancel(); resume.finish(); session.shutdown() }
  var iterator = paused.makeAsyncIterator()
  let reached = await iterator.next() != nil
  try #require(reached && reads.count == 2 && session.count == 1)
  let panel = try #require(NSApp.windows.first { $0.delegate === session } as? NSPanel)
  let manifest = sample.directory.appendingPathComponent("manifest.json")
  func manifestIDs() throws -> Set<UUID> {
    let saved = try JSONDecoder().decode([PinBoard.SavedPin].self, from: Data(contentsOf: manifest))
    return Set(saved.map(\.id))
  }
  let first = try #require(UUID(uuidString: reads[0].deletingPathExtension().lastPathComponent))
  let parked = sample.directory.appendingPathComponent("paused-original")
  let firstFile = reads[0], pendingFile = reads[1]
  var expectedPending = try Data(contentsOf: pendingFile)
  var expectedIDs = Set(initial)
  switch action {
  case .close:
    panel.close()
    #expect(session.canReopen)
    expectedIDs.remove(first)
  case .delete:
    session.delete(panel)
    #expect(!session.canReopen)
    expectedIDs.remove(first)
  case .deleteAll:
    session.closeAll()
    expectedIDs.removeAll()
  case .disableRestoration:
    session.restoreOnLaunch = false
    expectedIDs.removeAll()
  case .retryAfterRemovalFailure:
    try permissions(false)
    panel.close()
    #expect(session.cleanupPending && fm.fileExists(atPath: firstFile.path))
    try #require(session.reopenLast())
    try permissions(true)
  case .reopenAndAdd, .tamper, .missing, .cancelReader, .retryOnExit:
    if action == .tamper {
      expectedPending = pinWithHiddenPNG(expectedPending, hidden: sample.image.png)
      try expectedPending.write(to: pendingFile, options: .atomic)
    }
    if action == .missing { try fm.moveItem(at: pendingFile, to: parked) }
    panel.close()
    #expect(!fm.fileExists(atPath: firstFile.path))
    #expect(try manifestIDs() == Set(initial).subtracting([first]))
    if action == .retryOnExit { try permissions(false) }
    try #require(session.reopenLast())
    let newID = UUID()
    try #require(session.show(sample.image, id: newID))
    expectedIDs.insert(newID)
    if action == .retryOnExit {
      #expect(!fm.fileExists(atPath: firstFile.path))
      try permissions(true)
    } else {
      #expect(fm.fileExists(atPath: firstFile.path))
      #expect(try manifestIDs() == expectedIDs)
    }
  }
  if action == .cancelReader {
    reader.cancel()
    resume.finish()
    await reader.value
    #expect(session.restorePending)
  }
  session.shutdown()
  #expect(session.count == 0 && !session.canReopen)
  let atExit = try? Data(contentsOf: manifest)
  resume.finish()
  await reader.value
  #expect((try? Data(contentsOf: manifest)) == atExit)

  if expectedIDs.isEmpty {
    #expect(atExit == nil && !fm.fileExists(atPath: pendingFile.path))
  } else if action == .retryAfterRemovalFailure {
    let ids = try manifestIDs()
    #expect(ids.count == 2 && !ids.contains(first) && ids.isSuperset(of: Set(initial).subtracting([first])))
    #expect(try Data(contentsOf: pendingFile) == expectedPending)
  } else {
    #expect(try manifestIDs() == expectedIDs)
    #expect(try Data(contentsOf: action == .missing ? parked : pendingFile) == expectedPending)
  }
  let final = PinBoard(defaults: sample.defaults, storageDirectory: sample.directory)
  defer { final.shutdown() }
  await final.restoreSavedPins()
  if action == .retryAfterRemovalFailure {
    #expect(!fm.fileExists(atPath: firstFile.path) && !final.cleanupPending)
  }
  if action == .tamper || action == .missing {
    #expect(final.count == expectedIDs.count - 1 && final.restorePending)
    #expect(try manifestIDs() == expectedIDs)
    if action == .tamper {
      #expect(try Data(contentsOf: pendingFile) == expectedPending)
      return
    }
    try fm.moveItem(at: parked, to: pendingFile)
    await final.restoreSavedPins()
  }
  #expect(final.count == expectedIDs.count && !final.restorePending && !final.canReopen)
}
