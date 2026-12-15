import AppKit
import CryptoKit
import Testing

@testable import Qiqiao

private func cipherArchive() -> ClipArchive {
  let board = ClipBoard(name: "示例收藏", tint: .mint)
  let text = "合成归档内容"
  let part = [NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]
  var clip = Clip(parts: [part], title: text, source: "synthetic", size: text.utf8.count)
  clip.pinned = true
  clip.boardID = board.id
  return ClipArchive(entries: [clip], boards: [board])
}

@Test func clipArchiveCipherUsesIndependentSaltAndNonceAndRoundTrips() throws {
  let original = cipherArchive()
  let password = "示例口令一二三四五六七八"
  let first = try ClipArchiveCipher.seal(original, password: password)
  let second = try ClipArchiveCipher.seal(original, password: password)
  try #require(first.count > 52 && second.count > 52)
  #expect(first.prefix(8) == Data("QQCLIP".utf8) + Data([0, 1]))
  #expect(first[8..<24] != second[8..<24])
  #expect(first[24..<36] != second[24..<36])
  #expect(first.range(of: Data(password.utf8)) == nil)
  let prefixed = Data([99]) + first
  let result = try ClipArchiveCipher.open(prefixed.dropFirst(), password: password)
  #expect(result.boards == original.boards)
  #expect(result.attachments == nil)
  try #require(result.entries.count == 1)
  let clip = result.entries[0]
  #expect(clip.id == original.entries[0].id && clip.created == original.entries[0].created)
  #expect(clip.pinned && clip.boardID == original.boards[0].id)
  #expect(clip.parts == original.entries[0].parts)
}

@Test func clipArchiveCipherRejectsModifiedEnvelopeWithoutRevealingContent() throws {
  let password = "123456789012\u{0}a"
  let sealed = try ClipArchiveCipher.seal(cipherArchive(), password: password)
  func failure(_ data: Data, _ secret: String) -> String {
    do {
      _ = try ClipArchiveCipher.open(data, password: secret)
      Issue.record("损坏的备份或错误的口令不能通过认证")
      return ""
    } catch {
      return error.localizedDescription
    }
  }
  let wrong = failure(sealed, "123456789012\u{0}b")
  #expect(wrong == "口令错误或剪贴板备份已损坏")
  for index in [0, 8, 24, 36, sealed.count - 1] {
    var changed = sealed
    changed[index] ^= 1
    #expect(failure(changed, password) == wrong)
  }
  #expect(failure(sealed.dropLast(), password) == wrong)
  #expect(failure(sealed + Data([0]), password) == wrong)
  var upgraded = sealed
  upgraded[7] = 2
  #expect(failure(upgraded, password) == wrong)
  for version: UInt8 in [0, 3, 255] {
    var changed = sealed
    changed[7] = version
    #expect(failure(changed, password).contains("版本"))
  }
  for length in [0, 6, 8, 24, 36, 52] {
    #expect(failure(sealed.prefix(length), password) == wrong)
  }
}

@Test func clipArchiveCipherBoundsPasswordAndInputSize() throws {
  let original = cipherArchive()
  let longest = String(repeating: "🍊", count: 256)
  for invalid in ["", "12345678901", String(repeating: "字", count: 11),
                  String(repeating: " ", count: 12), longest + "x"] {
    #expect(throws: (any Error).self) { try ClipArchiveCipher.seal(original, password: invalid) }
    #expect(throws: (any Error).self) { try ClipArchiveCipher.open(Data(), password: invalid) }
  }
  let valid = try ClipArchiveCipher.seal(original, password: longest)
  let result = try ClipArchiveCipher.open(valid, password: longest)
  #expect(result.boards == original.boards)
  #expect(ClipArchiveCipher.byteLimit > 64 * 1024 * 1024)
  let oversized = Data(count: ClipArchiveCipher.byteLimit + 1)
  do {
    _ = try ClipArchiveCipher.open(oversized, password: longest)
    Issue.record("不应接受超限文件")
  } catch {
    #expect(error.localizedDescription.contains("MiB"))
  }
}

