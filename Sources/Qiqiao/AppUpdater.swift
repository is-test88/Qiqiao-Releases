import AppKit
import CryptoKit
import Foundation
import Security
import Synchronization

/// Parsed semantic version supporting optional `v` prefix, prerelease labels, and build metadata.
struct AppVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
  let numbers: [Int]
  let prerelease: [String]
  let build: Int?
  let raw: String

  var description: String { raw }
  var displayText: String {
    guard let build else { return raw }
    return String(raw.prefix { $0 != "+" }) + "（构建 \(build)）"
  }
  var isPrerelease: Bool { !prerelease.isEmpty }

  init?(_ string: String, fallbackBuild: Int? = nil) {
    var trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
      trimmed.removeFirst()
    }
    guard !trimmed.isEmpty else { return nil }

    let buildParts = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
    let coreAndPre = String(buildParts[0])
    var parsedBuild = fallbackBuild
    if buildParts.count == 2 {
      let digits = String(buildParts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
      if let value = Int(digits), value >= 0 {
        parsedBuild = value
      }
    }

    let preParts = coreAndPre.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    let numberStrings = preParts[0].split(separator: ".", omittingEmptySubsequences: false)
    guard !numberStrings.isEmpty, numberStrings.count <= 6 else { return nil }
    var values: [Int] = []
    values.reserveCapacity(numberStrings.count)
    for part in numberStrings {
      guard !part.isEmpty, part.allSatisfy(\.isNumber), let value = Int(part), value >= 0 else {
        return nil
      }
      values.append(value)
    }

    var preIdentifiers: [String] = []
    if preParts.count == 2 {
      let rawPre = String(preParts[1])
      guard !rawPre.isEmpty else { return nil }
      let segments = rawPre.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
      guard !segments.isEmpty, segments.allSatisfy({ !$0.isEmpty }) else { return nil }
      preIdentifiers = segments
    }

    self.numbers = values
    self.prerelease = preIdentifiers
    self.build = parsedBuild
    self.raw = trimmed
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    compare(lhs, rhs) == 0
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    compare(lhs, rhs) < 0
  }

  private static func compare(_ lhs: Self, _ rhs: Self) -> Int {
    let count = max(lhs.numbers.count, rhs.numbers.count)
    for i in 0..<count {
      let a = i < lhs.numbers.count ? lhs.numbers[i] : 0
      let b = i < rhs.numbers.count ? rhs.numbers[i] : 0
      if a != b { return a < b ? -1 : 1 }
    }
    if lhs.prerelease.isEmpty != rhs.prerelease.isEmpty {
      return lhs.prerelease.isEmpty ? 1 : -1
    }
    let preCount = max(lhs.prerelease.count, rhs.prerelease.count)
    for i in 0..<preCount {
      if i >= lhs.prerelease.count { return -1 }
      if i >= rhs.prerelease.count { return 1 }
      let a = lhs.prerelease[i]
      let b = rhs.prerelease[i]
      if a == b { continue }
      let aNum = Int(a)
      let bNum = Int(b)
      switch (aNum, bNum) {
      case let (x?, y?):
        if x != y { return x < y ? -1 : 1 }
      case (_?, nil):
        return -1
      case (nil, _?):
        return 1
      case (nil, nil):
        let cmp = a.localizedStandardCompare(b)
        if cmp != .orderedSame { return cmp == .orderedAscending ? -1 : 1 }
      }
    }
    if let aBuild = lhs.build, let bBuild = rhs.build, aBuild != bBuild {
      return aBuild < bBuild ? -1 : 1
    }
    return 0
  }

  static func current(bundle: Bundle = .main) -> AppVersion {
    let short = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    let buildString = bundle.infoDictionary?["CFBundleVersion"] as? String
    let buildNumber = buildString.flatMap(Int.init)
    return AppVersion(short, fallbackBuild: buildNumber)
      ?? AppVersion("0.0.0", fallbackBuild: buildNumber)!
  }
}

struct UpdateRepository: Equatable, Sendable, CustomStringConvertible {
  static let defaultSlug = "is-test88/Qiqiao-Releases"
  static let infoPlistKey = "QiqiaoUpdateRepository"

  let owner: String
  let name: String

  var slug: String { "\(owner)/\(name)" }
  var description: String { slug }

  init?(slug raw: String) {
    var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let url = URL(string: cleaned), let host = url.host?.lowercased(),
      host == "github.com" || host == "www.github.com"
    {
      var path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      if path.hasSuffix(".git") { path.removeLast(4) }
      cleaned = path
    }
    let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 2 else { return nil }
    let owner = parts[0]
    let name = parts[1]
    guard Self.isValidComponent(owner), Self.isValidComponent(name) else { return nil }
    self.owner = owner
    self.name = name
  }

  private static func isValidComponent(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 100, value != ".", value != ".." else { return false }
    return value.allSatisfy { ch in
      ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".")
    }
  }

  var latestReleaseAPIURL: URL {
    URL(string: "https://api.github.com/repos/\(owner)/\(name)/releases/latest")!
  }

  var releasesListAPIURL: URL {
    URL(string: "https://api.github.com/repos/\(owner)/\(name)/releases?per_page=30")!
  }

  var releasesWebURL: URL {
    URL(string: "https://github.com/\(owner)/\(name)/releases")!
  }

  static func bundleDefault(bundle: Bundle = .main) -> UpdateRepository {
    if let configured = bundle.infoDictionary?[infoPlistKey] as? String,
      let repo = UpdateRepository(slug: configured)
    {
      return repo
    }
    return UpdateRepository(slug: defaultSlug)!
  }
}

struct GitHubAsset: Codable, Equatable, Sendable {
  let name: String
  let browserDownloadURL: URL
  let size: Int64
  let contentType: String?
  let digest: String?

  enum CodingKeys: String, CodingKey {
    case name
    case browserDownloadURL = "browser_download_url"
    case size
    case contentType = "content_type"
    case digest
  }
}

struct GitHubRelease: Codable, Equatable, Sendable {
  let tagName: String
  let name: String?
  let body: String?
  let htmlURL: URL
  let draft: Bool
  let prerelease: Bool
  let publishedAt: String?
  let assets: [GitHubAsset]

