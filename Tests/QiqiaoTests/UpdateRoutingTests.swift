import Foundation
import Testing
@testable import Qiqiao

#if !QIQIAO_STORE
private typealias Updater = LiveGitHubUpdateService

@Test func signedUpdateSourceOrder() throws {
  let github = URL(string: "https://github.com/is-test88/Qiqiao-Releases/releases/download/v1.0.1%2B310/Qiqiao.zip")!
  let mirror = Updater.mirrorRoot.appendingPathComponent("310/Qiqiao.zip")
  let gitee = URL(string: "https://gitee.com/fantasy0114/Qiqiao-Releases/releases/download/v1.0.1-310/Qiqiao.zip")!
  let asset = GitHubAsset(name: "Qiqiao.zip", browserDownloadURL: github, size: 100, contentType: nil, digest: nil)
  var item = UpdateCandidate(version: AppVersion("1.0.1+310")!, title: "", notes: "", publishedAt: nil,
    releaseURL: github, isPrerelease: false, asset: asset, archiveKind: .zip,
    expectedSHA256: String(repeating: "a", count: 64), checksumAsset: nil)
  #expect(Updater.downloadSources(for: item, region: "CN") == [github])
  item.mirrorURL = mirror
  #expect(Updater.downloadSources(for: item, region: "CN") == [gitee, github, mirror])
  #expect(Updater.downloadSources(for: item, region: "US") == [github, gitee, mirror])
}

@Test func downloadRetriesInvalidBytesAndNetworkErrors() async throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: file) }
  let sources = ["one", "two", "three"].map { URL(string: "https://example.com/" + $0)! }
  try Data("zip".utf8).write(to: file)
  let digest = try Updater.sha256Hex(of: file)
  var calls = [URL]()
  try await Updater.fetchArchive(from: sources, to: file, digest: digest) { url in
    calls.append(url)
    if calls.count == 1 { throw URLError(.timedOut) }
    #expect(!FileManager.default.fileExists(atPath: file.path))
    try Data((calls.count == 2 ? "invalid" : "zip").utf8).write(to: file)
  }
  #expect(calls == sources)
  calls = []
  await #expect(throws: CancellationError.self) {
    try await Updater.fetchArchive(from: sources, to: file, digest: digest) { url in
      calls.append(url)
      throw CancellationError()
    }
  }
  #expect(calls.count == 1)
  await #expect(throws: UpdateError.checksumMismatch) {
    try await Updater.fetchArchive(from: sources, to: file, digest: digest) { _ in
      try Data("invalid".utf8).write(to: file)
    }
  }
  #expect(!FileManager.default.fileExists(atPath: file.path))
}
#endif
