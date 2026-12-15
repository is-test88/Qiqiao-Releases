import AppIntents
import Darwin
import Foundation
import UniformTypeIdentifiers

enum ShelfIntentDestination: String, AppEnum {
  case current, new, named

  static var typeDisplayRepresentation: TypeDisplayRepresentation { "目标暂存架" }
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
    [.current: "当前暂存架", .new: "新建暂存架", .named: "指定名称的暂存架"]
  }

  // A hidden name from a previous choice must never redirect a later run.
  fileprivate func resolve(_ name: IntentParameter<String?>) throws -> ShelfIntentTarget {
    switch self {
    case .current: return .current
    case .new: return .new
    case .named:
      guard let value = name.wrappedValue?.trimmingCharacters(in: .whitespacesAndNewlines),
        !value.isEmpty
      else { throw name.needsValueError("请输入要使用的暂存架名称") }
      return .named(value)
    }
  }
}

struct OpenShelfIntent: AppIntent {
  static var title: LocalizedStringResource { "打开暂存架" }
  static var openAppWhenRun: Bool { true }
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

  @Parameter(title: "暂存架名称", description: "留空打开当前暂存架。")
  var name: String?

  static var parameterSummary: some ParameterSummary {
    Summary("打开暂存架 \(\.$name)")
  }

  func perform() async throws -> some IntentResult {
    let value = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    try await ShelfIntentBridge.run(.open(value.isEmpty ? .current : .named(value)))
    return .result()
  }
}

struct CreateShelfIntent: AppIntent {
  static var title: LocalizedStringResource { "新建暂存架" }
  static var openAppWhenRun: Bool { true }
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

  @Parameter(title: "暂存架名称", description: "留空由七巧自动命名。")
  var name: String?

  static var parameterSummary: some ParameterSummary {
    Summary("新建暂存架 \(\.$name)")
  }

  func perform() async throws -> some IntentResult {
    let value = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    try await ShelfIntentBridge.run(.create(value.isEmpty ? nil : value))
    return .result()
  }
}

struct AddShelfTextIntent: AppIntent {
  static var title: LocalizedStringResource { "添加文字到暂存架" }
  static var openAppWhenRun: Bool { true }
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

  @Parameter(title: "文字") var text: String
  @Parameter(title: "添加到", default: .current) var destination: ShelfIntentDestination
  @Parameter(title: "暂存架名称") var name: String?

  static var parameterSummary: some ParameterSummary {
    When(\.$destination, .equalTo, ShelfIntentDestination.named) {
      Summary("将 \(\.$text) 添加到\(\.$destination)「\(\.$name)」")
    } otherwise: {
      Summary("将 \(\.$text) 添加到\(\.$destination)")
    }
  }

  func perform() async throws -> some IntentResult {
    try await ShelfIntentBridge.run(.text(text, destination.resolve($name)))
    return .result()
  }
}

struct AddShelfLinkIntent: AppIntent {
  static var title: LocalizedStringResource { "添加网页链接到暂存架" }
  static var openAppWhenRun: Bool { true }
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

  @Parameter(title: "网页链接", description: "使用不含用户名和密码的 HTTP 或 HTTPS 链接。")
  var link: URL
  @Parameter(title: "添加到", default: .current) var destination: ShelfIntentDestination
  @Parameter(title: "暂存架名称") var name: String?

  static var parameterSummary: some ParameterSummary {
    When(\.$destination, .equalTo, ShelfIntentDestination.named) {
      Summary("将 \(\.$link) 添加到\(\.$destination)「\(\.$name)」")
    } otherwise: {
      Summary("将 \(\.$link) 添加到\(\.$destination)")
    }
  }

  func perform() async throws -> some IntentResult {
    try await ShelfIntentBridge.run(.link(link, destination.resolve($name)))
    return .result()
  }
}

struct AddShelfImageIntent: AppIntent {
  static var title: LocalizedStringResource { "添加图片到暂存架" }
  static var openAppWhenRun: Bool { true }
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

  @Parameter(title: "图片", description: "选择一张静态图片。", supportedContentTypes: [.image])
  var image: IntentFile
  @Parameter(title: "添加到", default: .current) var destination: ShelfIntentDestination
  @Parameter(title: "暂存架名称") var name: String?

  static var parameterSummary: some ParameterSummary {
    When(\.$destination, .equalTo, ShelfIntentDestination.named) {
      Summary("将 \(\.$image) 添加到\(\.$destination)「\(\.$name)」")
    } otherwise: {
      Summary("将 \(\.$image) 添加到\(\.$destination)")
    }
  }