  enum CodingKeys: String, CodingKey {
    case tagName = "tag_name"
    case name
    case body
    case htmlURL = "html_url"
    case draft
    case prerelease
    case publishedAt = "published_at"
    case assets
  }
}

enum UpdateArchiveKind: String, Equatable, Sendable {
  case zip
  case dmg
  case tarGz
}

enum UpdateArchitecture: String, Equatable, Sendable {
  case arm64
  case x86_64

  static var current: UpdateArchitecture {
    var info = utsname()
    uname(&info)
    let machine = withUnsafePointer(to: &info.machine) {
      $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
        String(cString: $0)
      }
    }
    return machine.lowercased().contains("arm64") ? .arm64 : .x86_64
  }
}

struct UpdateCandidate: Equatable, Sendable {
  let version: AppVersion
  let title: String
  let notes: String
  let publishedAt: Date?
  let releaseURL: URL
  let isPrerelease: Bool
  let asset: GitHubAsset?
  let archiveKind: UpdateArchiveKind?
  let expectedSHA256: String?
  let checksumAsset: GitHubAsset?

  var mirrorURL: URL? = nil
  var displayVersion: String { version.displayText }
}

struct StagedUpdate: Equatable, Sendable {
  let candidate: UpdateCandidate
  let stagedAppURL: URL
  let stagingRootURL: URL
  let targetAppURL: URL
  let signatureChanged: Bool
  let installable: Bool
  let installNote: String?

  // The updater removes its staging directory on quit. Keep the user's copy outside it.
  func saveManualCopy(in downloads: URL) throws -> URL {
    let fm = FileManager.default
    let folder = downloads.appendingPathComponent("七巧更新-" + UUID().uuidString.prefix(8), isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let destination = folder.appendingPathComponent("七巧.app")
    do {
      try fm.copyItem(at: stagedAppURL, to: destination)
      let guide = stagedAppURL.deletingLastPathComponent().appendingPathComponent("安装说明.pdf")
      if (try? guide.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]))?.isRegularFile == true,
        (try? guide.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false {
        try fm.copyItem(at: guide, to: folder.appendingPathComponent("安装说明.pdf"))
      }
      return destination
    } catch {
      try? fm.removeItem(at: folder)
      throw error
    }
  }
}

enum UpdateAssetMatcher {
  static func archiveKind(for filename: String) -> UpdateArchiveKind? {
    let lower = filename.lowercased()
    if lower.hasSuffix(".zip") { return .zip }
    if lower.hasSuffix(".dmg") { return .dmg }
    if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { return .tarGz }
    return nil
  }

  static func parseSHA256Digest(_ raw: String?) -> String? {
    guard let raw else { return nil }
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if value.hasPrefix("sha256:") {
      value.removeFirst("sha256:".count)
    }
    guard value.count == 64, value.allSatisfy({ $0.isHexDigit }) else { return nil }
    return value
  }

  static func extractSHA256(fromChecksumText text: String, matching filename: String) -> String? {
    let target = filename.lowercased()
    let lines = text.components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    if lines.count == 1 {
      let tokens = lines[0].split(whereSeparator: \.isWhitespace).map(String.init)
      if let first = tokens.first, let hash = parseSHA256Digest(first) {
        if tokens.count == 1 { return hash }
        let listed = tokens.dropFirst().joined(separator: " ")
          .trimmingCharacters(in: CharacterSet(charactersIn: "* "))
          .lowercased()
        if listed == target || listed.hasSuffix("/" + target) { return hash }
      }
    }
    for line in lines {
      let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
      guard tokens.count >= 2 else { continue }
      if let hash = parseSHA256Digest(tokens[0]) {
        let listed = tokens.dropFirst().joined(separator: " ")
          .trimmingCharacters(in: CharacterSet(charactersIn: "* "))
          .lowercased()
        if listed == target || listed.hasSuffix("/" + target) { return hash }
      } else if line.lowercased().contains(target),
        let hash = tokens.compactMap({ parseSHA256Digest($0.trimmingCharacters(in: CharacterSet(charactersIn: "():,"))) }).first
      {
        return hash
      }
    }
    return nil
  }

  static func selectAsset(
    from assets: [GitHubAsset], arch: UpdateArchitecture = .current
  ) -> (asset: GitHubAsset, kind: UpdateArchiveKind, checksumAsset: GitHubAsset?)? {
    var best: (score: Int, asset: GitHubAsset, kind: UpdateArchiveKind)?
    for asset in assets {
      guard asset.browserDownloadURL.scheme?.lowercased() == "https",
        let kind = archiveKind(for: asset.name)
      else { continue }
      let lower = asset.name.lowercased()
      if isOtherPlatform(lower) || isExcludedArtifact(lower) { continue }
      let mentionsArm = lower.contains("arm64") || lower.contains("aarch64") || lower.contains("apple-silicon") || lower.contains("applesilicon")
      let mentionsX64 = lower.contains("x86_64") || lower.contains("x64") || lower.contains("amd64") || lower.contains("intel")
      let mentionsUniversal = lower.contains("universal") || (mentionsArm && mentionsX64)

      var score = 0
      if mentionsUniversal {
        score += 200
      } else if arch == .arm64 {
        if mentionsX64 { continue }
        score += mentionsArm ? 300 : 100
      } else {
        if mentionsArm { continue }
        score += mentionsX64 ? 300 : 100
      }

      switch kind {
      case .zip: score += 30
      case .dmg: score += 20
      case .tarGz: score += 10
      }

      if lower.contains("qiqiao") || lower.contains("七巧") { score += 5 }
      if best == nil || score > best!.score {
        best = (score, asset, kind)
      }
    }
    guard let chosen = best else { return nil }
    let checksum = findChecksumAsset(for: chosen.asset.name, in: assets)
    return (chosen.asset, chosen.kind, checksum)
  }

  private static func findChecksumAsset(for filename: String, in assets: [GitHubAsset]) -> GitHubAsset? {
    let lower = filename.lowercased()
    let exactNames = [lower + ".sha256", lower + ".sha256sum", lower + ".sha256.txt"]
    if let exact = assets.first(where: {
      $0.browserDownloadURL.scheme?.lowercased() == "https" && exactNames.contains($0.name.lowercased())
    }) {
      return exact
    }
    let genericNames = ["sha256sums", "sha256sums.txt", "checksums.txt", "checksums.sha256"]
    return assets.first(where: {
      $0.browserDownloadURL.scheme?.lowercased() == "https" && genericNames.contains($0.name.lowercased())
    })
  }

