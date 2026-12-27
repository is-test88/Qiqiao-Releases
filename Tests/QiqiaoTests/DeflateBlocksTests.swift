import Foundation
import Testing
import zlib

@testable import Qiqiao

@Test func deflateBlocksRejectReentryAndWritesAfterFinish() throws {
  // Level 0 forces several full blocks and a non-empty final block.
  let input = Data((0..<171_351).map { UInt8(truncatingIfNeeded: $0) })
  var compressed = Data()
  var attempts = 0
  weak var active: DeflateBlocks?
  let writer = try DeflateBlocks(level: 0) { block in
    if let active {
      attempts += 1
      #expect(throws: CocoaError.self) { try active.append(Data()) }
      #expect(throws: CocoaError.self) { try active.finish() }
    }
    compressed.append(block)
  }
  active = writer
  try writer.append(input.prefix(56))
  try writer.append(input.dropFirst(56))
  try writer.finish()
  #expect(attempts > 2)
  #expect(throws: CocoaError.self) { try writer.append(Data()) }
  #expect(throws: CocoaError.self) { try writer.finish() }

  var output = Data(count: input.count)
  var n = uLong(output.count), length = uLong(compressed.count)
  let status = output.withUnsafeMutableBytes { dest in
    compressed.withUnsafeBytes { bytes in
      uncompress2(dest.bindMemory(to: UInt8.self).baseAddress, &n, bytes.bindMemory(to: UInt8.self).baseAddress, &length)
    }
  }
  #expect(status == Z_OK)
  #expect(length == compressed.count && n == input.count)
  #expect(output == input)
}

@Test func deflateBlocksAbortOnSinkFailureOrCancellation() async throws {
  let failed = try DeflateBlocks(level: 0) { _ in throw CocoaError(.fileWriteOutOfSpace) }
  #expect(throws: CocoaError(.fileWriteOutOfSpace)) { try failed.append(Data(count: 131_073)) }
  #expect(throws: CocoaError.self) { try failed.append(Data([1])) }
  #expect(throws: CocoaError.self) { try failed.finish() }
  let task = Task {
    var writes = 0
    let cancelled = try DeflateBlocks(level: 0) { _ in
      writes += 1
      withUnsafeCurrentTask { $0?.cancel() }
    }
    #expect(throws: CancellationError.self) { try cancelled.append(Data(count: 196_608)) }
    #expect(throws: CocoaError.self) { try cancelled.finish() }
    #expect(writes == 1)
  }
  try await task.value
}
