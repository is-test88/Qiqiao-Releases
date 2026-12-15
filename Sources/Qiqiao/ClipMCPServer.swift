import Darwin
import Foundation
import Synchronization

/// One explicitly opened session. Closing the listener never schedules another accept.
final class ClipMCPServer: Sendable {
  private enum Phase: Sendable {
    case ready, accepting, serving(Int32), stopped
  }

  private let channel: ClipMCPChannel
  private let phase = Mutex(Phase.ready)

  init(directory: URL) throws {
    channel = try ClipMCPChannel(directory: directory)
  }

  deinit { stop() }

  func run(connected: @Sendable () -> Void, query: @Sendable (String, Int) -> [String]?) throws {
    try phase.withLock { state in
      guard case .ready = state else { throw CancellationError() }
      state = .accepting
    }
    defer { stop() }

    let peer = try channel.acceptPeer()
    // The worker is the sole owner of close(). Retire the descriptor under the
    // shutdown lock first, so even a late stop cannot act on a recycled number.
    defer {
      phase.withLock { $0 = .stopped }
      Darwin.close(peer)
    }
    channel.close()
    try phase.withLock { state in
      guard case .accepting = state else { throw CancellationError() }
      state = .serving(peer)
    }
    connected()
    try ClipMCPStream.serve(input: peer, output: peer) { text, limit in
      guard self.active else { return nil }
      let result = query(text, limit)
      return self.active ? result : nil
    }
  }

  private var active: Bool {
    phase.withLock { state in
      if case .serving = state { return true }
      return false
    }
  }

  func stop() {
    phase.withLock { state in
      if case .serving(let peer) = state {
        Darwin.shutdown(peer, SHUT_RDWR)
      }
      state = .stopped
    }
    channel.close()
  }

  static func relay(directory: URL) throws {
    let peer = try ClipMCPChannel.connect(directory: directory)
    defer { Darwin.close(peer) }
    try ClipMCPStream.relay(input: STDIN_FILENO, output: STDOUT_FILENO, peer: peer)
  }
}
