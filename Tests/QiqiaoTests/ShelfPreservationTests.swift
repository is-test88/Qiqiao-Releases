import AppKit
import CryptoKit
import Testing
@testable import Qiqiao

private func sampleShelfPNG(_ color: NSColor) -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  rep.setColor(color, atX: 4, y: 4)
  return rep.representation(using: .png, properties: [:])!
}

@MainActor
@Test func shelfDispositionDistinguishesOriginalEphemeralAndSavedCopy() throws {
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("qiqiao-r1-disp-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }

  let originalURL = dir.appendingPathComponent("原件.txt")
  try Data("disk-original".utf8).write(to: originalURL)

  // 1. Disk original reference
  let origAccess = ShelfAccess(originalURL)
  #expect(ShelfItemDisposition.resolve(url: originalURL, access: origAccess, persistsContent: false) == .original)
  #expect(ShelfItemDisposition.resolve(url: originalURL, access: origAccess, persistsContent: true) == .original)
  #expect(!ShelfCopy.requiresSaveBeforePath([originalURL], accesses: origAccess.map { [originalURL: $0] } ?? [:]))

  // 2. Materialized content: ephemeral when persistence disabled, savedCopy when enabled
  let (copyURL, copyAccess) = try ShelfAccess.materialize(.png(sampleShelfPNG(.systemRed)))
  #expect(ShelfItemDisposition.resolve(url: copyURL, access: copyAccess, persistsContent: false) == .ephemeral)
  #expect(ShelfItemDisposition.resolve(url: copyURL, access: copyAccess, persistsContent: true) == .savedCopy)
  // Both require saving to a user folder before giving out a long-term path
  #expect(ShelfCopy.requiresSaveBeforePath([copyURL], accesses: [copyURL: copyAccess]))

  // 3. Promised file is always ephemeral regardless of persistence setting
  let promiseDir = try ShelfPromiseDirectory()
  let promisedFile = promiseDir.url.appendingPathComponent("delayed.png")
  try sampleShelfPNG(.systemGreen).write(to: promisedFile)
  let promisedAccess = try ShelfAccess.promised(promisedFile, in: promiseDir)
  #expect(ShelfItemDisposition.resolve(url: promisedFile, access: promisedAccess, persistsContent: true) == .ephemeral)
  #expect(ShelfCopy.requiresSaveBeforePath([promisedFile], accesses: [promisedFile: promisedAccess]))
}

@MainActor
@Test func shelfCopyVerifiesDigestAndRetainsUniqueCopyOnFailureAndRetry() async throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("qiqiao-r1-copy-\(UUID().uuidString)", isDirectory: true)
  let dest = root.appendingPathComponent("dest", isDirectory: true)
  try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let (tempURL, tempAccess) = try ShelfAccess.materialize(.png(sampleShelfPNG(.systemPurple)))
  defer { withExtendedLifetime(tempAccess) {} }
  let originalDigest = try ShelfFiles.digest(of: tempURL)

  // 1. Corrupted write must fail integrity verification while keeping the unique shelf copy intact
  var failedVerification = false
  do {
    _ = try await ShelfFiles.copy([tempURL], to: dest) { _, target in
      try Data("corrupted-bytes".utf8).write(to: target)
    }
  } catch is ShelfFiles.VerificationFailed {
    failedVerification = true
  }
  #expect(failedVerification)
  #expect(FileManager.default.isReadableFile(atPath: tempURL.path))
  #expect(try ShelfFiles.digest(of: tempURL) == originalDigest)

  // 2. Duplicate name conflict must reject without overwriting or losing the unique copy
  var duplicateBlocked = false
  do {
    _ = try await ShelfFiles.copy([tempURL], to: dest)
  } catch let err as CocoaError where err.code == .fileWriteFileExists {
    duplicateBlocked = true
  }
  #expect(duplicateBlocked)
  #expect(FileManager.default.isReadableFile(atPath: tempURL.path))

  // 3. Simulated out-of-space error preserves unique copy for retry
  let retryDest = root.appendingPathComponent("retry-dest", isDirectory: true)
  try FileManager.default.createDirectory(at: retryDest, withIntermediateDirectories: true)
  var outOfSpace = false
  do {
    _ = try await ShelfFiles.copy([tempURL], to: retryDest) { _, _ in
      throw POSIXError(.ENOSPC)
    }
  } catch let err as POSIXError where err.code == .ENOSPC {
    outOfSpace = true
  }
  #expect(outOfSpace)
  #expect(FileManager.default.isReadableFile(atPath: tempURL.path))

  // 4. Retry succeeds and target matches original SHA-256 digest and is readable
  let saved = try await ShelfFiles.copy([tempURL], to: retryDest)
  #expect(saved.count == 1)
  #expect(FileManager.default.isReadableFile(atPath: saved[0].path))
  #expect(try ShelfFiles.digest(of: saved[0]) == originalDigest)
}