  private static func isOtherPlatform(_ lower: String) -> Bool {
    let tokens = ["windows", "win32", "win64", "linux", "ubuntu", "debian", "fedora", "android", "ios"]
    return tokens.contains { lower.contains($0) }
  }

  private static func isExcludedArtifact(_ lower: String) -> Bool {
    lower.contains("dsym") || lower.contains("symbols") || lower.contains("source")
  }

  static func candidate(
    from release: GitHubRelease, arch: UpdateArchitecture = .current
  ) -> UpdateCandidate? {
    guard !release.draft, release.htmlURL.scheme?.lowercased() == "https",
      let version = AppVersion(release.tagName)
    else { return nil }
    let matched = selectAsset(from: release.assets, arch: arch)
    let digest = parseSHA256Digest(matched?.asset.digest)
      ?? matched.flatMap { match in
        release.body.flatMap { body in extractSHA256(fromChecksumText: body, matching: match.asset.name) }
      }
    let published = release.publishedAt.flatMap(parseISO8601)
    let title = (release.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
      ?? "七巧 \(version.raw)"
    let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return UpdateCandidate(
      version: version,
      title: title,
      notes: notes,
      publishedAt: published,
      releaseURL: release.htmlURL,
      isPrerelease: release.prerelease,
      asset: matched?.asset,
      archiveKind: matched?.kind,
      expectedSHA256: digest,
      checksumAsset: matched?.checksumAsset
    )
  }

  static func selectBestRelease(
    from releases: [GitHubRelease], includePrereleases: Bool, arch: UpdateArchitecture = .current
  ) -> UpdateCandidate? {
    releases
      .filter { !$0.draft && (includePrereleases || !$0.prerelease) }
      .compactMap { candidate(from: $0, arch: arch) }
      .max { $0.version < $1.version }
  }

  private static func parseISO8601(_ string: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: string) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: string)
  }
}

enum UpdateError: LocalizedError, Equatable, Sendable {
  case unavailableInStore
  case invalidRepository
  case noReleases
  case rateLimited(resetAt: Date?)
  case httpStatus(Int)
  case invalidResponse
  case network(String)
  case unsupportedAsset
  case fileTooLarge
  case checksumMismatch
  case extractionFailed(String)
  case invalidBundle(String)
  case invalidSignature(String)
  case installFailed(String)

  var errorDescription: String? {
    switch self {
    case .unavailableInStore:
      "当前版本不支持应用内自动更新"
    case .invalidRepository:
      "GitHub 仓库格式不正确，请使用「用户名/仓库名」"
    case .noReleases:
      "GitHub 仓库尚未发布可下载的版本"
    case .rateLimited(let reset):
      if let reset {
        "GitHub 请求次数已达上限，请在 \(reset.formatted(date: .omitted, time: .shortened)) 后重试"
      } else {
        "GitHub 请求次数已达上限，请稍后再试"
      }
    case .httpStatus(let code):
      "GitHub 返回 HTTP \(code)，请稍后重试"
    case .invalidResponse:
      "未能解析 GitHub 返回的版本信息"
    case .network(let message):
      message.isEmpty ? "网络连接失败，请检查网络或代理设置" : "无法连接 GitHub：\(message)"
    case .unsupportedAsset:
      "该版本暂未提供适用于当前 Mac 架构的安装包，可前往 GitHub 手动下载"
    case .fileTooLarge:
      "更新包体积超出安全上限，已停止下载"
    case .checksumMismatch:
      "更新包 SHA-256 校验未通过，已自动放弃本次安装"
    case .extractionFailed(let detail):
      "解压更新包失败：\(detail)"
    case .invalidBundle(let detail):
      "更新包内容不完整：\(detail)"
    case .invalidSignature(let detail):
      "更新包签名校验未通过：\(detail)"
    case .installFailed(let detail):
      "无法启动更新安装：\(detail)"
    }
  }
}

protocol UpdateService: Sendable {
  func fetchLatestRelease(
    repository: UpdateRepository, includePrereleases: Bool
  ) async throws -> UpdateCandidate?

  func downloadAndPrepare(
    candidate: UpdateCandidate,
    progress: @escaping @Sendable (Double, Int64, Int64) -> Void
  ) async throws -> StagedUpdate

  func launchInstallHelper(for staged: StagedUpdate, parentPID: Int32) throws
  func cleanupStaging(at url: URL)
}

enum UpdateState: Equatable, Sendable {
  case idle
  case checking
  case upToDate(Date)
  case available(UpdateCandidate)
  case downloading(UpdateCandidate, progress: Double, received: Int64, total: Int64)
  case verifying(UpdateCandidate)
  case readyToInstall(StagedUpdate)
  case failed(String)

  var isBusy: Bool {
    switch self {
    case .checking, .downloading, .verifying: true
    default: false
    }
  }
}

