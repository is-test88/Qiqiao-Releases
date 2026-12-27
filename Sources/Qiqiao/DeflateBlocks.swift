import Foundation
import zlib

/// One zlib stream with bounded output, shared by the PNG and PDF writers.
/// The sink runs synchronously. An error or cancellation invalidates the stream.
final class DeflateBlocks {
  private enum Phase { case ready, writing, closed }
  private var phase = Phase.closed
  private var send: ((Data) throws -> Void)?
  private var block = Data(count: 65_536)
  private var used = 0
  // zlib keeps a pointer back to the exact z_stream used during initialization.
  private let stream: UnsafeMutablePointer<z_stream>

  init(level: Int32 = 4, send: @escaping (Data) throws -> Void) throws {
    try Task.checkCancellation()
    let storage = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    storage.initialize(to: z_stream())
    guard deflateInit_(storage, level, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
      storage.deinitialize(count: 1)
      storage.deallocate()
      throw CocoaError(.fileWriteUnknown)
    }
    stream = storage
    self.send = send
    phase = .ready
  }

  deinit {
    close()
    stream.deinitialize(count: 1)
    stream.deallocate()
  }

  private func close() {
    guard phase != .closed else { return }
    phase = .closed
    deflateEnd(stream)
    block = Data()
    send = nil
  }

  func append(_ data: Data) throws { try write(data, flush: Z_NO_FLUSH) }
  func finish() throws { try write(Data(), flush: Z_FINISH) }

  private func write(_ data: Data, flush: Int32) throws {
    guard phase == .ready, let send else { throw CocoaError(.fileWriteUnknown) }
    phase = .writing
    do {
      try Task.checkCancellation()
      guard let count = uInt(exactly: data.count) else { throw CocoaError(.fileWriteUnknown) }
      if count > 0 || flush == Z_FINISH {
        try data.withUnsafeBytes { source in
          stream.pointee.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: UInt8.self).baseAddress)
          stream.pointee.avail_in = count
          defer { stream.pointee.next_in = nil }
          repeat {
            let result = block.withUnsafeMutableBytes { target in
              stream.pointee.next_out = target.bindMemory(to: UInt8.self).baseAddress! + used
              stream.pointee.avail_out = uInt(target.count - used)
              defer { stream.pointee.next_out = nil }
              return deflate(stream, flush)
            }
            guard result == Z_OK || result == Z_STREAM_END else { throw CocoaError(.fileWriteUnknown) }
            used = block.count - Int(stream.pointee.avail_out)
            if used == block.count || result == Z_STREAM_END && used > 0 {
              try send(block.prefix(used))
              try Task.checkCancellation()
              used = 0
            }
            if result == Z_STREAM_END { return }
          } while stream.pointee.avail_in > 0 || flush == Z_FINISH
        }
      }
      if flush == Z_FINISH { close() } else { phase = .ready }
    } catch {
      close()
      throw error
    }
  }
}
