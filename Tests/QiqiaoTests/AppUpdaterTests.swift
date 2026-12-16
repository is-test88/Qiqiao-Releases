import AppKit
import Foundation
import Testing

@testable import Qiqiao

private final class StubUpdateService: UpdateService, @unchecked Sendable {
  var fetchResult: Result<UpdateCandidate?, Error> = .success(nil)
  var fetchCalls: [(UpdateRepository, Bool)] = []
  var downloadHandler:
    ((UpdateCandidate, @escaping @Sendable (Double, Int64, Int64) -> Void) async throws -> StagedUpdate)?
  var launchedHelpers: [(StagedUpdate, Int32)] = []
  var cleanedPaths: [URL] = []

  func fetchLatestRelease(
    repository: UpdateRepository, includePrereleases: Bool
  ) async throws -> UpdateCandidate? {
    fetchCalls.append((repository, includePrereleases))
    return try fetchResult.get()
  }

  func downloadAndPrepare(
    candidate: UpdateCandidate,
    progress: @escaping @Sendable (Double, Int64, Int64) -> Void
  ) async throws -> StagedUpdate {
    if let downloadHandler {
      return try await downloadHandler(candidate, progress)
    }
    progress(0.5, 500, 1000)
    progress(1.0, 1000, 1000)
    return StagedUpdate(
      candidate: candidate,
      stagedAppURL: URL(fileURLWithPath: "/tmp/qiqiao-test/七巧.app"),
      stagingRootURL: URL(fileURLWithPath: "/tmp/qiqiao-test"),
      targetAppURL: URL(fileURLWithPath: "/Applications/七巧.app"),
      signatureChanged: false,
      installable: true,
      installNote: nil
    )
  }

  func launchInstallHelper(for staged: StagedUpdate, parentPID: Int32) throws {
    launchedHelpers.append((staged, parentPID))
  }

  func cleanupStaging(at url: URL) {
    cleanedPaths.append(url)
  }
}

struct AppUpdaterTests {
  @MainActor @Test func onlyReleaseBuildsUseThePublicFeed() {
    #expect(UpdateController.supportsReleaseFeed(bundleID: "io.github.is-test88.Qiqiao"))
    #expect(!UpdateController.supportsReleaseFeed(bundleID: "local.qiqiao.preview"))
    #expect(!UpdateController.supportsReleaseFeed(bundleID: nil))
  }

  @Test func versionParsingAndComparison() throws {
    let v190 = try #require(AppVersion("0.99.190"))
    let v191 = try #require(AppVersion("v0.99.191"))
    let v191Beta = try #require(AppVersion("v0.99.191-beta.1"))
    let v191Beta2 = try #require(AppVersion("v0.99.191-beta.2"))
    let v191Beta10 = try #require(AppVersion("v0.99.191-beta.10"))
    let v100 = try #require(AppVersion("1.0.0"))
    let v190Build290 = try #require(AppVersion("0.99.190", fallbackBuild: 290))
    let v190Build291 = try #require(AppVersion("v0.99.190+291"))

    #expect(v190 < v191)
    #expect(v190 < v191Beta)
    #expect(v191Beta < v191Beta2)
    #expect(v191Beta2 < v191Beta10)
    #expect(v191Beta10 < v191)
    #expect(v191 < v100)
    #expect(v190Build290 < v190Build291)
    #expect(v191Beta.isPrerelease && !v191.isPrerelease)

    #expect(AppVersion("") == nil)
    #expect(AppVersion("release-latest") == nil)
    #expect(AppVersion("1.0.") == nil)
    #expect(AppVersion("1.0-") == nil)
  }