#if !QIQIAO_STORE
  private final class GitHubDownloadDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    private struct State {
      var finished = false
      var continuation: CheckedContinuation<(URL, URLResponse), Error>?
      var destination: URL?
    }

    let maxBytes: Int64
    let onProgress: @Sendable (Double, Int64, Int64) -> Void
    private let state = Mutex(State())

    init(maxBytes: Int64, onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void) {
      self.maxBytes = maxBytes
      self.onProgress = onProgress
    }

    func start(
      task: URLSessionDownloadTask, saveTo destination: URL
    ) async throws -> (URL, URLResponse) {
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { cont in
          state.withLock { box in
            box.destination = destination
            box.continuation = cont
          }
          task.resume()
        }
      } onCancel: {
        task.cancel()
      }
    }

    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      guard request.url?.scheme?.lowercased() == "https" else {
        completionHandler(nil)
        return
      }
      completionHandler(request)
    }

    func urlSession(
      _ session: URLSession, downloadTask: URLSessionDownloadTask,
      didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
      totalBytesExpectedToWrite: Int64
    ) {
      if totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes {
        downloadTask.cancel()
        resume(with: .failure(UpdateError.fileTooLarge))
        return
      }
      let fraction = totalBytesExpectedToWrite > 0
        ? min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        : 0
      onProgress(fraction, totalBytesWritten, max(0, totalBytesExpectedToWrite))
    }

    func urlSession(
      _ session: URLSession, downloadTask: URLSessionDownloadTask,
      didFinishDownloadingTo location: URL
    ) {
      let target = state.withLock { $0.destination }
      guard let target else {
        resume(with: .failure(UpdateError.invalidResponse))
        return
      }
      do {
        if FileManager.default.fileExists(atPath: target.path) {
          try FileManager.default.removeItem(at: target)
        }
        try FileManager.default.moveItem(at: location, to: target)
        guard let response = downloadTask.response else {
          resume(with: .failure(UpdateError.invalidResponse))
          return
        }
        resume(with: .success((target, response)))
      } catch {
        resume(with: .failure(UpdateError.extractionFailed(error.localizedDescription)))
      }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      guard let error else { return }
      if (error as NSError).code == NSURLErrorCancelled {
        resume(with: .failure(CancellationError()))
      } else {
        resume(with: .failure(UpdateError.network(error.localizedDescription)))
      }
    }

    private func resume(with result: Result<(URL, URLResponse), Error>) {
      let cont: CheckedContinuation<(URL, URLResponse), Error>? = state.withLock { box in
        guard !box.finished else { return nil }
        box.finished = true
        let c = box.continuation
        box.continuation = nil
        return c
      }
      cont?.resume(with: result)
    }
  }

  private final class HTTPSOnlyDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
    }
  }

  struct LiveGitHubUpdateService: UpdateService {
    static let maxDownloadBytes: Int64 = 512 << 20

    private static func makeSession(delegate: URLSessionDelegate? = nil, timeout: TimeInterval = 30) -> URLSession {
      let config = URLSessionConfiguration.ephemeral
      config.httpCookieStorage = nil
      config.urlCredentialStorage = nil
      config.urlCache = nil
      config.timeoutIntervalForRequest = timeout
      config.timeoutIntervalForResource = max(timeout, 300)
      return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    private static func userAgent() -> String {
      "Qiqiao/\(AppVersion.current().raw)"
    }

    static let mirrorRoot = URL(string: "https://qiqiao-feedback.netlify.app/updates/")!
    private struct SignedFeed: Decodable {
      let payload: Data
      let signature: Data
    }

    static func stableRelease(from data: Data) throws -> UpdateCandidate {
      guard data.count <= 256 * 1024,
        let feed = try? JSONDecoder().decode(SignedFeed.self, from: data),
        let keyData = Data(base64Encoded: "OuMzDXY7hPX43OVly2E8O6ugxyrJCVp2yNBNlGccvbA="),
        let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
        key.isValidSignature(feed.signature, for: feed.payload),
        var candidate = try release(from: feed.payload, includePrereleases: false),
        let asset = candidate.asset, let build = candidate.version.build,
        candidate.archiveKind == .zip, candidate.expectedSHA256 != nil,
        asset.browserDownloadURL.host == "github.com",
        asset.name == (asset.name as NSString).lastPathComponent
      else { throw UpdateError.invalidResponse }
      candidate.mirrorURL = mirrorRoot.appendingPathComponent(String(build)).appendingPathComponent(asset.name)
      return candidate
    }

    private func fetchStableRelease() async throws -> UpdateCandidate {
      let session = Self.makeSession(delegate: HTTPSOnlyDelegate(), timeout: 6)
      defer { session.invalidateAndCancel() }
      let (data, response) = try await session.data(from: Self.mirrorRoot.appendingPathComponent("stable.json"))
      guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.invalidResponse }
      return try Self.stableRelease(from: data)
    }

    func fetchLatestRelease(
      repository: UpdateRepository, includePrereleases: Bool
    ) async throws -> UpdateCandidate? {
      if repository.slug == UpdateRepository.defaultSlug && !includePrereleases {
        do { return try await fetchStableRelease() }
        catch { try Task.checkCancellation() }
      }
      let url = repository.releasesListAPIURL
      var request = URLRequest(url: url)
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
      request.setValue(Self.userAgent(), forHTTPHeaderField: "User-Agent")

      let session = Self.makeSession(delegate: HTTPSOnlyDelegate(), timeout: 20)
      defer { session.invalidateAndCancel() }

      let data: Data
      let response: URLResponse
      do {
        (data, response) = try await session.data(for: request)
      } catch is CancellationError {
        throw CancellationError()
      } catch let err as URLError where err.code == .cancelled {
        throw CancellationError()
      } catch {
        throw UpdateError.network(error.localizedDescription)
      }

      guard let http = response as? HTTPURLResponse else { throw UpdateError.invalidResponse }
      if http.statusCode == 404 {
        throw UpdateError.httpStatus(404)
      }
      if http.statusCode == 403 || http.statusCode == 429 {
        let remaining = http.value(forHTTPHeaderField: "X-RateLimit-Remaining")
        if remaining == "0" || http.statusCode == 429 {
          let reset = http.value(forHTTPHeaderField: "X-RateLimit-Reset")
            .flatMap(TimeInterval.init)
            .map { Date(timeIntervalSince1970: $0) }
          throw UpdateError.rateLimited(resetAt: reset)
        }
        throw UpdateError.httpStatus(http.statusCode)
      }
      guard (200...299).contains(http.statusCode) else {
        throw UpdateError.httpStatus(http.statusCode)
      }

      return try Self.release(from: data, includePrereleases: includePrereleases)
    }

    static func release(from data: Data, includePrereleases: Bool) throws -> UpdateCandidate? {
      guard let list = try? JSONDecoder().decode([GitHubRelease].self, from: data) else {
        throw UpdateError.invalidResponse
      }
      // A release may exist before the matching Mac archive finishes uploading.
      return list.compactMap { UpdateAssetMatcher.candidate(from: $0) }
        .filter { $0.asset != nil && (includePrereleases || (!$0.isPrerelease && !$0.version.isPrerelease)) }
        .max { $0.version < $1.version }
    }

    // Region is a local preference, never a geolocation request.
    static func downloadSources(
      for candidate: UpdateCandidate, region: String? = Locale.current.region?.identifier
    ) -> [URL] {
      guard let asset = candidate.asset else { return [] }
      let github = asset.browserDownloadURL
      // Only signed stable feeds set mirrorURL. Keep custom repositories untouched.
      guard let mirror = candidate.mirrorURL, candidate.expectedSHA256 != nil,
        let build = candidate.version.build else { return [github] }
      let version = candidate.version.numbers.map(String.init).joined(separator: ".")
      let gitee = URL(string: "https://gitee.com/fantasy0114/Qiqiao-Releases/releases/download/")!
        .appendingPathComponent("v\(version)-\(build)").appendingPathComponent(asset.name)
      return region == "CN" ? [gitee, github, mirror] : [github, gitee, mirror]
    }

    static func fetchArchive(
      from sources: [URL], to file: URL, digest: String?,
      download: (URL) async throws -> Void
    ) async throws {
      guard !sources.isEmpty else { throw UpdateError.unsupportedAsset }
      for (index, source) in sources.enumerated() {
        try Task.checkCancellation()
        do {
          try await download(source)
          try Task.checkCancellation()
          if let digest, try sha256Hex(of: file) != digest { throw UpdateError.checksumMismatch }
          return
        } catch {
          try? FileManager.default.removeItem(at: file)
          try Task.checkCancellation()
          if error is CancellationError || (error as? URLError)?.code == .cancelled
            || index == sources.count - 1 { throw error }
        }
      }
    }

    func downloadAndPrepare(
      candidate: UpdateCandidate,
      progress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws -> StagedUpdate {
      guard let asset = candidate.asset, let kind = candidate.archiveKind else {
        throw UpdateError.unsupportedAsset
      }
      guard asset.browserDownloadURL.scheme?.lowercased() == "https" else {
        throw UpdateError.unsupportedAsset
      }
      if asset.size > Self.maxDownloadBytes {
        throw UpdateError.fileTooLarge
      }

      let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("qiqiao-update-" + UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

      do {
        let safeFilename = asset.name.replacingOccurrences(of: "/", with: "_")
        let archiveURL = root.appendingPathComponent(safeFilename)
        let sources = Self.downloadSources(for: candidate)
        try await Self.fetchArchive(from: sources, to: archiveURL, digest: candidate.expectedSHA256) { url in
          progress(0, 0, asset.size)
          try await downloadFile(from: url, to: archiveURL, progress: progress)
        }
        if candidate.expectedSHA256 == nil {
          guard let checksum = candidate.checksumAsset,
            let text = try? await fetchSmallText(from: checksum.browserDownloadURL),
            let digest = UpdateAssetMatcher.extractSHA256(fromChecksumText: text, matching: asset.name),
            try Self.sha256Hex(of: archiveURL) == digest
          else { throw UpdateError.checksumMismatch }
        }
        try Task.checkCancellation()

        let extractDir = root.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let stagedApp = try extractApp(from: archiveURL, kind: kind, into: extractDir)
        try Task.checkCancellation()

        let currentApp = Bundle.main.bundleURL.standardizedFileURL
        let validation = try Self.validateCandidateApp(stagedApp, currentApp: currentApp, version: candidate.version)

        return StagedUpdate(
          candidate: candidate,
          stagedAppURL: stagedApp,
          stagingRootURL: root,
          targetAppURL: currentApp,
          signatureChanged: validation.signatureChanged,
          installable: validation.installable,
          installNote: validation.note
        )
      } catch {
        cleanupStaging(at: root)
        throw error
      }
    }

    func downloadFile(
      from url: URL, to destination: URL,
      progress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws {
      let delegate = GitHubDownloadDelegate(maxBytes: Self.maxDownloadBytes, onProgress: progress)
      let session = Self.makeSession(delegate: delegate, timeout: 15)
      defer { session.invalidateAndCancel() }
      var request = URLRequest(url: url)
      request.setValue(Self.userAgent(), forHTTPHeaderField: "User-Agent")
      let task = session.downloadTask(with: request)
      let (_, response) = try await delegate.start(task: task, saveTo: destination)
      guard let http = response as? HTTPURLResponse else { throw UpdateError.invalidResponse }
      guard (200...299).contains(http.statusCode) else { throw UpdateError.httpStatus(http.statusCode) }
    }

    private func fetchSmallText(from url: URL) async throws -> String {
      let session = Self.makeSession(delegate: HTTPSOnlyDelegate(), timeout: 15)
      defer { session.invalidateAndCancel() }
      var request = URLRequest(url: url)
      request.setValue(Self.userAgent(), forHTTPHeaderField: "User-Agent")
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
        data.count <= 256 * 1024, let text = String(data: data, encoding: .utf8)
      else { throw UpdateError.invalidResponse }
      return text
    }

    static func sha256Hex(of fileURL: URL) throws -> String {
      let handle = try FileHandle(forReadingFrom: fileURL)
      defer { try? handle.close() }
      var hasher = SHA256()
      while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
        hasher.update(data: chunk)
      }
      return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func extractApp(from archive: URL, kind: UpdateArchiveKind, into directory: URL) throws -> URL {
      switch kind {
      case .zip:
        try Self.runTool("/usr/bin/ditto", arguments: ["-xk", archive.path, directory.path])
        return try Self.locateSingleApp(in: directory)
      case .tarGz:
        try Self.runTool("/usr/bin/tar", arguments: ["-xzf", archive.path, "-C", directory.path])
        return try Self.locateSingleApp(in: directory)
      case .dmg:
        let mountPoint = directory.appendingPathComponent("dmg-mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try Self.runTool(
          "/usr/bin/hdiutil",
          arguments: ["attach", "-nobrowse", "-readonly", "-mountpoint", mountPoint.path, archive.path]
        )
        defer {
          _ = try? Self.runTool("/usr/bin/hdiutil", arguments: ["detach", "-force", mountPoint.path])
        }
        let mountedApp = try Self.locateSingleApp(in: mountPoint)
        let copiedApp = directory.appendingPathComponent(mountedApp.lastPathComponent, isDirectory: true)
        try Self.runTool("/usr/bin/ditto", arguments: [mountedApp.path, copiedApp.path])
        return copiedApp
      }
    }

    private static func locateSingleApp(in directory: URL) throws -> URL {
      let fm = FileManager.default
      let top = (try? fm.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
      )) ?? []
      let directApps = top.filter { isRegularAppBundle($0) }
      if directApps.count == 1 { return directApps[0] }
      if directApps.count > 1 {
        throw UpdateError.invalidBundle("安装包中包含多个 .app 目录")
      }
      var nestedApps: [URL] = []
      for item in top where !isSymlink(item) {
        let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        guard isDir else { continue }
        let children = (try? fm.contentsOfDirectory(
          at: item, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
          options: [.skipsHiddenFiles]
        )) ?? []
        nestedApps.append(contentsOf: children.filter { isRegularAppBundle($0) })
      }
      guard nestedApps.count == 1 else {
        throw UpdateError.invalidBundle(nestedApps.isEmpty ? "未找到七巧.app" : "安装包中包含多个 .app 目录")
      }
      return nestedApps[0]
    }

    private static func isSymlink(_ url: URL) -> Bool {
      (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
    }

    private static func isRegularAppBundle(_ url: URL) -> Bool {
      guard url.pathExtension == "app", !isSymlink(url) else { return false }
      let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
      return isDir
    }

    private struct ValidationResult {
      let signatureChanged: Bool
      let installable: Bool
      let note: String?
    }

    private static func validateCandidateApp(_ stagedApp: URL, currentApp: URL, version: AppVersion) throws -> ValidationResult {
      let infoURL = stagedApp.appendingPathComponent("Contents/Info.plist")
      guard let data = try? Data(contentsOf: infoURL),
        let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
        let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty,
        let executableName = plist["CFBundleExecutable"] as? String, !executableName.isEmpty
      else {
        throw UpdateError.invalidBundle("缺少有效的 Info.plist")
      }

      guard let short = plist["CFBundleShortVersionString"] as? String,
        let stagedVersion = AppVersion(short, fallbackBuild: (plist["CFBundleVersion"] as? String).flatMap(Int.init)),
        stagedVersion == version, stagedVersion > AppVersion.current() else {
        throw UpdateError.invalidBundle("安装包版本与更新信息不符")
      }
      let executableURL = stagedApp.appendingPathComponent("Contents/MacOS/\(executableName)")
      guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
        throw UpdateError.invalidBundle("缺少可执行主程序")
      }

      if let currentID = Bundle.main.bundleIdentifier, !currentID.isEmpty, bundleID != currentID {
        throw UpdateError.invalidBundle("应用标识不匹配（当前 \(currentID)，新包 \(bundleID)）")
      }

      var candidateCode: SecStaticCode?
      let createStatus = SecStaticCodeCreateWithPath(stagedApp as CFURL, [], &candidateCode)
      guard createStatus == errSecSuccess, let candidateCode else {
        throw UpdateError.invalidSignature("无法读取更新包签名")
      }
      let checkFlags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
      var cfError: Unmanaged<CFError>?
      let validStatus = SecStaticCodeCheckValidityWithErrors(candidateCode, checkFlags, nil, &cfError)
      guard validStatus == errSecSuccess else {
        let message = (cfError?.takeRetainedValue() as Error?)?.localizedDescription ?? "OSStatus \(validStatus)"
        throw UpdateError.invalidSignature(message)
      }

      var signatureChanged = true
      var currentCode: SecStaticCode?
      if currentApp.pathExtension == "app",
        SecStaticCodeCreateWithPath(currentApp as CFURL, [], &currentCode) == errSecSuccess,
        let currentCode
      {
        var requirement: SecRequirement?
        if SecCodeCopyDesignatedRequirement(currentCode, [], &requirement) == errSecSuccess,
          let requirement
        {
          var reqText: CFString?
          let reqString: String
          if SecRequirementCopyString(requirement, [], &reqText) == errSecSuccess, let reqText {
            reqString = reqText as String
          } else {
            reqString = ""
          }
          // Ad-hoc cdhash requirements always change between builds; real certificate requirements should match.
          if !reqString.hasPrefix("cdhash ") {
            let matchStatus = SecStaticCodeCheckValidityWithErrors(candidateCode, checkFlags, requirement, nil)
            signatureChanged = matchStatus != errSecSuccess
          }
        }
      }

      let canReplace: Bool
      let installNote: String?
      if currentApp.pathExtension != "app" {
        canReplace = false
        installNote = "当前以开发二进制运行，无法直接原地替换。可在访达中打开下载好的应用包手动安装。"
      } else if signatureChanged {
        canReplace = false
        installNote = "无法确认新旧签名一致。请先核对来源，点「保存到下载」后退出七巧，再将新版拖入「应用程序」替换。"
      } else if currentApp.path.contains("/AppTranslocation/") {
        canReplace = false
        installNote = "当前应用正运行在系统隔离路径，请先将七巧移至「应用程序」文件夹后再自动更新。"
      } else if !FileManager.default.isWritableFile(atPath: currentApp.deletingLastPathComponent().path) {
        canReplace = false
        installNote = "当前应用目录不可写，可在访达中打开下载好的应用包手动替换。"
      } else {
        canReplace = true
        installNote = nil
      }

      return ValidationResult(signatureChanged: signatureChanged, installable: canReplace, note: installNote)
    }

    private static func runTool(_ path: String, arguments: [String]) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: path)
      process.arguments = arguments
      let stderrPipe = Pipe()
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = stderrPipe
      try process.run()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        let raw = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        throw UpdateError.extractionFailed(text.isEmpty ? "退出码 \(process.terminationStatus)" : text)
      }
    }

    func launchInstallHelper(for staged: StagedUpdate, parentPID: Int32) throws {
      guard staged.installable else {
        throw UpdateError.installFailed(staged.installNote ?? "当前位置不支持自动替换")
      }
      let backupURL = staged.targetAppURL.deletingLastPathComponent()
        .appendingPathComponent(".\(staged.targetAppURL.lastPathComponent).backup-\(UUID().uuidString)")

      // Pass all file paths strictly as positional parameters ($1..$5), never interpolated into shell text.
      let script = """
        pid="$1"
        target="$2"
        staged="$3"
        backup="$4"
        staging_root="$5"
        i=0
        while kill -0 "$pid" 2>/dev/null; do
          i=$((i + 1))
          if [ "$i" -ge 300 ]; then
            exit 1
          fi
          sleep 0.1
        done
        if ! /bin/mv "$target" "$backup"; then
          exit 2
        fi
        if ! /bin/mv "$staged" "$target"; then
          /bin/mv "$backup" "$target" 2>/dev/null || true
          exit 3
        fi
        /bin/rm -rf "$backup" "$staging_root" 2>/dev/null || true
        /usr/bin/open "$target"
        """

      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = [
        "-c", script, "qiqiao-updater",
        String(parentPID),
        staged.targetAppURL.path,
        staged.stagedAppURL.path,
        backupURL.path,
        staged.stagingRootURL.path,
      ]
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      do {
        try process.run()
      } catch {
        throw UpdateError.installFailed(error.localizedDescription)
      }
    }

    func cleanupStaging(at url: URL) {
      try? FileManager.default.removeItem(at: url)
    }
  }