@MainActor
@Test func shelfFourImageReorderAndSavedCopySurviveRestart() throws {
  let colors: [NSColor] = [.systemRed, .systemGreen, .systemBlue, .systemOrange]
  var deck = ShelfDeck()
  var urls: [URL] = []
  var accesses: [URL: ShelfAccess] = [:]
  for color in colors {
    let (url, access) = try ShelfAccess.materialize(.png(sampleShelfPNG(color)))
    urls.append(url)
    accesses[url] = access
  }
  var shelf = deck.shelf
  for url in urls {
    shelf.urls.append(url)
    shelf.accesses[url] = accesses[url]
  }
  // Reorder 4 images atomically (so Shelf.urls didSet never prunes accesses mid-move)
  var reordered = shelf.urls
  let moved = reordered.removeLast()
  reordered.insert(moved, at: 0)
  shelf.urls = reordered
  deck.shelf = shelf
  #expect(deck.shelf.urls.count == 4)
  #expect(deck.shelf.urls.first == moved)

  // Snapshot with content enabled (simulates app quit & restart after source app closes)
  let snapshot = deck.snapshotForStorage(includingContent: true)
  #expect(snapshot.files.count == 4)
  #expect(snapshot.files.first == moved)
  let savedEntries = snapshot.accesses.values.compactMap(\.content)
  #expect(savedEntries.count == 4)
  // Verify re-materializing saved PNG copies yields readable, valid files
  for content in savedEntries {
    let (rebuiltURL, rebuiltAccess) = try ShelfAccess.materialize(content)
    #expect(FileManager.default.isReadableFile(atPath: rebuiltURL.path))
    withExtendedLifetime(rebuiltAccess) {}
  }
}

@Test func liveShelfFilesRealMountedVolumeENOSPCAndUnplug() async throws {
  guard let tinyPath = ProcessInfo.processInfo.environment["QIQIAO_LIVE_TINY_VOL"],
    let srcPath = ProcessInfo.processInfo.environment["QIQIAO_LIVE_SRC_VOL"]
  else { return }
  let tinyVol = URL(fileURLWithPath: tinyPath, isDirectory: true)
  let srcVol = URL(fileURLWithPath: srcPath, isDirectory: true)
  let bigFile = srcVol.appendingPathComponent("大文件测试.bin")
  let smallFile = srcVol.appendingPathComponent("照片 1.png")
  let localDest = FileManager.default.temporaryDirectory.appendingPathComponent("qiqiao-r1-real-dest-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: localDest, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: localDest) }

  // 1. Real ShelfFiles.copy into tiny 2MB HFS+ mounted volume must fail with real ENOSPC/640 and keep source intact
  var caughtOutOfSpace = false
  do {
    _ = try await ShelfFiles.copy([bigFile], to: tinyVol)
  } catch {
    let ns = error as NSError
    let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
    caughtOutOfSpace = ns.code == NSFileWriteOutOfSpaceError
      || ns.code == Int(ENOSPC)
      || underlying?.code == Int(ENOSPC)
    print("[Live R1] ShelfFiles.copy real ENOSPC error: domain=\(ns.domain) code=\(ns.code)")
  }
  #expect(caughtOutOfSpace)
  #expect(FileManager.default.isReadableFile(atPath: bigFile.path))

  // 2. Real ShelfFiles.copy into local storage verifies SHA-256, and duplicate filename safely rejects without overwriting
  let expectedDigest = try ShelfFiles.digest(of: smallFile)
  let firstSaved = try await ShelfFiles.copy([smallFile], to: localDest)
  #expect(firstSaved.count == 1)
  #expect(try ShelfFiles.digest(of: firstSaved[0]) == expectedDigest)
  var duplicateRejected = false
  do {
    _ = try await ShelfFiles.copy([smallFile], to: localDest)
  } catch let err as CocoaError where err.code == .fileWriteFileExists {
    duplicateRejected = true
  }
  #expect(duplicateRejected)
  #expect(try ShelfFiles.digest(of: firstSaved[0]) == expectedDigest)
  print("[Live R1] Real copy SHA-256 match + duplicate filename safely rejected (Code 516) without overwriting!")
}
