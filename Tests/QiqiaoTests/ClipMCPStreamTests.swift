import Darwin
import Foundation
import Synchronization
import Testing

@testable import Qiqiao

struct ClipMCPStreamTests {
  private final class Calls: Sendable {
    let entries = Mutex<[String]>([])
  }

  private let ping = #"{"jsonrpc":"2.0","method":"ping","id":7}"#

  private func run(
    _ chunks: [Data], query: @escaping @Sendable (String, Int) -> [String]? = { _, _ in nil }
  ) throws -> [[String: Any]] {
    let input = Pipe()
    let output = Pipe()
    let reader = input.fileHandleForReading
    let writer = output.fileHandleForWriting
    let finished = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      defer {
        try? writer.close()
        finished.signal()
      }
      do {
        try ClipMCPStream.serve(input: reader.fileDescriptor, output: writer.fileDescriptor, query: query)
      } catch { Issue.record("管道会话未正常结束") }
    }
    for chunk in chunks { try input.fileHandleForWriting.write(contentsOf: chunk) }
    try input.fileHandleForWriting.close()
    try #require(finished.wait(timeout: .now() + 3) == .success)
    let data = try output.fileHandleForReading.readToEnd() ?? Data()
    #expect(data.isEmpty || data.last == 10)
    let lines = data.split(separator: 10)
    #expect(lines.count == data.count(where: { $0 == 10 }))
    return try lines.map { line in
      try #require(try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
    }
  }

  @Test func splitFramesNotificationsAndIncompleteEOF() throws {
    let start = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#
    let ready = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
    let call = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"qiqiao_search","arguments":{"query":"测试","limit":2}}}"#
    let bytes = Data(([start, ready, call, ping, call].joined(separator: "\n")).utf8)
    let calls = Calls()
    let rows = try run(bytes.map { Data([$0]) }) { text, limit in
      calls.entries.withLock { $0.append(text + String(limit)) }
      return ["第一行\n第二行"]
    }
    let observed = calls.entries.withLock { $0 }
    #expect(observed == ["测试2"])
    #expect(rows.compactMap { $0["id"] as? Int } == [1, 2, 7])
  }

  @Test func exactLimitAndOversizeResynchronizeAtNextLF() throws {
    var bytes = Data(repeating: 32, count: 65_536 - ping.utf8.count)
    bytes.append(contentsOf: (ping + "\n").utf8)
    bytes.append(Data(repeating: 32, count: 256 * 1024))
    bytes.append(contentsOf: (ping + "\n" + ping + "\n").utf8)
    let rows = try run([bytes])
    try #require(rows.count == 3)
    #expect(rows[0]["id"] as? Int == 7)
    #expect((rows[1]["error"] as? [String: Any])?["code"] as? Int == -32600)
    #expect(rows[2]["id"] as? Int == 7)
  }

  @Test func brokenResponsePipeDoesNotTerminateProcessOrOwnDescriptors() throws {
    let input = Pipe()
    let output = Pipe()
    let reader = input.fileHandleForReading.fileDescriptor
    let writer = output.fileHandleForWriting.fileDescriptor
    let original = fcntl(writer, F_GETNOSIGPIPE)
    try input.fileHandleForWriting.write(contentsOf: Data((ping + "\n").utf8))
    try input.fileHandleForWriting.close()
    try output.fileHandleForReading.close()
    #expect(throws: POSIXError.self) {
      try ClipMCPStream.serve(input: reader, output: writer) { _, _ in nil }
    }
    #expect(fcntl(writer, F_GETNOSIGPIPE) == original)
    #expect(fcntl(reader, F_GETFL) >= 0)
    withExtendedLifetime((input, output)) {}
  }

  @Test func relayTransfersRawBytesInBothDirectionsAndRestoresFlags() throws {
    var sockets = [Int32](repeating: -1, count: 2)
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
    let peer = sockets[0]
    // Match ClipMCPChannel. Darwin rejects clearing SO_NOSIGPIPE after the peer closes.
    var one: Int32 = 1
    try #require(setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0)
    let remote = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
    defer { Darwin.close(peer) }
    let input = Pipe()
    let output = Pipe()
    let reader = input.fileHandleForReading.fileDescriptor
    let writer = output.fileHandleForWriting.fileDescriptor
    let fds = [reader, writer, peer]
    // Darwin also marks descriptors after a write. Compare both settings the relay owns.
    let flags = fds.map { fcntl($0, F_GETFL) & O_NONBLOCK }
    let signals = fds.map { fcntl($0, F_GETNOSIGPIPE) }
    let request = Data([1, 0, 10, 254, 255])
    let answer = Data([0, 255, 9, 0, 10])
    try input.fileHandleForWriting.write(contentsOf: request)
    try input.fileHandleForWriting.close()
    let finished = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      defer { finished.signal() }
      do { try ClipMCPStream.relay(input: reader, output: writer, peer: peer) }
      catch { Issue.record("中继未正常结束") }
    }
    var event = pollfd(fd: remote.fileDescriptor, events: Int16(POLLIN), revents: 0)
    let available = Darwin.poll(&event, 1, 3000)
    if available > 0 {
      let received = try remote.read(upToCount: request.count)
      #expect(received == request)
      try remote.write(contentsOf: answer)
    }
    try remote.close()
    try #require(finished.wait(timeout: .now() + 3) == .success)
    #expect(available > 0)
    #expect(fds.map { fcntl($0, F_GETFL) & O_NONBLOCK } == flags)
    #expect(fds.map { fcntl($0, F_GETNOSIGPIPE) } == signals)
    try output.fileHandleForWriting.close()
    let bytes = try output.fileHandleForReading.readToEnd()
    #expect(bytes == answer)
    withExtendedLifetime(input) {}
  }
}