#endif

struct DisabledUpdateService: UpdateService {
  func fetchLatestRelease(repository: UpdateRepository, includePrereleases: Bool) async throws -> UpdateCandidate? {
    throw UpdateError.unavailableInStore
  }
  func downloadAndPrepare(
    candidate: UpdateCandidate, progress: @escaping @Sendable (Double, Int64, Int64) -> Void
  ) async throws -> StagedUpdate {
    throw UpdateError.unavailableInStore
  }
  func launchInstallHelper(for staged: StagedUpdate, parentPID: Int32) throws {
    throw UpdateError.unavailableInStore
  }
  func cleanupStaging(at url: URL) {}
}

@MainActor @Observable final class UpdateController {
  private static let autoCheckKey = "update.automatic.v1"
  private static let skippedVersionKey = "update.skippedVersion.v1"
  private static let lastCheckedKey = "update.lastChecked.v1"
  static let automaticCheckInterval: TimeInterval = 24 * 60 * 60

  var state: UpdateState = .idle
  var automaticCheck: Bool {
    didSet {
      guard oldValue != automaticCheck else { return }
      defaults.set(automaticCheck, forKey: Self.autoCheckKey)
      if automaticCheck {
        scheduleBackgroundChecksIfNeeded()
      } else {
        backgroundTask?.cancel()
        backgroundTask = nil
        if !state.isBusy { cancelActiveWork() }
      }
    }
  }
  var skippedVersion: String? {
    didSet {
      if let skippedVersion, !skippedVersion.isEmpty {
        defaults.set(skippedVersion, forKey: Self.skippedVersionKey)
      } else {
        defaults.removeObject(forKey: Self.skippedVersionKey)
      }
    }
  }
  var lastCheckedAt: Date? {
    didSet {
      if let lastCheckedAt {
        defaults.set(lastCheckedAt.timeIntervalSince1970, forKey: Self.lastCheckedKey)
      } else {
        defaults.removeObject(forKey: Self.lastCheckedKey)
      }
    }
  }

