import CryptoKit
import Foundation
import Testing
@testable import Qiqiao

@Test func localArchiveKeysArePrivateAndNeverReplacedOnReadFailure() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let store = LocalStorage(directory: dir)
  #expect(throws: StoreError.key) { try store.key("history", create: false) }
  let original = try store.key("history", create: true)
  #expect(try LocalStorage(directory: dir).key("history", create: false) == original)
  #expect(try store.key("shelf", create: true) != original)
  let file = dir.appendingPathComponent("history.local-key.v1")
  let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
  #expect(attrs[.posixPermissions] as? Int == 0o600)
  try Data([1]).write(to: file)
  #expect(throws: StoreError.key) { try store.key("history", create: true) }
  #expect(try Data(contentsOf: file) == Data([1]))
}
