import CommonCrypto
import CryptoKit
import Foundation
import Security

enum ClipArchiveCipher {
  // QQCLIP | UInt16 big-endian version | random salt | GCM nonce, ciphertext and tag.
  // The version fixes both the KDF cost and encoding. Never accept a cost from the file.
  private static let magic = Data("QQCLIP".utf8)
  private static let referencesOnly = Data([0, 1])
  private static let withAttachments = Data([0, 2])
  private static let saltCount = 16
  private static let headerCount = magic.count + referencesOnly.count + saltCount
  private static let overhead = headerCount + 12 + 16
  static let byteLimit = 96 * 1024 * 1024

  private enum Failure: LocalizedError {
    case password, limit, version, unreadable, encryption

    var errorDescription: String? {
      switch self {
      case .password: "口令至少需要 12 个字符，不能全为空白，且不能超过 1024 个 UTF-8 字节"
      case .limit: "剪贴板备份超过 96 MiB，请减少记录后再试"
      case .version: "此备份版本不受支持，请检查七巧版本"
      case .unreadable: "口令错误或剪贴板备份已损坏"
      case .encryption: "无法加密剪贴板备份，请重试"
      }
    }
  }

  // Only v2 can carry file bytes. An empty attachment field is never canonical.
  private static func version(for archive: ClipArchive) throws -> Data {
    guard let attachments = archive.attachments else { return referencesOnly }
    guard !attachments.isEmpty else { throw Failure.unreadable }
    return withAttachments
  }

  private static func check(_ password: String) throws {
    guard password.utf8.count <= 1024, password.count >= 12,
      password.contains(where: { !$0.isWhitespace })
    else { throw Failure.password }
  }

  private static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
    var key = Data(count: 32)
    defer { key.resetBytes(in: 0..<32) }
    let length = password.utf8.count
    let result = password.withCString { text in
      salt.withUnsafeBytes { bytes in
        key.withUnsafeMutableBytes { output in
          CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), text, length,
            bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
            output.bindMemory(to: UInt8.self).baseAddress, output.count)
        }
      }
    }
    guard result == kCCSuccess else { throw Failure.encryption }
    return SymmetricKey(data: key)
  }

  static func seal(_ archive: ClipArchive, password: String) throws -> Data {
    try check(password)
    try archive.validate()
    let version = try version(for: archive)
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    guard let payload = try? encoder.encode(archive) else { throw Failure.encryption }
    guard payload.count <= byteLimit - overhead else { throw Failure.limit }
    var salt = Data(count: saltCount)
    let result = salt.withUnsafeMutableBytes { bytes in
      guard let base = bytes.baseAddress else { return errSecParam }
      return SecRandomCopyBytes(kSecRandomDefault, bytes.count, base)
    }
    guard result == errSecSuccess else { throw Failure.encryption }
    let header = magic + version + salt
    let key = try derive(password, salt: salt)
    guard let combined = try? AES.GCM.seal(payload, using: key, authenticating: header).combined
    else { throw Failure.encryption }
    return header + combined
  }

  static func open(_ data: Data, password: String) throws -> ClipArchive {
    try check(password)
    guard data.count <= byteLimit else { throw Failure.limit }
    guard data.count > overhead, data.starts(with: magic) else { throw Failure.unreadable }
    let format = data.dropFirst(magic.count).prefix(referencesOnly.count)
    guard format == referencesOnly || format == withAttachments else { throw Failure.version }
    let header = data.prefix(headerCount)
    do {
      let key = try derive(password, salt: header.suffix(saltCount))
      let box = try AES.GCM.SealedBox(combined: data.dropFirst(headerCount))
      let payload = try AES.GCM.open(box, using: key, authenticating: header)
      guard payload.starts(with: "bplist00".utf8) else { throw Failure.unreadable }
      let archive = try PropertyListDecoder().decode(ClipArchive.self, from: payload)
      guard try version(for: archive) == format else { throw Failure.unreadable }
      try archive.validate()
      return archive
    } catch {
      throw Failure.unreadable
    }
  }
}
