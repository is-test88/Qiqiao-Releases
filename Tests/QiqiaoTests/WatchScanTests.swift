import Darwin
import Foundation
import Testing

@testable import Qiqiao

private func withScanDirectory(_ run: (URL) throws -> Void) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  try run(folder)
}

private func scanNames(_ folder: URL, _ filter: WatchFilter, _ phrase: String = "") throws -> Set<
  String
> {
  let scan = try WatchScan.read(folder, filter: filter, keyword: phrase)
  return Set(scan.files.keys.map(\.lastPathComponent))
}

@Test func watchScanClassifiesByNameOrMetadataWithoutImageContents() throws {
  try withScanDirectory { folder in
    let screenshots: Set<String> = [
      "七巧截图 Ａbc.png", "截屏2026.PNG", "屏幕快照 1.jpg", "Screenshot 01.heic", "Screen Shot abc.JPEG",
      "自定义.tiff",
    ]
    let photos: Set<String> = ["photo.png", "not screenshot.jpg", "false.png"]
    let other: Set<String> = ["Screenshot ABC.PDF", "七巧截图.txt", "README"]
    for name in screenshots.union(photos).union(other) {
      try Data().write(to: folder.appendingPathComponent(name))
    }
    for (name, value) in [("自定义.tiff", true), ("false.png", false), ("七巧截图.txt", true)] {
      let data = try PropertyListSerialization.data(
        fromPropertyList: value, format: .binary, options: 0)
      let path = folder.appendingPathComponent(name).path
      let result = data.withUnsafeBytes { bytes in
        setxattr(
          path, "com.apple.metadata:kMDItemIsScreenCapture", bytes.baseAddress, bytes.count, 0,
          XATTR_NOFOLLOW)
      }
      try #require(result == 0)
    }
    #expect(try scanNames(folder, .screenshots) == screenshots)
    #expect(try scanNames(folder, .images) == screenshots.union(photos))
    #expect(try scanNames(folder, .pdf) == ["Screenshot ABC.PDF"])
    #expect(try scanNames(folder, .all) == screenshots.union(photos).union(other))
    #expect(
      try scanNames(folder, .screenshots, " ABC ") == ["七巧截图 Ａbc.png", "Screen Shot abc.JPEG"])
    #expect(try scanNames(folder, .all, ".*").isEmpty)
  }
}

@Test func watchScanSkipsHiddenTemporaryNestedAndSpecialFiles() throws {
  try withScanDirectory { folder in
    let fm = FileManager.default
    for name in [
      "keep.png", ".hidden.png", "~$office.xlsx", "draft~", "work.tmp", "a.part", "x.icloud",
      "desktop.ini", "Thumbs.db", "item.crdownload", "hidden.pdf",
    ] {
      try Data([1]).write(to: folder.appendingPathComponent(name))
    }
    try #require(chflags(folder.appendingPathComponent("hidden.pdf").path, UInt32(UF_HIDDEN)) == 0)
    let nested = folder.appendingPathComponent("folder.png", isDirectory: true)
    try fm.createDirectory(at: nested, withIntermediateDirectories: false)
    let inner = nested.appendingPathComponent("inner.png")
    try Data([2]).write(to: inner)
    try fm.createSymbolicLink(
      at: folder.appendingPathComponent("link.png"), withDestinationURL: inner)
    let alias = folder.appendingPathComponent("alias", isDirectory: true)
    try fm.createSymbolicLink(at: alias, withDestinationURL: nested)
    try #require(mkfifo(folder.appendingPathComponent("pipe.png").path, 0o600) == 0)
    #expect(try scanNames(folder, .all) == ["keep.png"])
    #expect(throws: (any Error).self) { try scanNames(alias, .all) }
    #expect(throws: (any Error).self) { try scanNames(inner, .all) }
  }
}

@Test func watchScanDetectsNanosecondChangeReplacementAndDeletion() throws {
  try withScanDirectory { folder in
    let url = folder.appendingPathComponent("记录 #1.txt")
    try Data([1, 2]).write(to: url)
    let first = try WatchScan.read(folder, filter: .all, keyword: "")
    let stamp = try #require(first.files[url])
    var root = stat()
    try #require(lstat(folder.path, &root) == 0)
    #expect(WatchScan.folderID(root) == first.folderID)
    #expect(stamp.matches(url) && stamp.size == 2)
    var times = [
      timespec(tv_sec: Int(stamp.modifiedSeconds), tv_nsec: 0),
      timespec(
        tv_sec: Int(stamp.modifiedSeconds),
        tv_nsec: Int(stamp.modifiedNanoseconds + 1) % 1_000_000_000),
    ]
    try #require(utimensat(AT_FDCWD, url.path, &times, 0) == 0)
    #expect(!stamp.matches(url))
    let next = try WatchScan.read(folder, filter: .all, keyword: "")
    let newer = try #require(next.files[url])
    #expect(newer.identity == stamp.identity && newer != stamp)
    let moved = folder.appendingPathComponent("moved.txt")
    try FileManager.default.moveItem(at: url, to: moved)
    #expect(newer.matches(moved) && !newer.matches(url))
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: moved)
    #expect(!newer.matches(url))
    try FileManager.default.removeItem(at: url)
    try Data([1, 2]).write(to: url)
    let third = try WatchScan.read(folder, filter: .all, keyword: "")
    #expect(third.files[url]?.identity != stamp.identity && !newer.matches(url))
  }
}

@Test func watchScanHonorsCancellationBeforeAccess() async {
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try WatchScan.read(URL(fileURLWithPath: "/does-not-exist"), filter: .all, keyword: "")
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}
