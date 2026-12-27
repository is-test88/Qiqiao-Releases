import CoreGraphics
import Foundation
import Observation
import Testing

@testable import Qiqiao

private struct PublicationFixture: Sendable {
  let root: URL
  let output: URL
  let original: URL
  let sources: [URL]
  var zip: URL { output.appendingPathComponent("资料.zip") }

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    output = root.appendingPathComponent("选定", isDirectory: true)
    original = root.appendingPathComponent("移走", isDirectory: true)
    sources = [root.appendingPathComponent("一.txt"), root.appendingPathComponent("二.txt")]
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    for (i, source) in sources.enumerated() { try Data([UInt8(i)]).write(to: source) }
  }

  func replaceOutput() throws {
    let fm = FileManager.default
    try fm.moveItem(at: output, to: original)
    try fm.createDirectory(at: output, withIntermediateDirectories: false)
    try Data([73]).write(to: output.appendingPathComponent("保留"))
  }

  func checkReplacement() throws {
    #expect(try FileManager.default.contentsOfDirectory(atPath: output.path) == ["保留"])
    #expect(try Data(contentsOf: output.appendingPathComponent("保留")) == Data([73]))
    for (i, source) in sources.enumerated() { #expect(try Data(contentsOf: source) == Data([UInt8(i)])) }
  }

  func clean() { try? FileManager.default.removeItem(at: root) }
}

@Test(arguments: [false, true])
@MainActor func shelfFilePublicationRunnerPinsEvenUnrememberedLocations(zip: Bool) async throws {
  let f = try PublicationFixture()
  defer { f.clean() }
  let model = Model()
  let runner = model.shelfActionRunner
  runner.services.inspectCloud = { _ in .init() }
  runner.services.choose = { _ in zip ? f.zip : f.output }
  // Replacing the folder when the UI enters the writing state is a deterministic
  // test of the chooser-to-worker handoff, without relying on a scheduling race.
  withObservationTracking {
    _ = runner.writing
  } onChange: {
    do { try f.replaceOutput() } catch { Issue.record(error) }
  }
  try #require(model.runShelfAction(zip ? .zip : .duplicate, urls: f.sources) { _ in })
  await runner.wait()
  #expect(runner.lastResult.contains("变化"))
  #expect(!runner.writing && runner.shortcut == nil)
  try f.checkReplacement()
  #expect(try FileManager.default.contentsOfDirectory(atPath: f.original.path).isEmpty)
}

@Test func shelfFilePublicationPinsThePickerResultBeforeStartingEitherWorker() async throws {
  let f = try PublicationFixture()
  defer { f.clean() }
  let folder = try ShelfImageDestination(f.output)
  let zip = try ShelfFiles.archiveDestination(f.zip)
  try f.replaceOutput()
  await #expect(throws: ShelfRelocation.Failure.changed) {
    try await ShelfFiles.copy(f.sources, to: folder)
  }
  await #expect(throws: ShotSaveDestination.Failure.self) {
    try await ShelfFiles.archive(f.sources, to: zip)
  }
  try f.checkReplacement()
  #expect(try FileManager.default.contentsOfDirectory(atPath: f.original.path).isEmpty)
  // Reselecting the new directory now intentionally authorizes both actions.
  let results = try await ShelfFiles.copy(f.sources, to: f.output)
  #expect(try results.map { try Data(contentsOf: $0) } == [Data([0]), Data([1])])
  try await ShelfFiles.archive(f.sources, to: f.zip)
  try ArchiveNames.inspect(Data(contentsOf: f.zip)) { _, _ in Issue.record("ZIP 文件名未标为 UTF-8") }
}

@Test(arguments: [0, 1])
func shelfFilePublicationNeverFollowsAReplacementWhilePreparingAnItem(index: Int) async throws {
  let f = try PublicationFixture()
  defer { f.clean() }
  do {
    _ = try await ShelfFiles.copy(f.sources, to: f.output) { source, staged in
      if source == f.sources[index] { try f.replaceOutput() }
      try FileManager.default.copyItem(at: source, to: staged)
    }
    Issue.record("目标目录在写入途中变化，却仍报告全部完成")
  } catch let interruption as ShelfFiles.Interrupted {
    #expect(index == 1 && interruption.completed == 1 && interruption.total == 2)
  } catch ShelfRelocation.Failure.changed {
    #expect(index == 0)
  }
  try f.checkReplacement()
  #expect(try FileManager.default.contentsOfDirectory(atPath: f.original.path) == (index == 0 ? [] : ["一.txt"]))
  if index == 1 { #expect(try Data(contentsOf: f.original.appendingPathComponent("一.txt")) == Data([0])) }
}

@Test func shelfFilePublicationCountsTheVerifiedCopyWhenTheFolderMovesDuringReadback() throws {
  let f = try PublicationFixture()
  defer { f.clean() }
  let folder = try ShelfImageDestination(f.output)
  let publication = try ShelfFilePublication(in: folder)
  let target = folder.root.appendingPathComponent("成品")
  #expect(throws: ShelfRelocation.Failure.changed) {
    try publication.publish(target, progress: { _ in }) { staged in
      try Data([42]).write(to: staged)
    } verify: {
      try f.replaceOutput()
      #expect(try Data(contentsOf: f.original.appendingPathComponent("成品")) == Data([42]))
    }
  }
  #expect(publication.completed == 1)
  try f.checkReplacement()
}

