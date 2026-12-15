import AppKit
import Darwin
import Testing

@testable import Qiqiao

@MainActor struct ClipMCPFlowTests {
  private func wait(for flow: ClipMCP) async throws -> ClipMCP.Request {
    let deadline = ContinuousClock.now + .seconds(5)
    while flow.request == nil || !flow.connected {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(10))
    }
    return try #require(flow.request)
  }

  private func read(_ fd: Int32) async throws -> String {
    let deadline = ContinuousClock.now + .seconds(5)
    var bytes = Data()
    while bytes.count < 8192 {
      var b: UInt8 = 0
      let count = recv(fd, &b, 1, MSG_DONTWAIT)
      if count == 0 || (count == 1 && b == 10) { return String(decoding: bytes, as: UTF8.self) }
      if count == 1 {
        bytes.append(b)
        continue
      }
      try #require(errno == EAGAIN && ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(10))
    }
    throw CocoaError(.fileReadCorruptFile)
  }

  @Test func clipMCPApprovalIsBoundToRequestAndHistory() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let model = Model(clipDefaults: defaults, menuDefaults: defaults)
    let flow = model.clipMCP
    func clip(_ text: String) -> Clip {
      Clip(
        parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]],
        title: "隐藏标题", source: "测试来源", size: text.utf8.count)
    }
    let a = clip("允许搜索")
    let b = clip("不可搜索")
    model.history = History(entries: [a, b])
    flow.open(model)
    flow.start(model, ids: [], directory: directory)
    #expect(!flow.listening)
    flow.start(model, ids: [a.id], directory: directory)
    defer { flow.stop() }
    try #require(flow.listening)
    let fd = try ClipMCPChannel.connect(directory: directory)
    defer { Darwin.close(fd) }
    func send(_ message: String) throws {
      let frame = message + "\n"
      let count = frame.withCString { Darwin.write(fd, $0, frame.utf8.count) }
      try #require(count == frame.utf8.count)
    }
    try send(
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#
    )
    try send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    let hello = try await read(fd)
    #expect(hello.contains("2025-11-25"))
    func query(_ id: Int) throws {
      try send(
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"qiqiao_search","arguments":{"query":"搜索"}}}"#
      )
    }
    try query(2)
    let first = try await wait(for: flow)
    #expect(first.texts == ["允许搜索"])
    flow.answer(UUID(), allow: true)
    #expect(flow.request?.id == first.id)
    flow.leave()
    let denied = try await read(fd)
    #expect(denied.contains("isError") && !denied.contains("搜索"))
    flow.open(model)
    try query(3)
    let second = try await wait(for: flow)
    flow.answer(first.id, allow: true)
    #expect(flow.request?.id == second.id)
    flow.answer(second.id, allow: true)
    let approved = try await read(fd)
    #expect(approved.contains("允许搜索") && !approved.contains("不可搜索"))
    #expect(!approved.contains("隐藏标题") && !approved.contains("测试来源"))
    try query(4)
    let stale = try await wait(for: flow)
    model.history.entries = [b]
    flow.answer(stale.id, allow: true)
    #expect(flow.request == nil && !flow.connected && !flow.listening)
    let after = try await read(fd)
    #expect(after.isEmpty)
    #expect(throws: (any Error).self) { try ClipMCPChannel.connect(directory: directory) }
  }
}