  let currentVersion: AppVersion
  let defaultRepository: UpdateRepository
  let isSupported: Bool

  // The signed update feed distributes only the public application.
  static func supportsReleaseFeed(bundleID: String?) -> Bool {
    bundleID == "io.github.is-test88.Qiqiao"
  }

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let service: any UpdateService
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private var activeTask: Task<Void, Never>?
  @ObservationIgnored var onNewVersion: ((String) -> Bool)?
  @ObservationIgnored private var backgroundTask: Task<Void, Never>?
  @ObservationIgnored private var armedInstall: StagedUpdate?
  @ObservationIgnored var onRequestTerminate: (() -> Void)?

  var actionableCandidate: UpdateCandidate? {
    switch state {
    case .available(let candidate): candidate
    case .downloading(let candidate, _, _, _): candidate
    case .verifying(let candidate): candidate
    case .readyToInstall(let staged): staged.candidate
    default: nil
    }
  }

  var hasAvailableUpdate: Bool {
    guard let candidate = actionableCandidate else { return false }
    return skippedVersion != candidate.version.raw
  }

  init(
    defaults: UserDefaults = .standard,
    currentVersion: AppVersion = .current(),
    defaultRepository: UpdateRepository = .bundleDefault(),
    supported: Bool? = nil,
    service: (any UpdateService)? = nil,
    now: @escaping () -> Date = Date.init
  ) {
    self.defaults = defaults
    self.currentVersion = currentVersion
    self.defaultRepository = defaultRepository
    self.now = now

    #if QIQIAO_STORE
      let defaultSupported = false
    #else
      let defaultSupported = !AppEnvironment.sandboxed
        && Self.supportsReleaseFeed(bundleID: Bundle.main.bundleIdentifier)
    #endif
    let resolvedSupported = supported ?? defaultSupported
    self.isSupported = resolvedSupported

    if let service {
      self.service = service
    } else {
      #if QIQIAO_STORE
        self.service = DisabledUpdateService()
      #else
        self.service = resolvedSupported ? LiveGitHubUpdateService() : DisabledUpdateService()
      #endif
    }

    if defaults.object(forKey: Self.autoCheckKey) == nil {
      self.automaticCheck = true
    } else {
      self.automaticCheck = defaults.bool(forKey: Self.autoCheckKey)
    }
    self.skippedVersion = defaults.string(forKey: Self.skippedVersionKey)
    let ts = defaults.double(forKey: Self.lastCheckedKey)
    self.lastCheckedAt = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
  }