@Test func shelfFilePublicationChecksDirectoryAfterTheLastCommittedItem() async throws {
  let f = try PublicationFixture()
  defer { f.clean() }
  do {
    _ = try await ShelfFiles.copy(f.sources, to: ShelfImageDestination(f.output), progress: { completed in
      if completed == f.sources.count { try f.replaceOutput() }
    })
    Issue.record("最后一项写入后目标位置变化，却仍报告原路径可用")
  } catch let interruption as ShelfFiles.Interrupted {
    #expect(interruption.completed == 2 && interruption.total == 2)
    #expect(interruption.message.contains("2/2"))
  }
  try f.checkReplacement()
  for (i, source) in f.sources.enumerated() {
    #expect(try Data(contentsOf: f.original.appendingPathComponent(source.lastPathComponent)) == Data([UInt8(i)]))
  }
}

@Test(arguments: ["目录", "同名", "取消"])
func shelfFilePublicationZipRechecksTheTargetAfterEncoding(change: String) async throws {
  let f = try PublicationFixture()
  defer { f.clean() }
  let zip = try ShelfFiles.archiveDestination(f.zip)
  let worker = Task {
    try await ShelfFiles.archive(f.sources, to: zip) {
      switch change {
      case "目录": try f.replaceOutput()
      case "同名": try Data([77]).write(to: f.zip)
      default: withUnsafeCurrentTask { $0?.cancel() }
      }
    }
  }
  do {
    try await worker.value
    Issue.record("压缩完成后变更或取消，仍生成了 ZIP")
  } catch is CancellationError {
    #expect(change == "取消")
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.output.path).isEmpty)
  } catch ShotSaveDestination.Failure.changed {
    if change == "同名" {
      #expect(try Data(contentsOf: f.zip) == Data([77]))
    } else {
      #expect(change == "目录")
      try f.checkReplacement()
      #expect(try FileManager.default.contentsOfDirectory(atPath: f.original.path).isEmpty)
    }
  }
}

@Test(arguments: ["取消", "同名"])
func shelfFilePublicationOnlyCountsCommittedItems(change: String) async throws {
  let f = try PublicationFixture()
  defer { f.clean() }
  let last = f.output.appendingPathComponent(f.sources[1].lastPathComponent)
  let worker = Task {
    try await ShelfFiles.copy(f.sources, to: f.output) { source, staged in
      try FileManager.default.copyItem(at: source, to: staged)
      guard source == f.sources[1] else { return }
      if change == "取消" { withUnsafeCurrentTask { $0?.cancel() } }
      else { try Data([88]).write(to: last) }
    }
  }
  do {
    _ = try await worker.value
    Issue.record("暂写后取消或同名文件到达，第二项仍被发布")
  } catch let interruption as ShelfFiles.Interrupted {
    #expect(interruption.completed == 1 && interruption.total == 2)
    #expect(interruption.message.contains("1/2"))
    #expect(interruption.cancelled == (change == "取消"))
  }
  #expect(try Data(contentsOf: f.output.appendingPathComponent("一.txt")) == Data([0]))
  if change == "取消" {
    #expect(!FileManager.default.fileExists(atPath: last.path))
  } else {
    #expect(try Data(contentsOf: last) == Data([88]))
  }
}

@Test func shelfFilePublicationPreservesFoldersAndSealedBytes() async throws {
  let f = try PublicationFixture()
  defer { f.clean() }
  let directory = f.root.appendingPathComponent("多层", isDirectory: true)
  let child = directory.appendingPathComponent("子目录", isDirectory: true)
  try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
  try Data([4, 5]).write(to: child.appendingPathComponent("内容"))
  let context = try #require(CGContext(
    data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.clear(CGRect(x: 0, y: 0, width: 4, height: 4))
  let png = try Flatten.encodePNG(#require(context.makeImage()))
  let shot = f.root.appendingPathComponent("成图.png")
  try png.write(to: shot)
  let outputs = try await ShelfFiles.copy([directory, shot], to: f.output, captures: [shot: ShelfImageInput(shot)])
  #expect(try Data(contentsOf: outputs[0].appendingPathComponent("子目录/内容")) == Data([4, 5]))
  #expect(try Data(contentsOf: outputs[1]) == png)
}
