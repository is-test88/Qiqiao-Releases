import AppKit
import Darwin
import Foundation
import Testing

@testable import Qiqiao

private struct PublicationSample {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let png: Data

  init() throws {
    let writer = try PNGScanlines(width: 2, height: 1)
    try [UInt8](repeating: 255, count: 8).withUnsafeBytes {
      try writer.append($0, rowBytes: 8, rows: 1, premultiplied: false)
    }
    png = try writer.finish()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  }

  func clean() { try? FileManager.default.removeItem(at: root) }

  // A different open file description writes the same number of bytes. Size,
  // inode and mtime are intentionally unchanged. Only ctime and contents differ.
  func alter(_ url: URL, original: Data? = nil, restoreTime: Bool = true) throws {
    let other = try FileHandle(forUpdating: url)
    defer { try? other.close() }
    var before = stat(), after = stat()
    try #require(fstat(other.fileDescriptor, &before) == 0)
    let expected = original ?? png
    try #require(before.st_size == expected.count && expected.first != 0)
    try other.write(contentsOf: Data([0]))
    try other.synchronize()
    if restoreTime {
      let times = [before.st_atimespec, before.st_mtimespec]
      try #require(futimens(other.fileDescriptor, times) == 0)
    }
    try #require(fstat(other.fileDescriptor, &after) == 0)
    #expect(before.st_ino == after.st_ino && before.st_size == after.st_size)
    if restoreTime {
      #expect(before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec)
      #expect(before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec)
    }
    #expect(try Data(contentsOf: url).first == 0)
  }
}

@Test(arguments: ["new", "replace", "promise"])
func publicationIntegrityRejectsAChangedStreamBeforeAnySave(mode: String) throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let target = sample.root.appendingPathComponent("saved.png")
  let old = Data([81, 82, 83])
  if mode == "replace" { try old.write(to: target) }
  let destination = try ShotSaveDestination(target)
  #expect(throws: ShotSaveDestination.Failure.changed) {
    try destination.publish(readBack: mode == "promise") { stream in
      try stream.write(contentsOf: sample.png)
      var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
      let staged = try path.withUnsafeMutableBufferPointer { buffer in
        let base = try #require(buffer.baseAddress)
        try #require(fcntl(stream.handle.fileDescriptor, F_GETPATH, base) == 0)
        return URL(fileURLWithFileSystemRepresentation: base, isDirectory: false, relativeTo: nil)
      }
      try sample.alter(staged)
    }
  }
  if mode == "replace" { #expect(try Data(contentsOf: target) == old) }
  else { #expect(!FileManager.default.fileExists(atPath: target.path)) }
}

@Test func publicationIntegrityShelfCaptureChecksBytesBeforeRename() throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let source = sample.root.appendingPathComponent("source.png")
  let output = sample.root.appendingPathComponent("copy.png")
  try sample.png.write(to: source)
  let publication = try ShelfFilePublication(in: ShelfImageDestination(sample.root))
  #expect(throws: ShelfImages.Failure.changed) {
    try publication.publish(output, progress: { _ in Issue.record("unexpected progress") }) { staged in
      try publication.stageCapture(ShelfImageInput(source), at: staged)
      try sample.alter(staged)
    } verify: { Issue.record("a corrupted capture became visible") }
  }
  #expect(publication.completed == 0)
  #expect(!FileManager.default.fileExists(atPath: output.path))
  #expect(try Data(contentsOf: source) == sample.png)
  try publication.publish(output, progress: { _ in }) { staged in
    try publication.stageCapture(ShelfImageInput(source), at: staged)
  } verify: {
    let result = try Data(contentsOf: output)
    #expect(result == sample.png)
  }
  #expect(publication.completed == 1)
}