  func waitForCurrentOperation() async {
    await activeTask?.value
  }

  func checkForUpdates(userInitiated: Bool) {
    guard isSupported else {
      if userInitiated { state = .failed(UpdateError.unavailableInStore.localizedDescription) }
      return
    }
    guard !state.isBusy else { return }
    if case .readyToInstall = state { return }
    // A manual check can take over a silent request without racing its result.
    if activeTask != nil {
      guard userInitiated else { return }
      cancelActiveWork()
    }
    if userInitiated { state = .checking }
    let repo = defaultRepository
    let service = self.service
    activeTask = Task { [weak self] in
      defer { if !Task.isCancelled { self?.activeTask = nil } }
      do {
        let candidate = try await service.fetchLatestRelease(
          repository: repo, includePrereleases: false)
        guard !Task.isCancelled, let self else { return }
        let checkedAt = self.now()
        self.lastCheckedAt = checkedAt
        guard let candidate, candidate.version > self.currentVersion else {
          self.state = .upToDate(checkedAt)
          return
        }
        if self.skippedVersion == candidate.version.raw {
          guard userInitiated else { self.state = .idle; return }
          self.skippedVersion = nil
        }
        self.state = .available(candidate)
        let key = "update.notified." + repo.slug
        if userInitiated || (self.automaticCheck && self.defaults.string(forKey: key) != candidate.version.raw) {
          if userInitiated || self.onNewVersion?(candidate.displayVersion) == true {
            self.defaults.set(candidate.version.raw, forKey: key)
          }
        }
      } catch {
        guard !Task.isCancelled, let self else { return }
        if userInitiated { self.state = .failed("暂时无法检查更新，请稍后重试") }
      }
    }
  }

