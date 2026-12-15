import Darwin
import Foundation
import Testing

@testable import Qiqiao

struct ClipMCPChannelTests {
  private func isolated(_ body: (URL) throws -> Void) throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(
      "qq" + UUID().uuidString.prefix(8), isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    try body(root)
  }

  private func checkSocket(_ fd: Int32) throws {
    var enabled: Int32 = 0
    var size = socklen_t(MemoryLayout<Int32>.size)
    try #require(getsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, &size) == 0)
    #expect(enabled == 1)
    #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC != 0)
    #expect(fcntl(fd, F_GETFL) & O_NONBLOCK == 0)
  }

  private func connectPair(_ root: URL) throws {
    let listener = try ClipMCPChannel(directory: root)
    defer { listener.close() }
    #expect(throws: ClipMCPChannel.Failure.busy) { try ClipMCPChannel(directory: root) }
    let client = try ClipMCPChannel.connect(directory: root)
    defer { Darwin.close(client) }
    let peer = try listener.acceptPeer()
    defer { Darwin.close(peer) }
    listener.close()
    listener.close()
    #expect(throws: ClipMCPChannel.Failure.closed) { try listener.acceptPeer() }
    #expect(throws: (any Error).self) { try ClipMCPChannel.connect(directory: root) }
    try checkSocket(client)
    try checkSocket(peer)
    for (from, to) in [(peer, client), (client, peer)] {
      var byte: UInt8 = 48
      try #require(Darwin.write(from, &byte, 1) == 1)
      var event = pollfd(fd: to, events: Int16(POLLIN), revents: 0)
      try #require(poll(&event, 1, 2000) == 1)
      var received: UInt8 = 0
      try #require(Darwin.read(to, &received, 1) == 1)
      #expect(byte == received)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
  }

  @Test func exclusiveListenerLeavesAcceptedDescriptorsToCallerAndRestarts() throws {
    try isolated { root in
      try connectPair(root)
      try connectPair(root)
    }
  }

  @Test func longDirectoryUsesSeparateLocalSocket() throws {
    try isolated { root in
      let long = root.appendingPathComponent(String(repeating: "临时目录", count: 12), isDirectory: true)
      try FileManager.default.createDirectory(at: long, withIntermediateDirectories: false)
      let original = try ClipMCPChannel(directory: root)
      defer { original.close() }
      try connectPair(long)
    }
  }

  @Test func closingWhileAcceptingWakesWaiterAndProtectsReusedName() throws {
    try isolated { root in
      let listener = try ClipMCPChannel(directory: root)
      defer { listener.close() }
      let started = DispatchSemaphore(value: 0)
      let done = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        defer { done.signal() }
        started.signal()
        do {
          let unexpected = try listener.acceptPeer()
          Darwin.close(unexpected)
          Issue.record("停止后不应接收新连接")
        } catch ClipMCPChannel.Failure.closed {}
        catch { Issue.record("监听结束时返回了意外错误") }
      }
      try #require(started.wait(timeout: .now() + 2) == .success)
      DispatchQueue.concurrentPerform(iterations: 4) { _ in listener.close() }
      try #require(done.wait(timeout: .now() + 2) == .success)
      try connectPair(root)
    }
  }

  @Test func rejectsLinksAndPreservesReplacedSocketPath() throws {
    try isolated { root in
      let fm = FileManager.default
      let link = root.appendingPathComponent("redirect", isDirectory: false)
      try fm.createSymbolicLink(at: link, withDestinationURL: root)
      #expect(throws: (any Error).self) { try ClipMCPChannel(directory: link) }
      #expect(throws: (any Error).self) { try ClipMCPChannel.connect(directory: link) }
      try fm.removeItem(at: link)
      let marker = root.appendingPathComponent("marker")
      let data = Data("preserve".utf8)
      try data.write(to: marker)
      let listener = try ClipMCPChannel(directory: root)
      defer { listener.close() }
      let entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      let socket = try #require(entries.first { url in
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK
      })
      try fm.removeItem(at: socket)
      try fm.createSymbolicLink(at: socket, withDestinationURL: marker)
      #expect(throws: (any Error).self) { try ClipMCPChannel.connect(directory: root) }
      listener.close()
      #expect(throws: (any Error).self) { try ClipMCPChannel(directory: root) }
      #expect(try fm.destinationOfSymbolicLink(atPath: socket.path) == marker.path)
      #expect(try Data(contentsOf: marker) == data)
    }
  }
}
