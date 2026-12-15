import Darwin
import Foundation

enum ClipMCPStream {
  private static let frameLimit = 65_536
  private static let block = 8192
  private static let reading = Int16(POLLIN)
  private static let writing = Int16(POLLOUT)
  private static let closed = Int16(POLLHUP | POLLERR | POLLNVAL)

  private static func failure() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }

  // Never alter the process-wide signal handler. All descriptors are borrowed.
  private static func withSafeWrites(_ fd: Int32, _ body: () throws -> Void) throws {
    let previous = fcntl(fd, F_GETNOSIGPIPE)
    guard previous >= 0 else { throw failure() }
    if previous == 0 {
      guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { throw failure() }
    }
    defer { if previous == 0 { _ = fcntl(fd, F_SETNOSIGPIPE, 0) } }
    try body()
  }

  // nil means retry after readiness. Empty data means end of input.
  private static func receive(_ fd: Int32) throws -> Data? {
    var data = Data(count: block)
    let count = data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
      Darwin.read(fd, buffer.baseAddress, buffer.count)
    }
    if count < 0 {
      if errno == EINTR || errno == EAGAIN { return nil }
      throw failure()
    }
    data.count = count
    return data
  }

  private static func send(_ fd: Int32, _ data: inout Data) throws {
    let count = data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
      Darwin.write(fd, buffer.baseAddress, buffer.count)
    }
    if count < 0 {
      if errno == EINTR || errno == EAGAIN { return }
      throw failure()
    }
    guard count > 0 else { throw POSIXError(.EPIPE) }
    data.removeFirst(count)
  }

  private static func wait(_ fd: Int32, _ events: Int16) throws {
    var item = pollfd(fd: fd, events: events, revents: 0)
    while Darwin.poll(&item, 1, -1) < 0 {
      if errno != EINTR { throw failure() }
    }
  }

  static func serve(
    input: Int32, output: Int32, query: @Sendable (String, Int) -> [String]?
  ) throws {
    try withSafeWrites(output) {
      var session = ClipMCPProtocol()
      var line = Data()
      while true {
        try wait(input, reading)
        guard let bytes = try receive(input) else { continue }
        if bytes.isEmpty { return }
        for byte in bytes {
          if byte == 10 {
            if var reply = session.handle(line, query: query) {
              reply.append(10)
              while !reply.isEmpty {
                try wait(output, writing)
                try send(output, &reply)
              }
            }
            line.removeAll(keepingCapacity: true)
          } else if line.count <= frameLimit {
            // One excess byte signals the protocol's "request too long" error.
            // Discard all further bytes until LF, never parsing a suffix.
            line.append(byte)
          }
        }
      }
    }
  }

  static func relay(input: Int32, output: Int32, peer: Int32) throws {
    var original: [Int32: Int32] = [:]
    defer { for (fd, flags) in original { _ = fcntl(fd, F_SETFL, flags) } }
    for fd in [input, output, peer] {
      let flags = fcntl(fd, F_GETFL)
      guard flags >= 0 else { throw failure() }
      if flags & O_NONBLOCK == 0 {
        guard fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw failure() }
        original[fd] = flags
      }
    }
    try withSafeWrites(output) {
      try withSafeWrites(peer) { try pump(input: input, output: output, peer: peer) }
    }
  }

  // One block per direction bounds memory. Each direction has its own write
  // deadline so traffic in the other direction cannot hide a stalled reader.
  private struct Pending {
    var data = Data()
    private var deadline: ContinuousClock.Instant?
    var empty: Bool { data.isEmpty }

    mutating func read(_ fd: Int32) throws -> Bool {
      guard let bytes = try receive(fd) else { return true }
      data = bytes
      deadline = .now + .seconds(5)
      return !empty
    }

    mutating func write(_ fd: Int32) throws {
      let before = data.count
      try send(fd, &data)
      if data.count < before { deadline = .now + .seconds(5) }
    }

    var stalled: Bool { !empty && deadline.map { $0 <= .now } == true }
  }

  private static func pump(input: Int32, output: Int32, peer: Int32) throws {
    var requests = Pending()
    var replies = Pending()
    var eof: ContinuousClock.Instant?
    while true {
      if requests.stalled || replies.stalled { throw POSIXError(.ETIMEDOUT) }
      if let eof, eof <= .now { return }
      let canRead = requests.empty && eof == nil
      let peerEvents = (replies.empty ? reading : 0) | (requests.empty ? 0 : writing)
      var pollSet = [
        pollfd(fd: canRead ? input : -1, events: reading, revents: 0),
        pollfd(fd: output, events: replies.empty ? 0 : writing, revents: 0),
        pollfd(fd: peerEvents == 0 ? -1 : peer, events: peerEvents, revents: 0),
      ]
      let result = Darwin.poll(&pollSet, 3, 250)
      if result < 0 {
        if errno == EINTR { continue }
        throw failure()
      }
      if result == 0 { continue }
      let outEvents = pollSet[1].revents
      let socketEvents = pollSet[2].revents
      if outEvents & closed != 0 { return }
      if outEvents & writing != 0 { try replies.write(output) }
      if replies.empty && socketEvents & (reading | closed) != 0 {
        guard try replies.read(peer) else { return }
      }
      if socketEvents & writing != 0 {
        try requests.write(peer)
      } else if socketEvents & closed != 0 && !requests.empty {
        // The peer may have sent its last reply and already closed its reader.
        requests = Pending()
      }
      if pollSet[0].revents & (reading | closed) != 0 {
        if try !requests.read(input) {
          // Allow an answer to the final request even when stdin is a pipe
          // whose writer exits immediately after sending it.
          _ = shutdown(peer, SHUT_WR)
          eof = .now + .seconds(5)
        }
      }
    }
  }
}
