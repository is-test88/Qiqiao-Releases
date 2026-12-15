import Darwin
import Foundation
import Testing

@testable import Qiqiao

struct ClipMCPServerTests {
  private func isolated(_ body: (URL, ClipMCPServer) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("qq" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let server = try ClipMCPServer(directory: directory)
    defer { server.stop() }
    try body(directory, server)
  }

  private func expectClosed(_ directory: URL, _ server: ClipMCPServer) {
    #expect(throws: (any Error).self) {
      let fd = try ClipMCPChannel.connect(directory: directory)
      Darwin.close(fd)
    }
    #expect(throws: CancellationError.self) {
      try server.run(connected: {}, query: { _, _ in nil })
    }
  }

  @Test func stopBeforeRunAndWhileWaitingForConnection() throws {
    try isolated { directory, server in
      server.stop()
      server.stop()
      expectClosed(directory, server)
    }
    try isolated { directory, server in
      let started = DispatchSemaphore(value: 0)
      let done = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        defer { done.signal() }
        started.signal()
        try? server.run(connected: { Issue.record("未连接时不应回调") }, query: { _, _ in nil })
      }
      try #require(started.wait(timeout: .now() + 3) == .success)
      DispatchQueue.concurrentPerform(iterations: 8) { _ in server.stop() }
      try #require(done.wait(timeout: .now() + 3) == .success)
      expectClosed(directory, server)
    }
  }

  @Test func stopsAnIdlePeerAndRejectsSecondRun() throws {
    try isolated { directory, server in
      let connected = DispatchSemaphore(value: 0)
      let done = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        defer { done.signal() }
        try? server.run(connected: { connected.signal() }, query: { _, _ in nil })
      }
      let fd = try ClipMCPChannel.connect(directory: directory)
      defer { Darwin.close(fd) }
      try #require(connected.wait(timeout: .now() + 3) == .success)
      expectClosed(directory, server)
      #expect(done.wait(timeout: .now()) == .timedOut)
      DispatchQueue.concurrentPerform(iterations: 8) { _ in server.stop() }
      try #require(done.wait(timeout: .now() + 3) == .success)
      expectClosed(directory, server)
    }
  }

  private func sendRequest(_ fd: Int32) throws {
    let message = """
      {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"Fixture","version":"1"}}}
      {"jsonrpc":"2.0","method":"notifications/initialized"}
      {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"qiqiao_search","arguments":{"query":"demo","limit":3}}}
      """ + "\n"
    try #require(fcntl(fd, F_SETNOSIGPIPE, 1) == 0)
    let sent = message.withCString { Darwin.write(fd, $0, message.utf8.count) }
    try #require(sent == message.utf8.count)
  }

  @Test func revokeDuringQueryDropsPendingResponse() throws {
    try isolated { directory, server in
      let invoked = DispatchSemaphore(value: 0)
      let done = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        defer { done.signal() }
        try? server.run(connected: {}) { _, _ in
          server.stop()
          invoked.signal()
          return ["sensitive-fixture"]
        }
      }
      let fd = try ClipMCPChannel.connect(directory: directory)
      defer { Darwin.close(fd) }
      try sendRequest(fd)
      try #require(invoked.wait(timeout: .now() + 3) == .success)
      try #require(done.wait(timeout: .now() + 3) == .success)
      var replies = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = buffer.withUnsafeMutableBytes {
          Darwin.recv(fd, $0.baseAddress, $0.count, MSG_DONTWAIT)
        }
        if count <= 0 { break }
        replies.append(contentsOf: buffer.prefix(count))
      }
      #expect(!String(decoding: replies, as: UTF8.self).contains("sensitive-fixture"))
      expectClosed(directory, server)
    }
  }

  @Test func servesOneConversationAndFinishesAtEOF() throws {
    try isolated { directory, server in
      let done = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        defer { done.signal() }
        do {
          try server.run(connected: {}) { query, limit in
            query == "demo" && limit == 3 ? ["test-result"] : nil
          }
        } catch {
          Issue.record("合成会话应正常退出")
        }
      }
      let fd = try ClipMCPChannel.connect(directory: directory)
      defer { Darwin.close(fd) }
      try sendRequest(fd)
      var replies = Data()
      for _ in 0..<16 {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        try #require(Darwin.poll(&descriptor, 1, 3000) == 1)
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        try #require(count > 0)
        replies.append(contentsOf: buffer.prefix(count))
        if replies.count(where: { $0 == 10 }) >= 2 { break }
      }
      #expect(replies.count(where: { $0 == 10 }) == 2)
      #expect(String(decoding: replies, as: UTF8.self).contains("test-result"))
      try #require(Darwin.shutdown(fd, SHUT_WR) == 0)
      try #require(done.wait(timeout: .now() + 3) == .success)
      expectClosed(directory, server)
    }
  }
}