  @Test func repositoryValidationAndNormalization() throws {
    let direct = try #require(UpdateRepository(slug: "is-test88/Qiqiao-Releases"))
    #expect(direct.owner == "is-test88" && direct.name == "Qiqiao-Releases")
    #expect(direct.latestReleaseAPIURL.absoluteString == "https://api.github.com/repos/is-test88/Qiqiao-Releases/releases/latest")

    let fromURL = try #require(UpdateRepository(slug: "https://github.com/is-test88/Qiqiao-Releases.git"))
    #expect(fromURL == direct)

    let fromTrailingSlash = try #require(UpdateRepository(slug: " https://github.com/is-test88/Qiqiao-Releases/ "))
    #expect(fromTrailingSlash == direct)

    #expect(UpdateRepository(slug: "") == nil)
    #expect(UpdateRepository(slug: "onlyowner") == nil)
    #expect(UpdateRepository(slug: "a/b/c") == nil)
    #expect(UpdateRepository(slug: "../evil") == nil)
    #expect(UpdateRepository(slug: "https://example.com/a/b") == nil)
    #expect(UpdateRepository(slug: "bad user/repo") == nil)
  }

  @Test func assetMatchingByArchitectureAndChecksumExtraction() throws {
    let shaArm = String(repeating: "a", count: 64)
    let shaX64 = String(repeating: "b", count: 64)
    let shaUniversal = String(repeating: "c", count: 64)

    let json = """
      {
        "tag_name": "v0.99.191",
        "name": "七巧 0.99.191",
        "body": "新增自动更新功能。",
        "html_url": "https://github.com/is-test88/Qiqiao-Releases/releases/tag/v0.99.191",
        "draft": false,
        "prerelease": false,
        "published_at": "2026-12-15T12:00:00Z",
        "assets": [
          {
            "name": "Qiqiao-0.99.191-x86_64.zip",
            "browser_download_url": "https://github.com/is-test88/Qiqiao-Releases/releases/download/v0.99.191/Qiqiao-0.99.191-x86_64.zip",
            "size": 12000000,
            "digest": "sha256:\(shaX64)"
          },
          {
            "name": "Qiqiao-0.99.191-arm64.dmg",
            "browser_download_url": "https://github.com/is-test88/Qiqiao-Releases/releases/download/v0.99.191/Qiqiao-0.99.191-arm64.dmg",
            "size": 12500000
          },
          {
            "name": "Qiqiao-0.99.191-arm64.zip",
            "browser_download_url": "https://github.com/is-test88/Qiqiao-Releases/releases/download/v0.99.191/Qiqiao-0.99.191-arm64.zip",
            "size": 11800000,
            "digest": "sha256:\(shaArm)"
          },
          {
            "name": "Qiqiao-0.99.191-arm64.zip.sha256",
            "browser_download_url": "https://github.com/is-test88/Qiqiao-Releases/releases/download/v0.99.191/Qiqiao-0.99.191-arm64.zip.sha256",
            "size": 95
          },
          {
            "name": "Qiqiao-0.99.191-universal.zip",
            "browser_download_url": "https://github.com/is-test88/Qiqiao-Releases/releases/download/v0.99.191/Qiqiao-0.99.191-universal.zip",
            "size": 21000000,
            "digest": "sha256:\(shaUniversal)"
          },
          {
            "name": "Qiqiao-0.99.191-arm64.dSYM.zip",
            "browser_download_url": "https://github.com/is-test88/Qiqiao-Releases/releases/download/v0.99.191/Qiqiao-0.99.191-arm64.dSYM.zip",
            "size": 8000000
          },
          {
            "name": "Qiqiao-0.99.191-windows.zip",
            "browser_download_url": "https://github.com/is-test88/Qiqiao-Releases/releases/download/v0.99.191/Qiqiao-0.99.191-windows.zip",
            "size": 15000000
          }
        ]
      }
      """

    let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
    let armCandidate = try #require(UpdateAssetMatcher.candidate(from: release, arch: .arm64))
    #expect(armCandidate.asset?.name == "Qiqiao-0.99.191-arm64.zip")
    #expect(armCandidate.archiveKind == .zip)
    #expect(armCandidate.expectedSHA256 == shaArm)
    #expect(armCandidate.checksumAsset?.name == "Qiqiao-0.99.191-arm64.zip.sha256")

    let x64Candidate = try #require(UpdateAssetMatcher.candidate(from: release, arch: .x86_64))
    #expect(x64Candidate.asset?.name == "Qiqiao-0.99.191-x86_64.zip")
    #expect(x64Candidate.expectedSHA256 == shaX64)

    let sums = """
      \(shaX64)  Qiqiao-0.99.191-x86_64.zip
      \(shaArm) *Qiqiao-0.99.191-arm64.zip
      """
    #expect(UpdateAssetMatcher.extractSHA256(fromChecksumText: sums, matching: "Qiqiao-0.99.191-arm64.zip") == shaArm)
    #expect(UpdateAssetMatcher.extractSHA256(fromChecksumText: shaUniversal + "\n", matching: "any.zip") == shaUniversal)
  }

