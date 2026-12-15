import CryptoKit
import Foundation
import Testing

@testable import Qiqiao

private struct BarStoreTrial {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let key = SymmetricKey(size: .bits256)
  var file: URL { directory.appendingPathComponent("bar-profiles.v1") }
  var store: BarArchiveStore { BarArchiveStore(directory: directory, testKey: key) }
  func clean() { try? FileManager.default.removeItem(at: directory) }
}

@Test func barStoreEmptyLoadDoesNotWriteAndRoundTripIsEncrypted() async throws {
  let trial = BarStoreTrial()
  defer { trial.clean() }
  let store = trial.store
  let text = Data("私有布局与规则 org.example.reader".utf8)
  await #expect(throws: StoreError.changed) { try await store.save(text) }
  await #expect(throws: StoreError.changed) { try await store.erase() }
  #expect(try await store.load() == nil)
  #expect(!FileManager.default.fileExists(atPath: trial.directory.path))
  try await store.save(text)
  let first = try Data(contentsOf: trial.file)
  #expect(first.count == text.count + 28)
  #expect(first.range(of: text) == nil)
  let attributes = try FileManager.default.attributesOfItem(atPath: trial.file.path)
  #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
  #expect(try await trial.store.load() == text)
  try await store.save(text)
  #expect(try Data(contentsOf: trial.file) != first)
  #expect(try await trial.store.load() == text)
  let unrelated = trial.directory.appendingPathComponent("other")
  try text.write(to: unrelated)
  try await store.erase()
  try await store.erase()
  #expect(try await trial.store.load() == nil)
  #expect(try Data(contentsOf: unrelated) == text)
}

@Test func barStoreRejectsTamperingAndRequiresSeparateErase() async throws {
  let trial = BarStoreTrial()
  defer { trial.clean() }
  let store = trial.store
  let data = Data("secret".utf8)
  _ = try await store.load()
  try await store.save(data)
  let wrongKey = BarArchiveStore(directory: trial.directory, testKey: SymmetricKey(size: .bits256))
  await #expect(throws: StoreError.damaged) { _ = try await wrongKey.load() }
  await #expect(throws: StoreError.changed) { try await wrongKey.save(data) }
  var bytes = try Data(contentsOf: trial.file)
  bytes[12] ^= 1
  try bytes.write(to: trial.file)
  await #expect(throws: StoreError.changed) { try await store.erase() }
  await #expect(throws: StoreError.damaged) { _ = try await store.load() }
  await #expect(throws: StoreError.changed) { try await store.save(data) }
  #expect(try Data(contentsOf: trial.file) == bytes)
  try Data().write(to: trial.file)
  await #expect(throws: StoreError.changed) { try await store.erase() }
  await #expect(throws: StoreError.damaged) { _ = try await store.load() }
  try await store.erase()
  try await store.save(data)
  #expect(try await trial.store.load() == data)
}

@Test func barStoreMultipleInstancesCannotReplaceNewerArchives() async throws {
  let trial = BarStoreTrial()
  defer { trial.clean() }
  let first = trial.store
  let second = trial.store
  let a = Data("layout1".utf8)
  let b = Data("layout2".utf8)
  _ = try await first.load()
  _ = try await second.load()
  try await first.save(a)
  await #expect(throws: StoreError.changed) { try await second.save(b) }
  await #expect(throws: StoreError.changed) { try await second.erase() }
  #expect(try await second.load() == a)
  try await second.save(b)
  await #expect(throws: StoreError.changed) { try await first.save(a) }
  await #expect(throws: StoreError.changed) { try await first.erase() }
  #expect(try await first.load() == b)
  try await first.erase()
  await #expect(throws: StoreError.changed) { try await second.save(b) }
  #expect(!FileManager.default.fileExists(atPath: trial.file.path))
}

@Test func barStoreRejectsOversizedPayloadAndDoesNotFollowSymlinks() async throws {
  let trial = BarStoreTrial()
  defer { trial.clean() }
  let store = trial.store
  _ = try await store.load()
  await #expect(throws: StoreError.write) {
    try await store.save(Data(count: BarProfiles.archiveLimit + 1))
  }
  try await store.save(Data([1]))
  let output = try FileHandle(forWritingTo: trial.file)
  try output.truncate(atOffset: UInt64(BarProfiles.archiveLimit + 29))
  try output.close()
  await #expect(throws: StoreError.damaged) { _ = try await store.load() }
  await #expect(throws: StoreError.changed) { try await store.save(Data([2])) }
  try await store.erase()
  let other = trial.directory.appendingPathComponent("unrelated")
  try Data([3]).write(to: other)
  try FileManager.default.createSymbolicLink(at: trial.file, withDestinationURL: other)
  await #expect(throws: StoreError.write) { _ = try await store.load() }
  await #expect(throws: StoreError.changed) { try await store.erase() }
  #expect(try Data(contentsOf: other) == Data([3]))
}

@Test func barStoreContestedLockPausesAutomaticWrites() async throws {
  let trial = BarStoreTrial()
  defer { trial.clean() }
  let store = trial.store
  _ = try await store.load()
  try await store.save(Data([1]))
  let bytes = try Data(contentsOf: trial.file)
  let lock = trial.file.appendingPathExtension("lock")
  let fd = open(lock.path, O_RDWR | O_EXLOCK | O_NONBLOCK)
  try #require(fd >= 0)
  defer { close(fd) }
  await #expect(throws: StoreError.changed) { try await store.save(Data([2])) }
  await #expect(throws: StoreError.changed) { try await store.erase() }
  #expect(try Data(contentsOf: trial.file) == bytes)
}