@Test func publicationIntegrityShelfCapturePreservesAnUnrelatedReplacement() throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let source = sample.root.appendingPathComponent("source.png")
  let output = sample.root.appendingPathComponent("copy.png")
  try sample.png.write(to: source)
  let other = Data([77, 88])
  func attempt() throws -> URL {
    let publication = try ShelfFilePublication(in: ShelfImageDestination(sample.root))
    var replacement: URL?
    #expect(throws: ShelfImages.Failure.changed) {
      try publication.publish(output, progress: { _ in Issue.record("unexpected progress") }) { staged in
        try publication.stageCapture(ShelfImageInput(source), at: staged)
        try other.write(to: staged, options: .atomic)
        replacement = staged
      } verify: { Issue.record("a substitution became visible") }
    }
    #expect(publication.completed == 0)
    return try #require(replacement)
  }
  let replacement = try attempt()
  defer {
    try? FileManager.default.removeItem(at: replacement)
    rmdir(replacement.deletingLastPathComponent().path)
  }
  #expect(try Data(contentsOf: replacement) == other)
  #expect(!FileManager.default.fileExists(atPath: output.path))
}

@Test func publicationIntegrityShelfCaptureChecksRevisionDuringReceiverReadback() throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let source = sample.root.appendingPathComponent("source.png")
  let output = sample.root.appendingPathComponent("copy.png")
  try sample.png.write(to: source)
  let publication = try ShelfFilePublication(in: ShelfImageDestination(sample.root))
  #expect(throws: ShelfRelocation.Failure.changed) {
    try publication.publish(output, progress: { _ in Issue.record("unexpected progress") }) { staged in
      try publication.stageCapture(ShelfImageInput(source), at: staged)
    } verify: {
      try sample.alter(output)
    }
  }
  #expect(publication.completed == 0)
  #expect(try Data(contentsOf: output).first == 0)
  #expect(try Data(contentsOf: source) == sample.png)
}

@Test(arguments: ["extra", "replacement", "inPlace"], [false, true])
func publicationIntegrityProtectsEveryMemberAcrossDirectoryRename(change: String, after: Bool) throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let fm = FileManager.default
  let stranger = Data([42, 43])
  let file = "01.png"
  func interfere(_ directory: URL) throws {
    switch change {
    case "extra": try stranger.write(to: directory.appendingPathComponent("extra.dat"))
    case "replacement": try stranger.write(to: directory.appendingPathComponent(file), options: .atomic)
    default: try sample.alter(directory.appendingPathComponent(file))
    }
  }
  func attempt() throws -> URL {
    let stage = try ShelfImageStage(in: sample.root)
    try stage.write(sample.png, as: file)
    try stage.write(sample.png, as: "02.png")
    let first = try stage.verifiedFile(file)
    let original = try ShelfRelocation(first)
    let hidden = first.deletingLastPathComponent()
    if !after { try interfere(hidden) }
    #expect(throws: ShelfImages.Failure.changed) {
      try stage.publish(stem: "batch") { result in
        #expect(after)
        let moved = result.appendingPathComponent(file)
        #expect(original.matchesFile(moved))
        do { try interfere(result) } catch { Issue.record(error) }
        if change == "inPlace" {
          #expect(original.matchesMovedFile(moved))
          #expect(!original.matchesFile(moved))
        }
      }
    }
    return hidden
  }
  let hidden = try attempt()
  #expect(!fm.fileExists(atPath: sample.root.appendingPathComponent("batch").path))
  let kept = change == "extra" ? "extra.dat" : file
  #expect(try fm.contentsOfDirectory(atPath: hidden.path) == [kept])
  var altered = sample.png
  altered[0] = 0
  #expect(try Data(contentsOf: hidden.appendingPathComponent(kept)) == (change == "inPlace" ? altered : stranger))
}

@Test func publicationIntegrityDoesNotWithdrawAReplacedOutputFolder() throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let fm = FileManager.default
  let other = sample.root.appendingPathComponent("other")
  let target = sample.root.appendingPathComponent("batch")
  let stage = try ShelfImageStage(in: sample.root)
  try stage.write(sample.png, as: "01.png")
  #expect(throws: ShelfImages.Failure.changed) {
    try stage.publish(stem: "batch") { result in
      do {
        try fm.moveItem(at: result, to: other)
        try fm.createDirectory(at: result, withIntermediateDirectories: false)
        try Data([75]).write(to: result.appendingPathComponent("01.png"))
      } catch { Issue.record(error) }
    }
  }
  #expect(try Data(contentsOf: target.appendingPathComponent("01.png")) == Data([75]))
  #expect(try Data(contentsOf: other.appendingPathComponent("01.png")) == sample.png)
}

