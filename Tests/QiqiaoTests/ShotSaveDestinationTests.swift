import AppKit
import Darwin
import Testing

@testable import Qiqiao

private func saveFolder() throws -> URL {
  let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  return folder
}

@Test func shotSavePublishesNewFileAndReplacesOnlyTheConfirmedRevision() async throws {
  let folder = try saveFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let url = folder.appendingPathComponent("确认保存.png")
  let first = Data([1, 2, 3]), second = Data([4, 5, 6])
  let new = try ShotSaveDestination(url)
  try await new.write(first)
  await #expect(throws: ShotSaveDestination.Failure.changed) { try await new.write(second) }
  await #expect(throws: ShotSaveDestination.Failure.changed) { try await Editor.write(second, url) }
  let oldFile = try FileHandle(forReadingFrom: url)
  defer { try? oldFile.close() }
  let confirmed = try ShotSaveDestination(url)
  try await confirmed.write(second)
  #expect(try oldFile.readToEnd() == first)
  #expect(try Data(contentsOf: url) == second)
  await #expect(throws: ShotSaveDestination.Failure.changed) { try await confirmed.write(first) }
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [url.lastPathComponent])
}

@Test func shotSaveFilePromiseVerifiesWithoutOverwritingOrFollowingAReplacedDirectory() throws {
  let root = try saveFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appendingPathComponent("收件", isDirectory: true)
  let displaced = root.appendingPathComponent("旧收件", isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  let url = folder.appendingPathComponent("交付.png")
  let source = Data(repeating: 4, count: 1024 * 1024 + 9)
  let first = try ShotSaveDestination(url, replacingConfirmedFile: false)
  try FileManager.default.moveItem(at: folder, to: displaced)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  #expect(throws: ShotSaveDestination.Failure.changed) { try first.writeExclusiveVerified(source) }
  #expect(try FileManager.default.contentsOfDirectory(atPath: displaced.path).isEmpty)
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
  let confirmed = try ShotSaveDestination(url, replacingConfirmedFile: false)
  try confirmed.writeExclusiveVerified(source)
  let replacement = try ShotSaveDestination(url)
  #expect(throws: ShotSaveDestination.Failure.changed) { try replacement.writeExclusiveVerified(Data([9])) }
  #expect(throws: ShotSaveDestination.Failure.changed) { try confirmed.writeExclusiveVerified(Data([9])) }
  #expect(try Data(contentsOf: url) == source)
}

@Test func shotSaveRejectsReplacementInPlaceEditAndRemovalWhileEncoding() async throws {
  let folder = try saveFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let url = folder.appendingPathComponent("现场.heic")
  let existing = Data([1, 2, 3]), incoming = Data([7, 8, 9])
  try existing.write(to: url)
  let replaced = try ShotSaveDestination(url)
  try existing.write(to: url, options: .atomic)
  await #expect(throws: ShotSaveDestination.Failure.changed) { try await replaced.write(incoming) }
  #expect(try Data(contentsOf: url) == existing)

  let edited = try ShotSaveDestination(url)
  let handle = try FileHandle(forWritingTo: url)
  try handle.write(contentsOf: Data([6, 6, 6]))
  try handle.close()
  await #expect(throws: ShotSaveDestination.Failure.changed) { try await edited.write(incoming) }
  #expect(try Data(contentsOf: url) == Data([6, 6, 6]))

  let removed = try ShotSaveDestination(url)
  try FileManager.default.removeItem(at: url)
  await #expect(throws: ShotSaveDestination.Failure.changed) { try await removed.write(incoming) }
  #expect(!FileManager.default.fileExists(atPath: url.path))
}

@Test(arguments: [false, true])
func shotSaveNeverFollowsAReplacedFolderWithAnIdenticalLeafName(link: Bool) async throws {
  let folder = try saveFolder()
  let fm = FileManager.default
  defer { try? fm.removeItem(at: folder) }
  let chosen = folder.appendingPathComponent("chosen", isDirectory: true)
  let moved = folder.appendingPathComponent("moved", isDirectory: true)
  try fm.createDirectory(at: chosen, withIntermediateDirectories: false)
  let target = chosen.appendingPathComponent("本张.png")
  let snapshot = try ShotSaveDestination(target)
  try fm.moveItem(at: chosen, to: moved)
  if link { try fm.createSymbolicLink(at: chosen, withDestinationURL: moved) }
  else { try fm.createDirectory(at: chosen, withIntermediateDirectories: false) }
  await #expect(throws: ShotSaveDestination.Failure.changed) { try await snapshot.write(Data([9])) }
  #expect(try fm.contentsOfDirectory(atPath: chosen.path).isEmpty)
  #expect(try fm.contentsOfDirectory(atPath: moved.path).isEmpty)
}

@Test func shotSaveRejectsLinkedAndNonRegularFilesWithoutOpeningThem() async throws {
  let folder = try saveFolder()
  let fm = FileManager.default
  defer { try? fm.removeItem(at: folder) }
  let unrelated = folder.appendingPathComponent("original.png")
  let symlink = folder.appendingPathComponent("symbolic.png")
  let hardlink = folder.appendingPathComponent("linked.png")
  let fifo = folder.appendingPathComponent("pipe.png")
  let missing = folder.appendingPathComponent("new.png")
  let dangling = folder.appendingPathComponent("dangling.png")
  let sentinel = Data([7])
  try sentinel.write(to: unrelated)
  let confirmation = try ShotSaveDestination(unrelated)
  try fm.createSymbolicLink(at: symlink, withDestinationURL: unrelated)
  try fm.createSymbolicLink(at: dangling, withDestinationURL: missing)
  try fm.linkItem(at: unrelated, to: hardlink)
  try #require(mkfifo(fifo.path, 0o600) == 0)
  for url in [symlink, hardlink, fifo, dangling, unrelated, folder] {
    #expect(throws: (any Error).self) { try ShotSaveDestination(url) }
  }
  await #expect(throws: ShotSaveDestination.Failure.changed) { try await confirmation.write(Data([9])) }
  #expect(try Data(contentsOf: unrelated) == sentinel)
  #expect(!fm.fileExists(atPath: missing.path))
}

@Test func shotSaveRejectsAncestorLinksEvenWhenTheyLeadBackToTheOriginalDirectory() async throws {
  let folder = try saveFolder()
  let fm = FileManager.default
  defer { try? fm.removeItem(at: folder) }
  let chosen = folder.appendingPathComponent("chosen", isDirectory: true)
  let moved = folder.appendingPathComponent("moved", isDirectory: true)
  let nested = chosen.appendingPathComponent("nested", isDirectory: true)
  try fm.createDirectory(at: nested, withIntermediateDirectories: true)
  let file = nested.appendingPathComponent("原图.png")
  let sentinel = Data([1, 2, 3])
  try sentinel.write(to: file)
  let destination = try ShotSaveDestination(file)
  try fm.moveItem(at: chosen, to: moved)
  try fm.createSymbolicLink(at: chosen, withDestinationURL: moved)
  await #expect(throws: ShotSaveDestination.Failure.changed) { try await destination.write(Data([9])) }
  #expect(throws: (any Error).self) { try ShotSaveDestination(file) }
  #expect(try Data(contentsOf: file) == sentinel)
}

@Test func shotSaveAcceptsOnlyLocalPathsAndTheStandardMacOSTemporaryAlias() throws {
  let local = URL(fileURLWithPath: "/tmp/七巧-" + UUID().uuidString + ".png")
  _ = try ShotSaveDestination(local, replacingConfirmedFile: false)
  for path in ["file://remote/tmp/a.png", "file:///tmp/../a.png", "file:///tmp/a%2Fb.png",
               "file:///tmp/%00a.png", "file:///tmp/a.png?rename", "file:///tmp/a.png#fragment"] {
    let value = try #require(URL(string: path))
    #expect(throws: (any Error).self) { try ShotSaveDestination(value) }
  }
}

@Test(arguments: [false, true])
func shotSaveCancellationLeavesTheSelectedLocationUntouched(replacing: Bool) async throws {
  let folder = try saveFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("取消.png")
  let sentinel = Data([4, 5, 6])
  if replacing { try sentinel.write(to: file) }
  let destination = try ShotSaveDestination(file)
  let cancelled = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    try await destination.write(Data([9]))
  }
  await #expect(throws: CancellationError.self) { try await cancelled.value }
  if replacing { #expect(try Data(contentsOf: file) == sentinel) }
  else { #expect(!FileManager.default.fileExists(atPath: file.path)) }
}

@Test(arguments: [false, true])
func shotSaveConcurrentWritersHaveOnlyOneWinner(replacing: Bool) async throws {
  let folder = try saveFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("race.jpg")
  if replacing { try Data([7]).write(to: file) }
  let target = try ShotSaveDestination(file)
  let winners = await withTaskGroup(of: UInt8?.self, returning: [UInt8].self) { group in
    for value: UInt8 in [1, 2] {
      group.addTask {
        do { try await target.write(Data([value])); return value }
        catch { return nil }
      }
    }
    var winners = [UInt8]()
    for await result in group { if let result { winners.append(result) } }
    return winners
  }
  #expect(winners.count == 1)
  #expect(try Data(contentsOf: file) == Data(winners))
}

@MainActor @Test func shotSaveDualConflictPreservesTheExactPNGForFileOnlyRetry() async throws {
  let board = NSPasteboard.withUniqueName()
  let folder = try saveFolder()
  defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("已选.png")
  let retry = folder.appendingPathComponent("复用.png")
  let captured = ShotDualDelivery.saveToConfirmedURL(file)
  let copy = try #require(CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let source = try #require(copy.makeImage())
  let png = try await Flatten.png(source, marks: [Mark(ink: .mosaic, points: [.zero, CGPoint(x: 1, y: 1)])])
  let unrelated = Data([9, 8, 7])
  try unrelated.write(to: file, options: .withoutOverwriting)
  let delivery = ShotDualDelivery(png: png)
  await delivery.deliver(save: captured, clipboard: ShotClipboard(board))
  #expect(delivery.copy == .copied && delivery.file == nil && delivery.saveError != nil)
  #expect(try Data(contentsOf: file) == unrelated)
  #expect(board.data(forType: .png) == png)
  board.clearContents()
  try #require(board.setString("更新的内容", forType: .string))
  let version = board.changeCount
  await delivery.deliver(save: ShotDualDelivery.saveToConfirmedURL(retry), clipboard: nil)
  #expect(delivery.complete && delivery.saveError == nil && delivery.file == retry)
  #expect(try Data(contentsOf: retry) == png)
  #expect(board.changeCount == version && board.string(forType: .string) == "更新的内容")
}