  @Test func selectBestReleaseFiltersDraftsAndPrereleases() throws {
    let stable = GitHubRelease(
      tagName: "v0.99.191", name: nil, body: nil,
      htmlURL: URL(string: "https://github.com/is-test88/Qiqiao-Releases/releases/tag/v0.99.191")!,
      draft: false, prerelease: false, publishedAt: nil, assets: [])
    let beta = GitHubRelease(
      tagName: "v0.99.192-beta.1", name: nil, body: nil,
      htmlURL: URL(string: "https://github.com/is-test88/Qiqiao-Releases/releases/tag/v0.99.192-beta.1")!,
      draft: false, prerelease: true, publishedAt: nil, assets: [])
    let draft = GitHubRelease(
      tagName: "v1.0.0", name: nil, body: nil,
      htmlURL: URL(string: "https://github.com/is-test88/Qiqiao-Releases/releases/tag/v1.0.0")!,
      draft: true, prerelease: false, publishedAt: nil, assets: [])

    let bestStable = try #require(
      UpdateAssetMatcher.selectBestRelease(from: [draft, beta, stable], includePrereleases: false))
    #expect(bestStable.version == AppVersion("0.99.191"))

    let bestPre = try #require(
      UpdateAssetMatcher.selectBestRelease(from: [draft, beta, stable], includePrereleases: true))
    #expect(bestPre.version == AppVersion("0.99.192-beta.1"))
  }

  @MainActor @Test func controllerLifecycleSkipDownloadAndArmedInstall() async throws {
    let suite = "test.qiqiao.updater." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let service = StubUpdateService()
    let fixedNow = Date(timeIntervalSince1970: 1_797_300_000)
    let controller = UpdateController(
      defaults: defaults,
      currentVersion: AppVersion("0.99.190")!,
      defaultRepository: UpdateRepository(slug: "is-test88/Qiqiao-Releases")!,
      supported: true,
      service: service,
      now: { fixedNow }
    )

    let releaseURL = URL(string: "https://github.com/is-test88/Qiqiao-Releases/releases/tag/v0.99.191")!
    let asset = GitHubAsset(
      name: "Qiqiao-0.99.191-arm64.zip",
      browserDownloadURL: URL(string: "https://github.com/is-test88/Qiqiao-Releases/releases/download/v0.99.191/Qiqiao-0.99.191-arm64.zip")!,
      size: 1000,
      contentType: "application/zip",
      digest: nil
    )
    let newer = UpdateCandidate(
      version: AppVersion("0.99.191")!,
      title: "七巧 0.99.191",
      notes: "改进自动更新",
      publishedAt: fixedNow,
      releaseURL: releaseURL,
      isPrerelease: false,
      asset: asset,
      archiveKind: .zip,
      expectedSHA256: nil,
      checksumAsset: nil
    )

    // 1. Up-to-date check
    service.fetchResult = .success(
      UpdateCandidate(
        version: AppVersion("0.99.190")!, title: "七巧 0.99.190", notes: "", publishedAt: nil,
        releaseURL: releaseURL, isPrerelease: false, asset: nil, archiveKind: nil,
        expectedSHA256: nil, checksumAsset: nil)
    )
    controller.checkForUpdates(userInitiated: true)
    await controller.waitForCurrentOperation()
    #expect(controller.state == .upToDate(fixedNow))
    #expect(!controller.hasAvailableUpdate)

    // 2. Update available -> skip -> background ignores -> manual check reveals again
    service.fetchResult = .success(newer)
    controller.checkForUpdates(userInitiated: true)
    await controller.waitForCurrentOperation()
    #expect(controller.state == .available(newer))
    #expect(controller.hasAvailableUpdate)

    controller.skipCurrentVersion()
    #expect(controller.skippedVersion == "0.99.191")
    #expect(controller.state == .idle)

    controller.checkForUpdates(userInitiated: false)
    await controller.waitForCurrentOperation()
    #expect(controller.state == .idle)

    controller.checkForUpdates(userInitiated: true)
    await controller.waitForCurrentOperation()
    #expect(controller.state == .available(newer))
    #expect(controller.skippedVersion == nil)

    // 3. Download -> readyToInstall -> disarm vs execute on terminate
    controller.downloadUpdate()
    await controller.waitForCurrentOperation()
    guard case .readyToInstall(let staged) = controller.state else {
      Issue.record("Expected readyToInstall, got \(controller.state)")
      return
    }
    var terminated = 0
    controller.onRequestTerminate = { terminated += 1 }
    controller.installAndRelaunch()
    #expect(terminated == 1)

    // Simulate user cancelling quit
    controller.disarmPendingInstall()
    controller.executeArmedInstallIfNeeded(parentPID: 4242)
    #expect(service.launchedHelpers.isEmpty)
    #expect(service.cleanedPaths == [staged.stagingRootURL])

    // Re-arm and execute on real terminate
    controller.installAndRelaunch()
    controller.executeArmedInstallIfNeeded(parentPID: 4242)
    #expect(service.launchedHelpers.count == 1)
    #expect(service.launchedHelpers[0].1 == 4242)

    controller.stop()
  }

  @MainActor @Test func backgroundDiscoveryRemindsOnceWithoutDownloading() async throws {
    let suite = "test.qiqiao.discovery." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("example/legacy", forKey: "update.repository.v1")
    defaults.set(true, forKey: "update.prerelease.v1")
    let service = StubUpdateService()
    let data = Data("""
      [{"tag_name":"v2.0.0","html_url":"https://github.com/is-test88/Qiqiao-Releases/releases/tag/v2.0.0",
        "draft":false,"prerelease":false,"assets":[{"name":"Qiqiao-2.0.0-universal.zip","size":1024,
        "browser_download_url":"https://github.com/is-test88/Qiqiao-Releases/releases/download/v2.0.0/Qiqiao.zip"}]}]
      """.utf8)
    let release = try #require(try LiveGitHubUpdateService.release(from: data, includePrereleases: false))
    #expect(try LiveGitHubUpdateService.release(from: Data("[]".utf8), includePrereleases: false) == nil)
    let beta = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "v2.0.0", with: "v2.0.0-beta").utf8)
    #expect(try LiveGitHubUpdateService.release(from: beta, includePrereleases: false) == nil)
    service.fetchResult = .success(release)
    service.downloadHandler = { _, _ in
      Issue.record("A background check must never download")
      throw CancellationError()
    }
    var notices: [String] = []
    for _ in 0..<2 {
      let controller = UpdateController(defaults: defaults, currentVersion: AppVersion("1.0")!,
        supported: true, service: service)
      controller.onNewVersion = { notices.append($0); return true }
      controller.scheduleBackgroundChecksIfNeeded(initialDelay: .zero)
      for _ in 0..<100 where !controller.hasAvailableUpdate {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(controller.state == .available(release))
      #expect(notices == ["2.0.0"])
      controller.stop()
    }
    #expect(service.fetchCalls.count == 2)
    #expect(service.fetchCalls.allSatisfy { $0.0.slug == "is-test88/Qiqiao-Releases" && !$0.1 })
    #expect(service.launchedHelpers.isEmpty)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["QIQIAO_VERIFY_UPDATE_FEED"] == "1"))
  func publicReleaseFeedRespondsWithoutLogin() async throws {
    _ = try await LiveGitHubUpdateService().fetchLatestRelease(repository: .bundleDefault(), includePrereleases: false)
  }

  @MainActor @Test func statusMenuShowsUpdateEntryOnlyWhenUpdateAvailable() throws {
    _ = NSApplication.shared
    let suite = "test.qiqiao.updater.menu." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let model = Model(clipDefaults: defaults, menuDefaults: defaults)
    let host = Qiqiao.Host(model: model)

    let idleCommands = host.statusMenu().items
      .filter { !$0.isSeparatorItem && !$0.isSectionHeader && $0.view == nil }
      .map(\.title)
    #expect(idleCommands == ["自定义时长…", "七巧设置…", "退出七巧"])

    let candidate = UpdateCandidate(
      version: AppVersion("0.99.195")!,
      title: "七巧 0.99.195",
      notes: "",
      publishedAt: nil,
      releaseURL: URL(string: "https://github.com/is-test88/Qiqiao-Releases/releases/tag/v0.99.195")!,
      isPrerelease: false,
      asset: nil,
      archiveKind: nil,
      expectedSHA256: nil,
      checksumAsset: nil
    )
    model.updater.state = .available(candidate)

    let activeCommands = host.statusMenu().items
      .filter { !$0.isSeparatorItem && !$0.isSectionHeader && $0.view == nil }
      .map(\.title)
    #expect(activeCommands == ["自定义时长…", "有新版本 0.99.195…", "七巧设置…", "退出七巧"])
  }
}