@Test func publicationIntegrityWithdrawsWithoutOverwritingAReusedStageName() throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let fm = FileManager.default
  func attempt() throws -> URL {
    let stage = try ShelfImageStage(in: sample.root)
    try stage.write(sample.png, as: "01.png")
    let hidden = try stage.verifiedFile("01.png").deletingLastPathComponent()
    #expect(throws: ShelfImages.Failure.changed) {
      try stage.publish(stem: "batch") { result in
        do {
          try fm.createDirectory(at: hidden, withIntermediateDirectories: false)
          try Data([81]).write(to: hidden.appendingPathComponent("unrelated.dat"))
          try Data([82]).write(to: result.appendingPathComponent("extra.dat"))
        } catch { Issue.record(error) }
      }
    }
    return hidden
  }
  let hidden = try attempt()
  #expect(try Data(contentsOf: hidden.appendingPathComponent("unrelated.dat")) == Data([81]))
  #expect(!fm.fileExists(atPath: sample.root.appendingPathComponent("batch").path))
  let names = try fm.contentsOfDirectory(atPath: sample.root.path).filter { $0 != hidden.lastPathComponent }
  let other = sample.root.appendingPathComponent(try #require(names.first))
  #expect(names.count == 1)
  #expect(try fm.contentsOfDirectory(atPath: other.path) == ["extra.dat"])
  #expect(try Data(contentsOf: other.appendingPathComponent("extra.dat")) == Data([82]))
}

@Test func publicationIntegrityLateCancelPreservesVerifiedBatchAfterNameCollisions() async throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  for i in 1...600 {
    let existing = sample.root.appendingPathComponent(i == 1 ? "batch" : "batch " + String(i))
    try Data([1]).write(to: existing, options: .withoutOverwriting)
  }
  let url = try await Task {
    let stage = try ShelfImageStage(in: sample.root)
    try stage.write(sample.png, as: "01.png")
    return try stage.publish(stem: "batch") { _ in withUnsafeCurrentTask { $0?.cancel() } }
  }.value
  #expect(url.lastPathComponent == "batch 601")
  #expect(try Data(contentsOf: url.appendingPathComponent("01.png")) == sample.png)
  #expect(try Data(contentsOf: sample.root.appendingPathComponent("batch 600")) == Data([1]))
}