  func perform() async throws -> some IntentResult {
    let target = try destination.resolve($name)
    try await ShelfIntentBridge.run(.loadImage(target) { [image] in
      try await ShelfIntentInput.image(image)
    })
    return .result()
  }
}

struct AddShelfFilesIntent: AppIntent {
  static var title: LocalizedStringResource { "添加文件临时副本到暂存架" }
  static var description: IntentDescription? {
    IntentDescription("仅暂存文件副本，退出七巧前请导出。一次最多 32 个文件，合计不超过 64 MiB，不支持文件夹。")
  }
  static var openAppWhenRun: Bool { true }
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

  @Parameter(title: "文件", supportedContentTypes: [.data]) var files: [IntentFile]
  @Parameter(title: "添加到", default: .current) var destination: ShelfIntentDestination
  @Parameter(title: "暂存架名称") var name: String?

  static var parameterSummary: some ParameterSummary {
    When(\.$destination, .equalTo, ShelfIntentDestination.named) {
      Summary("将 \(\.$files) 的临时副本添加到\(\.$destination)「\(\.$name)」")
    } otherwise: {
      Summary("将 \(\.$files) 的临时副本添加到\(\.$destination)")
    }
  }

  func perform() async throws -> some IntentResult {
    let target = try destination.resolve($name)
    try await ShelfIntentBridge.run(.loadFiles(target) { [files] in
      try await ShelfIntentInput.files(files)
    })
    return .result()
  }
}

enum ShelfIntentInput {
  private enum Failure: LocalizedError {
    case unreadable, imageLimit, fileLimit, invalidName

    var errorDescription: String? {
      switch self {
      case .unreadable: "无法完整读取，请选择普通文件，不支持文件夹和符号链接。"
      case .imageLimit: "原图不能超过 128 MiB，请缩小后再试。"
      case .fileLimit: "请选取 1 至 32 个文件，合计不超过 64 MiB。"
      case .invalidName: "文件名无效，请重命名后再试。"
      }
    }
  }

  @concurrent static func image(_ input: IntentFile) async throws -> Data {
    let bytes = try read(input, remaining: ShelfContent.imageInputLimit, limit: .imageLimit)
    guard !bytes.isEmpty else { throw Failure.unreadable }
    return bytes
  }

  @concurrent static func files(_ inputs: [IntentFile]) async throws -> [ShelfIntentFile] {
    guard (1...32).contains(inputs.count) else { throw Failure.fileLimit }
    var remaining = 64 * 1024 * 1024
    // Reserve all known sizes before materializing a single byte. A later file cannot
    // grow into the budget reserved for other members of this batch.
    let sizes: [Int] = try inputs.map { input in
      try Task.checkCancellation()
      let name = input.filename
      guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
        !name.utf8.contains(0)
      else { throw Failure.invalidName }
      guard input.type?.conforms(to: .directory) != true else { throw Failure.unreadable }
      guard let url = input.fileURL else { return 0 }
      let size = try access(url) { path in
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0
        else { throw Failure.unreadable }
        return Int(info.st_size)
      }
      guard size <= remaining else { throw Failure.fileLimit }
      remaining -= size
      return size
    }
    var files: [ShelfIntentFile] = []
    for (input, size) in zip(inputs, sizes) {
      remaining += size
      let data = try read(input, remaining: remaining, limit: .fileLimit)
      remaining -= data.count
      files.append(ShelfIntentFile(name: input.filename, data: data))
    }
    return files
  }

  // IntentFile.data may read the entire input lazily. Use a bounded read for
  // URL-backed inputs and never hand the source path to the shelf.
  private static func read(_ input: IntentFile, remaining: Int, limit: Failure) throws -> Data {
    try Task.checkCancellation()
    guard let url = input.fileURL else {
      let bytes = input.data
      guard bytes.count <= remaining else { throw limit }
      return bytes
    }
    return try access(url) { path in
      let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
      guard fd >= 0 else { throw Failure.unreadable }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? handle.close() }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0
      else { throw Failure.unreadable }
      guard info.st_size <= remaining else { throw limit }
      try Task.checkCancellation()
      let bytes = try handle.read(upToCount: Int(info.st_size) + 1) ?? Data()
      guard bytes.count == info.st_size else { throw Failure.unreadable }
      return bytes
    }
  }

  private static func access<T>(_ url: URL, _ body: (UnsafePointer<CChar>) throws -> T) throws -> T
  {
    guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost",
      !url.path.utf8.contains(0)
    else { throw Failure.unreadable }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return try url.withUnsafeFileSystemRepresentation { path in
      guard let path else { throw Failure.unreadable }
      return try body(path)
    }
  }
}