  func downloadUpdate() {
    guard isSupported, case .available(let candidate) = state else { return }
    cancelActiveWork()
    guard candidate.asset != nil else {
      NSWorkspace.shared.open(candidate.releaseURL)
      return
    }
    state = .downloading(candidate, progress: 0, received: 0, total: candidate.asset?.size ?? 0)
    let service = self.service
    activeTask = Task { [weak self] in
      defer { if !Task.isCancelled { self?.activeTask = nil } }
      do {
        let staged = try await service.downloadAndPrepare(candidate: candidate) { [weak self] fraction, received, total in
          Task { @MainActor [weak self] in
            guard let self else { return }
            if case .downloading(let current, _, _, _) = self.state, current == candidate {
              if fraction >= 1.0 && total > 0 {
                self.state = .verifying(candidate)
              } else {
                self.state = .downloading(candidate, progress: fraction, received: received, total: total)
              }
            }
          }
        }
        guard !Task.isCancelled, let self else {
          service.cleanupStaging(at: staged.stagingRootURL)
          return
        }
        self.savedManualUpdate = nil
        self.state = .readyToInstall(staged)
      } catch is CancellationError {
        if let self, !Task.isCancelled { self.state = .available(candidate) }
      } catch let err as UpdateError {
        if let self, !Task.isCancelled { self.state = .failed(err.localizedDescription) }
      } catch {
        if let self, !Task.isCancelled { self.state = .failed(error.localizedDescription) }
      }
    }
  }

  func skipCurrentVersion() {
    guard let candidate = actionableCandidate else { return }
    cleanupStagedIfNeeded()
    cancelActiveWork()
    skippedVersion = candidate.version.raw
    state = .idle
  }

  func cancelActiveWork() {
    activeTask?.cancel()
    activeTask = nil
    switch state {
    case .checking:
      state = .idle
    case .downloading(let candidate, _, _, _), .verifying(let candidate):
      state = .available(candidate)
    default:
      break
    }
  }

  func installAndRelaunch() {
    guard case .readyToInstall(let staged) = state else { return }
    guard staged.installable else {
      revealStagedPackage()
      return
    }
    armedInstall = staged
    if let onRequestTerminate {
      onRequestTerminate()
    } else {
      NSApp.terminate(nil)
    }
  }

  private var savedManualUpdate: URL?

  func revealStagedPackage() {
    guard case .readyToInstall(let staged) = state else { return }
    if staged.installable {
      NSWorkspace.shared.activateFileViewerSelecting([staged.stagedAppURL])
      return
    }
    do {
      if let savedManualUpdate, FileManager.default.fileExists(atPath: savedManualUpdate.path) {
        NSWorkspace.shared.activateFileViewerSelecting([savedManualUpdate])
        return
      }
      let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
        appropriateFor: nil, create: true)
      let saved = try staged.saveManualCopy(in: downloads)
      savedManualUpdate = saved
      NSWorkspace.shared.activateFileViewerSelecting([saved])
    } catch {
      let alert = NSAlert()
      alert.messageText = "无法保存更新"
      alert.informativeText = "请检查「下载」文件夹的写入权限和剩余空间，然后重试。"
      alert.runModal()
    }
  }

  func disarmPendingInstall() {
    armedInstall = nil
  }

  /// Called from `applicationWillTerminate` after all archives are cleanly flushed.
  func executeArmedInstallIfNeeded(parentPID: Int32 = getpid()) {
    activeTask?.cancel()
    backgroundTask?.cancel()
    guard let staged = armedInstall else {
      cleanupStagedIfNeeded()
      return
    }
    armedInstall = nil
    do {
      try service.launchInstallHelper(for: staged, parentPID: parentPID)
    } catch {
      service.cleanupStaging(at: staged.stagingRootURL)
    }
  }

  func startBackgroundScheduler(initialDelay: Duration = .seconds(12)) {
    #if !QIQIAO_STORE
      #if PREVIEW_FIXTURES
        guard !CommandLine.arguments.contains("--snapshot"), !CommandLine.arguments.contains("--fixtures") else { return }
      #endif
      guard isSupported, Bundle.main.bundleURL.pathExtension == "app" else { return }
      scheduleBackgroundChecksIfNeeded(initialDelay: initialDelay)
    #endif
  }

  func scheduleBackgroundChecksIfNeeded(initialDelay: Duration = .seconds(12)) {
    backgroundTask?.cancel()
    backgroundTask = nil
    guard isSupported, automaticCheck else { return }
    backgroundTask = Task { [weak self] in
      do {
        try await Task.sleep(for: initialDelay)
      } catch {
        return
      }
      // Check on each launch so a pending badge survives a restart. Only the
      // first discovery prompts. Re-evaluate wall time after the Mac wakes.
      var next = Date.distantPast
      while !Task.isCancelled {
        guard self?.automaticCheck == true else { return }
        if let self, self.now() >= next {
          let before = self.lastCheckedAt
          self.checkForUpdates(userInitiated: false)
          await self.waitForCurrentOperation()
          if let last = self.lastCheckedAt, last != before {
            next = last.addingTimeInterval(Self.automaticCheckInterval)
          } else {
            next = self.now().addingTimeInterval(3600)
          }
        }
        guard let now = self?.now() else { return }
        let delay = min(3600, max(1, next.timeIntervalSince(now)))
        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      }
    }
  }

  func stop() {
    activeTask?.cancel()
    activeTask = nil
    backgroundTask?.cancel()
    backgroundTask = nil
  }

  private func cleanupStagedIfNeeded() {
    if case .readyToInstall(let staged) = state, armedInstall?.stagingRootURL != staged.stagingRootURL {
      service.cleanupStaging(at: staged.stagingRootURL)
    }
  }
}