@Test(arguments: ["bytes", "file", "folder"], [false, true])
func publicationIntegrityQuickSaveBindsStagedBytesAndFolder(change: String, after: Bool) throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let fm = FileManager.default
  let folder = sample.root.appendingPathComponent("chosen", isDirectory: true)
  let moved = sample.root.appendingPathComponent("moved", isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  let old = Data([93]), other = Data([80, 81])
  try old.write(to: folder.appendingPathComponent("snap.png"))
  var touched: URL?
  func interfere(_ file: URL) throws {
    switch change {
    case "bytes": try sample.alter(file)
    case "file": try other.write(to: file, options: .atomic)
    default:
      try fm.moveItem(at: folder, to: moved)
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      try other.write(to: file, options: .withoutOverwriting)
    }
    touched = file
  }
  #expect(throws: (any Error).self) {
    try QuickImageWriter.publish(sample.png, in: folder, stem: "snap", suffix: "png") { staged in
      if !after { try interfere(staged) }
    } afterRename: { output in
      if after { try interfere(output) }
    }
  }
  let item = try #require(touched)
  let actual = change == "folder" ? moved : folder
  #expect(try Data(contentsOf: actual.appendingPathComponent("snap.png")) == old)
  if change != "bytes" { #expect(try Data(contentsOf: item) == other) }
  if change == "bytes" && after {
    let names = try fm.contentsOfDirectory(atPath: actual.path)
    let hidden = try #require(names.first { $0.hasPrefix(".qiqiao-") })
    #expect(names.count == 2)
    #expect(try Data(contentsOf: actual.appendingPathComponent(hidden)).first == 0)
  } else if change != "file" { #expect(try fm.contentsOfDirectory(atPath: actual.path) == ["snap.png"]) }
  if change == "file" && !after {
    #expect(!fm.fileExists(atPath: folder.appendingPathComponent("snap 2.png").path))
  }
}

@Test(arguments: ["new", "replace", "promise"], [false, true])
func publicationIntegritySingleSaveDoesNotAcknowledgeChangedPublishedBytes(mode: String, restoreTime: Bool) throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let output = sample.root.appendingPathComponent("single.png")
  let old = Data([21, 42, 63])
  if mode == "replace" { try old.write(to: output) }
  let destination = try ShotSaveDestination(output)
  var changed = false
  let error = try #require(throws: ShotSaveDestination.Failure.self) {
    try destination.publish(readBack: mode == "promise") { stream in
      try stream.write(contentsOf: sample.png)
    } afterRename: { published in
      do { try sample.alter(published, restoreTime: restoreTime); changed = true } catch { Issue.record(error) }
    }
  }
  #expect(changed)
  let copy = try #require(error.recoveryURL)
  #expect(error == .unverified(copy))
  var edited = sample.png
  edited[0] = 0
  #expect(try Data(contentsOf: copy) == edited)
  #expect(!error.localizedDescription.contains(sample.root.path))
  if mode == "replace" { #expect(try Data(contentsOf: output) == old) }
  else { #expect(!FileManager.default.fileExists(atPath: output.path)) }
}

@Test(arguments: ["png", "pdf"], [false, true])
func publicationIntegritySingleImageRechecksEncoderAfterRename(suffix: String, replace: Bool) async throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let old = sample.root.appendingPathComponent("saved." + suffix)
  let output = sample.root.appendingPathComponent("saved 2." + suffix)
  try Data([10]).write(to: old)
  let bytes: Data
  if suffix == "pdf" {
    let input = sample.root.appendingPathComponent("source.png")
    try sample.png.write(to: input)
    let pdf = try await ShelfComposition(output: .pdf).export([input], to: sample.root)
    bytes = try Data(contentsOf: pdf)
    try #require(bytes.starts(with: "%PDF-".utf8))
  } else {
    bytes = sample.png
  }
  let stage = try ShelfImageStage(in: sample.root)
  try stage.write(bytes, as: "saved." + suffix)
  var changed = false
  #expect(throws: ShelfImages.Failure.changed) {
    try stage.publish(stem: "saved", suffix: suffix) { published in
      do {
        if replace { try Data([9]).write(to: published, options: .atomic) }
        else { try sample.alter(published, original: bytes) }
        changed = true
      } catch { Issue.record(error) }
    }
  }
  #expect(changed)
  #expect(try Data(contentsOf: old) == Data([10]))
  if replace { #expect(try Data(contentsOf: output) == Data([9])) }
  else { #expect(!FileManager.default.fileExists(atPath: output.path)) }
}

@Test func publicationIntegrityFileReceiptRejectsLaterEditAndLateCancelDoesNotUndoCommit() async throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let stage = try ShelfImageStage(in: sample.root)
  try stage.write(sample.png, as: "done.png")
  let receipt = try stage.publishFile(stem: "done", suffix: "png")
  #expect(try receipt.verifiedData(maximumBytes: sample.png.count) == sample.png)
  try sample.alter(receipt.url)
  #expect(throws: ShelfImages.Failure.sourceChanged) { try receipt.verify() }
  let saved = try await Task {
    try QuickImageWriter.publish(sample.png, in: sample.root, stem: "snap", suffix: "png", afterRename: { _ in
      withUnsafeCurrentTask { $0?.cancel() }
    })
  }.value
  #expect(try Data(contentsOf: saved) == sample.png)
}