private func cipherFileArchive() -> ClipArchive {
  let reference = Data("file:///tmp/qq-fixture-attachment.txt".utf8)
  let part = [NSPasteboard.PasteboardType.fileURL.rawValue: reference]
  let clip = Clip(parts: [part], title: "附件", source: "synthetic", size: reference.count)
  var archive = ClipArchive(entries: [clip], boards: [])
  archive.attachments = [ClipAttachment(reference: reference, bytes: Data("合成附件测试内容".utf8))]
  return archive
}

@Test func clipArchiveCipherV2ProtectsAttachmentsAndRejectsDowngrade() throws {
  let archive = cipherFileArchive()
  let file = try #require(archive.attachments?.first)
  let password = "synthetic-attachment"
  let sealed = try ClipArchiveCipher.seal(archive, password: password)
  #expect(sealed.prefix(8) == Data("QQCLIP".utf8) + Data([0, 2]))
  #expect(sealed.range(of: file.bytes) == nil && sealed.range(of: file.reference) == nil)
  let restored = try ClipArchiveCipher.open(sealed, password: password)
  #expect(restored.entries.first?.parts == archive.entries.first?.parts)
  #expect(restored.attachments?.count == 1)
  #expect(restored.attachments?.first?.reference == file.reference)
  #expect(restored.attachments?.first?.bytes == file.bytes)
  for index in [7, 36, sealed.count - 1] {
    var changed = sealed
    changed[index] ^= index == 7 ? 3 : 1
    #expect(throws: (any Error).self) { try ClipArchiveCipher.open(changed, password: password) }
  }
  var references = archive
  references.attachments = nil
  let legacy = try ClipArchiveCipher.seal(references, password: password)
  #expect(legacy.prefix(8) == Data("QQCLIP".utf8) + Data([0, 1]))
  #expect(try ClipArchiveCipher.open(legacy, password: password).attachments == nil)
}

// Valid GCM tags for deliberately mismatched payloads exercise the post-authentication check.
// Public synthetic test vector: PBKDF2-HMAC-SHA256("fixture-only-v2", bytes 0...15, 600000).
private func cipherEnvelope(_ archive: ClipArchive, version: UInt8) throws -> Data {
  let key = try #require(Data(base64Encoded: "y1CmAyRY8eAUgV7WLT8MabZ8Hziv6xrzruWTmYg5CvA="))
  let header = Data("QQCLIP".utf8) + Data([0, version]) + Data(UInt8(0)...15)
  let encoder = PropertyListEncoder()
  encoder.outputFormat = .binary
  let box = try AES.GCM.seal(
    encoder.encode(archive), using: SymmetricKey(data: key), authenticating: header)
  return header + (try #require(box.combined))
}

@Test func clipArchiveCipherRequiresAuthenticatedVersionToMatchPayload() throws {
  let password = "fixture-only-v2"
  var archive = cipherFileArchive()
  let valid = try cipherEnvelope(archive, version: 2)
  #expect(try ClipArchiveCipher.open(valid, password: password).attachments?.count == 1)
  let disguised = try cipherEnvelope(archive, version: 1)
  #expect(throws: (any Error).self) { try ClipArchiveCipher.open(disguised, password: password) }
  archive.attachments = nil
  let missing = try cipherEnvelope(archive, version: 2)
  #expect(throws: (any Error).self) { try ClipArchiveCipher.open(missing, password: password) }
  archive.attachments = []
  #expect(throws: (any Error).self) { try ClipArchiveCipher.seal(archive, password: password) }
  for version: UInt8 in [1, 2] {
    let empty = try cipherEnvelope(archive, version: version)
    #expect(throws: (any Error).self) { try ClipArchiveCipher.open(empty, password: password) }
  }
}