#if !QIQIAO_STORE
@Test func officialUpdateBuildTags() throws {
  let old = try #require(AppVersion("1.0.0", fallbackBuild: 295))
  let current = try #require(AppVersion("1.0.0", fallbackBuild: 298))
  let latest = try #require(AppVersion("v1.0.0+298"))
  #expect(latest > old)
  #expect(latest == current)
  #expect(latest.displayText == current.displayText)
  #expect(latest.displayText == "1.0.0（构建 298）")
  #expect(throws: UpdateError.invalidResponse) {
    try LiveGitHubUpdateService.stableRelease(from: Data(#"{"payload":"W10=","signature":"AA=="}"#.utf8))
  }
}
#endif

@Test func manualUpdateRemainsAvailableAfterQuit() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  let staging = root.appendingPathComponent("staging")
  let source = staging.appendingPathComponent("七巧.app")
  let downloads = root.appendingPathComponent("downloads")
  for dir in [source, downloads] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
  let data = Data("verified".utf8)
  try data.write(to: source.appendingPathComponent("test"))
  try data.write(to: staging.appendingPathComponent("安装说明.pdf"))
  let candidate = UpdateCandidate(version: AppVersion("1.0.0+299")!, title: "", notes: "",
    publishedAt: nil, releaseURL: URL(string: "https://example.org")!, isPrerelease: false,
    asset: nil, archiveKind: nil, expectedSHA256: nil, checksumAsset: nil)
  let staged = StagedUpdate(candidate: candidate, stagedAppURL: source, stagingRootURL: staging,
    targetAppURL: source, signatureChanged: true, installable: false, installNote: nil)
  let first = try staged.saveManualCopy(in: downloads)
  let second = try staged.saveManualCopy(in: downloads)
  #expect(first != second)
  try fm.removeItem(at: staging)
  #expect(try Data(contentsOf: first.appendingPathComponent("test")) == data)
  #expect(try Data(contentsOf: first.deletingLastPathComponent().appendingPathComponent("安装说明.pdf")) == data)
}