@Test(arguments: ["sibling", "private", "temporary", "rollbackDenied"])
func publicationIntegrityPreservesOldFileIfReceiverReplacesItOrRollbackFails(mode: String) throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let fm = FileManager.default
  let chosen = sample.root.appendingPathComponent("chosen", isDirectory: true)
  let recovery = sample.root.appendingPathComponent("recovery", isDirectory: true)
  try fm.createDirectory(at: chosen, withIntermediateDirectories: false)
  defer { chmod(chosen.path, 0o700) }
  if mode == "temporary" { try Data([13]).write(to: recovery) }
  let target = chosen.appendingPathComponent("private-name.png")
  let original = Data([71, 72, 73]), replacement = Data([61, 62, 63])
  try original.write(to: target)
  let destination = try ShotSaveDestination(target)
  let failure = try #require(throws: ShotSaveDestination.Failure.self) {
    try destination.publish(readBack: false, recoveryDirectory: recovery) { stream in
      try stream.write(contentsOf: sample.png)
    } afterRename: { url in
      do {
        if mode == "rollbackDenied" { try sample.alter(url, restoreTime: false) }
        else { try replacement.write(to: url, options: .atomic) }
        if mode != "sibling" { try #require(chmod(chosen.path, 0o500) == 0) }
      } catch { Issue.record(error) }
    }
  }
  let copy = try #require(failure.recoveryURL)
  let kept = try Data(contentsOf: copy)
  defer {
    if mode == "temporary", kept == original, failure == .recoveryPending(copy) {
      try? fm.removeItem(at: copy)
      rmdir(copy.deletingLastPathComponent().path)
    }
  }
  #expect(kept == original)
  #expect(!failure.localizedDescription.contains(sample.root.path))
  #expect(!failure.localizedDescription.contains(target.lastPathComponent))
  if mode == "rollbackDenied" { #expect(try Data(contentsOf: target).first == 0) }
  else { #expect(try Data(contentsOf: target) == replacement) }
  if mode == "temporary" {
    #expect(failure == .recoveryPending(copy))
    #expect(failure.localizedDescription.contains("暂时"))
  } else {
    #expect(failure == .recovered(copy))
    let actual = copy.deletingLastPathComponent().resolvingSymlinksInPath()
    let expected = (mode == "sibling" ? chosen : recovery).resolvingSymlinksInPath()
    #expect(actual.path == expected.path)
  }
}

@MainActor @Test func publicationIntegrityDualSaveReturnsOriginalRecoveryAndKeepsCopyIndependent() async throws {
  let sample = try PublicationSample()
  defer { sample.clean() }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let name = sample.root.appendingPathComponent("chosen.png")
  let old = Data([11, 12]), receiver = Data([81, 82])
  try old.write(to: name)
  let target = try ShotSaveDestination(name)
  let delivery = ShotDualDelivery(png: sample.png)
  await delivery.deliver(save: { data in
    try target.publish(readBack: false) { stream in
      try stream.write(contentsOf: data)
    } afterRename: { output in
      do { try receiver.write(to: output, options: .atomic) } catch { Issue.record(error) }
    }
    return name
  }, clipboard: ShotClipboard(board))
  #expect(!delivery.complete && delivery.copy == .copied && delivery.file == nil)
  #expect(board.data(forType: .png) == sample.png)
  let preserved = try #require(delivery.recoveryURL)
  #expect(try Data(contentsOf: preserved) == old)
  #expect(try Data(contentsOf: name) == receiver)
  let note = try #require(delivery.saveError)
  #expect(note.contains("原件") && !note.contains(sample.root.path))
  let count = board.changeCount
  await delivery.deliver(save: { _ in throw ShotSaveDestination.Failure.changed }, clipboard: nil)
  #expect(delivery.saveFailure == .changed && delivery.recoveryURLs == [preserved])
  let retry = sample.root.appendingPathComponent("retried.png")
  await delivery.deliver(save: ShotDualDelivery.saveToConfirmedURL(retry), clipboard: ShotClipboard(board))
  #expect(delivery.complete && delivery.saveFailure == nil && delivery.recoveryURLs == [preserved])
  #expect(board.changeCount == count)
  #expect(try Data(contentsOf: preserved) == old)
  #expect(try Data(contentsOf: name) == receiver)
  #expect(try Data(contentsOf: retry) == sample.png)
}
