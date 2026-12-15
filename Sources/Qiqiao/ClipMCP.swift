import AppKit
import Observation
import Synchronization

// Only the protocol worker waits. The main actor can always deny or disconnect.
private final class ClipDecision: Sendable {
  private let signal = DispatchSemaphore(value: 0)
  private let approved = Mutex<[String]?>(nil)
  func finish(_ texts: [String]?) {
    approved.withLock { $0 = texts }
    signal.signal()
  }
  func wait() -> [String]? {
    guard signal.wait(timeout: .now() + 60) == .success else { return nil }
    return approved.withLock { $0 }
  }
}

@MainActor @Observable final class ClipMCP {
  struct Request: Identifiable {
    let id = UUID()
    let query: String
    let texts: [String]
    fileprivate let limit: Int
    fileprivate let created = ContinuousClock.now
  }
  var active = false
  private(set) var listening = false
  private(set) var connected = false
  private(set) var message = ""
  private(set) var request: Request?
  @ObservationIgnored private var server: ClipMCPServer?
  @ObservationIgnored private var decision: ClipDecision?
  @ObservationIgnored private var scope: ClipReadScope?
  @ObservationIgnored private var expiry: Task<Void, Never>?
  @ObservationIgnored private var timeout: Task<Void, Never>?
  @ObservationIgnored private weak var owner: Model?
  @ObservationIgnored private var deadline = ContinuousClock.now
  @ObservationIgnored var onRequest: () -> Void = {}
  var command: String {
    let path = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
    return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "' --mcp-stdio"
  }
  func open(_ model: Model) {
    owner = model
    active = true
  }
  func copyCommand() {
    guard let version = Clip.writePlain(command, to: .general) else {
      message = "复制失败，请重试"
      return
    }
    owner?.markCopy(version: version)
    message = "已复制命令，参数为 --mcp-stdio"
  }
  func leave() {
    if let request { answer(request.id, allow: false) }
    active = false
  }
  func start(_ model: Model, ids: Set<UUID>) {
    start(model, ids: ids, directory: FileManager.default.temporaryDirectory)
  }
  func start(_ model: Model, ids: Set<UUID>, directory: URL) {
    guard active, server == nil else { return }
    guard !model.exclusions.invalid, !model.historyStorage.locked, !model.historyStorage.restoring
    else {
      message = "请先检查忽略列表和历史保存状态"
      return
    }
    guard let selected = try? ClipReadScope(history: model.history, ids: ids) else {
      message = "请重新选择 1 至 50 条有效纯文本"
      return
    }
    guard let session = try? ClipMCPServer(directory: directory) else {
      message = "无法开启本机连接，请检查是否已有连接"
      return
    }
    owner = model
    server = session
    scope = selected
    listening = true
    deadline = .now.advanced(by: .seconds(600))
    message = "等待一个本机客户端，10 分钟后自动断开"
    expiry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(600)) } catch { return }
      self?.stop()
    }
    let flow = self
    DispatchQueue.global(qos: .userInitiated).async {
      defer {
        Task { @MainActor in
          if flow.server === session { flow.stop() }
        }
      }
      try? session.run {
        Task { @MainActor in
          guard flow.server === session else { return }
          flow.connected = true
          flow.listening = false
          flow.message = "已连接，读取前会逐次询问"
        }
      } query: { text, limit in
        let reply = ClipDecision()
        Task { @MainActor in
          guard flow.server === session, flow.decision == nil, flow.deadline > .now,
            let texts = flow.scope?.search(text, limit: limit)
          else {
            reply.finish(nil)
            return
          }
          let next = Request(query: text, texts: texts, limit: limit)
          flow.decision = reply
          flow.request = next
          flow.timeout = Task {
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            flow.answer(next.id, allow: false)
          }
          flow.onRequest()
        }
        return reply.wait()
      }
    }
  }
  func answer(_ id: UUID, allow: Bool) {
    guard let current = request, current.id == id else { return }
    timeout?.cancel()
    timeout = nil
    let accepted =
      allow && active && connected && deadline > .now
      && current.created.duration(to: .now) < .seconds(45)
      && scope?.search(current.query, limit: current.limit) == current.texts
    request = nil
    decision?.finish(accepted ? current.texts : nil)
    decision = nil
    message = accepted ? "已允许本次读取 \(current.texts.count) 条" : "已拒绝本次读取"
  }
  func stop() {
    server?.stop()
    server = nil
    expiry?.cancel()
    expiry = nil
    timeout?.cancel()
    timeout = nil
    decision?.finish(nil)
    decision = nil
    request = nil
    scope = nil
    connected = false
    listening = false
    message = "已断开。对方已收到的内容无法收回。"
  }
  func invalidate() {
    guard server != nil else { return }
    stop()
    message = "历史或授权状态有变化，已断开，请重新选择"
  }
  #if PREVIEW_FIXTURES
    func sample(_ model: Model, reviewing: Bool) {
      open(model)
      if reviewing {
        connected = true
        request = Request(query: "七巧", texts: ["七巧使用说明"], limit: 5)
      }
    }
    nonisolated static func study() throws {
      guard Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe", AppEnvironment.sandboxed
      else { throw CocoaError(.fileReadNoPermission) }
      let server = try ClipMCPServer(directory: FileManager.default.temporaryDirectory)
      func item(_ text: String) -> Clip {
        Clip(
          parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]],
          title: text, source: "样本", size: text.utf8.count)
      }
      let allowed = item("七巧样本")
      let scope = try ClipReadScope(
        history: History(entries: [allowed, item("未授权")]), ids: [allowed.id])
      FileHandle.standardOutput.write(Data("MCP_READY\n".utf8))
      try server.run(connected: {}) { query, limit in
        query == "拒绝" ? nil : scope.search(query, limit: limit)
      }
      FileHandle.standardOutput.write(Data("MCP_CLOSED\n".utf8))
    }
  #endif
}
