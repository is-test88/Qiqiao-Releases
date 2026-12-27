import Foundation
import zlib

extension ExportRasterAudit {
  /// Check imported PNGs before asking ImageIO to reconstruct their raster.
  /// A decoder can claim "complete" even when missing rows become clear pixels.
  /// Only freshly encoded output must also conform to the metadata whitelist.
  static func readablePNG(_ input: PNGStripSource.Input) throws -> Bool {
    try auditPNG(input, strict: false, checkStream: true)
  }

  /// Only the editor imports a first frame. Never accept an animation as a
  /// single staged capture, even if ImageIO reports a frame count of one.
  static func readableFirstFrame(_ data: Data, animation: @escaping (PNGFirstFrame) -> Void = { _ in }) throws -> Bool {
    try auditPNG(.bytes(data), strict: false, checkStream: true, animation: animation)
  }

  static func png(_ data: Data, checkStream: Bool = true) -> Bool {
    (try? auditPNG(.bytes(data), strict: true, checkStream: checkStream)) == true
  }

  // Each Adam7 pass has a separate row width and one filter byte per row.
  // Retain only these seven lengths, never a table proportional to height.
  private struct Rows {
    var passes: [(width: Int, count: Int, pixels: Int)] = []
    var pass = 0, next = 0
    let model: UInt8
    let depth: Int
    var palette = 0
    private var previous = [UInt8]()
    private var filter: UInt8 = 0
    private var corner = 0

    init?(_ header: Data, strict: Bool) {
      guard header.count == 13 else { return nil }
      let w = integer(header.prefix(4)), h = integer(header.dropFirst(4).prefix(4))
      depth = Int(header[header.startIndex + 8])
      model = header[header.startIndex + 9]
      let interlace = header[header.startIndex + 12]
      guard w > 0, h > 0, w <= 50_000_000 / h, interlace <= 1,
        header.dropFirst(10).prefix(2).elementsEqual([0,0]),
        !strict || ((model == 2 || model == 6) && interlace == 0)
      else { return nil }
      let channels: Int
      switch model {
      case 0 where [1,2,4,8,16].contains(depth), 3 where [1,2,4,8].contains(depth): channels = 1
      case 2 where depth == 8 || depth == 16: channels = 3
      case 4 where depth == 8 || depth == 16: channels = 2
      case 6 where depth == 8 || depth == 16: channels = 4
      default: return nil
      }
      let grids = interlace == 0 ? [(0,0,1,1)] :
        [(0,0,8,8), (4,0,8,8), (0,4,4,8), (2,0,4,4), (0,2,2,4), (1,0,2,2), (0,1,1,2)]
      for (x, y, dx, dy) in grids where w > x && h > y {
        let pixels = (w - x + dx - 1) / dx, lines = (h - y + dy - 1) / dy
        passes.append((1 + (pixels * channels * depth + 7) / 8, lines, pixels))
      }
    }

    mutating func consume(_ bytes: UnsafeMutableRawBufferPointer, count: Int) -> Bool {
      if model == 3 {
        guard palette > 0 else { return false }
        // A full palette defines every possible index. Smaller palettes must
        // be checked after reversing the filter, even when IDAT splits a row.
        if palette < 1 << depth { return checkIndices(bytes, count: count) }
      }
      while next < count {
        guard pass < passes.count, bytes[next] <= 4 else { return false }
        next += passes[pass].width
        passes[pass].count -= 1
        if passes[pass].count == 0 { pass += 1 }
      }
      next -= count
      return true
    }

    private mutating func checkIndices(_ bytes: UnsafeMutableRawBufferPointer, count: Int) -> Bool {
      let mask = (1 << depth) - 1
      for offset in 0..<count {
        guard pass < passes.count else { return false }
        let layout = passes[pass]
        if next == 0 {
          filter = bytes[offset]
          guard filter <= 4 else { return false }
          if previous.isEmpty { previous = .init(repeating: 0, count: layout.width - 1) }
          corner = 0
        } else {
          let i = next - 1, up = Int(previous[i])
          let left = i == 0 ? 0 : Int(previous[i - 1])
          let packed = bytes[offset] &+ PNGStripSource.predictor(filter, left: left, up: up, corner: corner)
          previous[i] = packed
          corner = up
          // The unused low bits at the end of a packed row aren't pixels.
          let used = min(8, layout.pixels * depth - 8 * i)
          for bit in stride(from: 0, to: used, by: depth) {
            guard (Int(packed) >> (8 - depth - bit)) & mask < palette else { return false }
          }
        }
        next += 1
        if next == layout.width {
          next = 0
          passes[pass].count -= 1
          if passes[pass].count == 0 {
            pass += 1
            previous = [] // Adam7 predictors reset at the start of each pass.
          }
        }
      }
      return true
    }
    var complete: Bool { pass == passes.count && next == 0 }
  }

  // The native editor can produce a system PNG (including high-depth
  // output). Keep its byte identity for a file promise after checking both
  // the metadata whitelist and every pixel. This is not an import API:
  // untrusted files and recovered caches must always be re-encoded.
  static func checkedNativePNG(_ data: Data, isScroll: Bool = false) throws -> Data {
    if let strips = try PNGStripSource(bytes: data, isScroll: isScroll, maximumBytes: 512 << 20) {
      return try strips.validatedCapture(data)
    }
    guard data.count >= 45 else { throw CocoaError(.fileReadCorruptFile) }
    let rgba = data[data.startIndex + 25] == 6
    let width = integer(data.dropFirst(16).prefix(4)), height = integer(data.dropFirst(20).prefix(4))
    let readRows = rgba && width <= 131_072
    var offset = 0
    guard try auditPNG(.bytes(data), strict: true, checkStream: !readRows, firstData: { offset = $0 }),
          offset >= 33 else { throw CocoaError(.fileReadCorruptFile) }
    guard rgba else { return data }
    guard readRows else { return try cleanPNG(data) }
    var hidden = false
    let stride = data[data.startIndex + 24] == 16 ? 8 : 4
    try PNGStripSource.decodeRows(width: width, height: height, bytesPerPixel: stride,
      header: data.prefix(offset), input: .bytes(data), onHiddenColor: { hidden = true }) { _ in }
    return try hidden ? cleanPNG(data) : data
  }

  private static func auditPNG(_ input: PNGStripSource.Input, strict: Bool, checkStream: Bool,
                               animation: ((PNGFirstFrame) -> Void)? = nil,
                               firstData: ((Int) -> Void)? = nil) throws -> Bool {
    let firstFrameOnly = animation != nil
    // zlib retains the address of the z_stream between calls.
    let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    stream.initialize(to: z_stream())
    defer { stream.deinitialize(count: 1); stream.deallocate() }
    if checkStream {
      guard inflateInit_(stream, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return false }
    }
    defer { if checkStream { inflateEnd(stream) } }
    var scratch = Data(count: checkStream ? 65_536 : 0)
    var rows: Rows?, ended = false
    func consume(_ payload: Data) -> Bool {
      guard !ended, let length = uInt(exactly: payload.count) else { return false }
      return payload.withUnsafeBytes { bytes in
        stream.pointee.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress)
        stream.pointee.avail_in = length
        defer { stream.pointee.next_in = nil; stream.pointee.next_out = nil }
        return scratch.withUnsafeMutableBytes { output in
          repeat {
            if Task.isCancelled { return false }
            stream.pointee.next_out = output.bindMemory(to: UInt8.self).baseAddress
            stream.pointee.avail_out = uInt(output.count)
            let result = inflate(stream, Z_NO_FLUSH)
            guard rows?.consume(output, count: output.count - Int(stream.pointee.avail_out)) == true else { return false }
            if result == Z_STREAM_END {
              ended = true
              return stream.pointee.avail_in == 0 && rows?.complete == true
            }
            guard result == Z_OK else { return false }
          } while stream.pointee.avail_in > 0
          return true
        }
      }
    }

    let result = try input.withReader { length, read in
      guard try read(8)?.elementsEqual([137,80,78,71,13,10,26,10]) == true else { return false }
      var remaining = length - 8, hasPixels = false, closedPixels = false
      var seen = Set<String>()
      var canvas = Data(), frameCount = 0, frames = 0, sequence = 0
      var firstIsDefault = false, frameHasData = false
      while remaining >= 12 {
        try Task.checkCancellation()
        guard let head = try read(8), head.count == 8 else { return false }
        let size = integer(head.prefix(4))
        let tag = head.suffix(4), kind = String(decoding: tag, as: UTF8.self)
        guard size <= remaining - 12, size <= Int(Int32.max),
          tag.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }),
          (rows == nil) == (kind == "IHDR"), kind != "IDAT" || !closedPixels
        else { return false }
        if strict {
          guard !hasPixels || kind == "IDAT" || kind == "IEND",
            kind == "IDAT" || seen.insert(kind).inserted else { return false }
        }
        if !hasPixels && kind == "IDAT" { firstData?(length - remaining) }
        if hasPixels && kind != "IDAT" { closedPixels = true }
        let keep = kind == "IHDR" || (strict && kind != "IDAT") || kind == "acTL" || kind == "fcTL"
        if kind == "fdAT" {
          guard firstFrameOnly, size >= 4, hasPixels, frames > (firstIsDefault ? 1 : 0) else { return false }
        }
        guard !keep || size <= 65_536 else { return false }
        var payload = Data()
        var crc = tag.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        var left = size
        while left > 0 {
          try Task.checkCancellation()
          let count = min(left, 65_536)
          guard let part = try read(count), part.count == count else { return false }
          crc = part.withUnsafeBytes { crc32_z(crc, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
          if kind == "IDAT" && checkStream && !consume(part) { return false }
          if kind == "fdAT" {
            var compressed = part
            if left == size {
              guard integer(part.prefix(4)) == sequence else { return false }
              sequence += 1
              compressed = part.dropFirst(4)
            }
            if !compressed.isEmpty {
              frameHasData = true
              if frames == 1 && !consume(compressed) { return false }
            }
          }
          if keep { payload = part }
          left -= count
        }
        guard let sum = try read(4), sum.count == 4, integer(sum) == crc else { return false }
        remaining -= size + 12
        switch kind {
        case "IHDR":
          guard let layout = Rows(payload, strict: strict) else { return false }
          rows = layout
          if firstFrameOnly { canvas = payload }
        case "PLTE":
          guard !strict, !hasPixels, !seen.contains("tRNS"), rows?.palette == 0,
            let model = rows?.model, model != 0, model != 4,
            size > 0, size <= 768, size.isMultiple(of: 3),
            model != 3 || size / 3 <= 1 << (rows?.depth ?? 0)
          else { return false }
          rows?.palette = size / 3
        case "tRNS":
          guard !strict, !hasPixels, seen.insert(kind).inserted, let layout = rows else { return false }
          switch layout.model {
          case 0: guard size == 2 else { return false }
          case 2: guard size == 6 else { return false }
          case 3: guard size > 0, size <= layout.palette else { return false }
          default: return false
          }
        case "IDAT":
          guard rows?.model != 3 || (rows?.palette ?? 0) > 0 else { return false }
          hasPixels = true
          if firstIsDefault && size > 0 { frameHasData = true }
        case "IEND":
          return hasPixels && (!checkStream || ended) && size == 0 && remaining == 0
            && frames == frameCount && (frames == 0 || frameHasData)
        case "acTL":
          guard firstFrameOnly, !hasPixels, size == 8, frameCount == 0 else { return false }
          frameCount = integer(payload.prefix(4))
          guard frameCount > 0 else { return false }
        case "fcTL":
          guard firstFrameOnly, size == 26, frames < frameCount, integer(payload.prefix(4)) == sequence,
            frames == 0 || frameHasData, !hasPixels || ended else { return false }
          let width = integer(payload.dropFirst(4).prefix(4)), height = integer(payload.dropFirst(8).prefix(4))
          let x = integer(payload.dropFirst(12).prefix(4)), y = integer(payload.dropFirst(16).prefix(4))
          let w = integer(canvas.prefix(4)), h = integer(canvas.dropFirst(4).prefix(4))
          guard width > 0, height > 0, x + width <= w, y + height <= h,
            payload[payload.startIndex + 24] <= 2, payload[payload.startIndex + 25] <= 1 else { return false }
          if frames == 0 {
            animation?(PNGFirstFrame(count: frameCount, poster: hasPixels, canvasWidth: w, canvasHeight: h,
              width: width, height: height, x: x, y: y))
          }
          if !hasPixels {
            guard width == w, height == h else { return false }
            firstIsDefault = true
          } else if frames == 0 {
            // A separate poster lives in IDAT. Audit both it and the first
            // animation frame, regardless of which ImageIO exposes at index 0.
            let header = Data(payload.dropFirst(4).prefix(8)) + canvas.suffix(5)
            guard var layout = Rows(header, strict: false), inflateReset(stream) == Z_OK else { return false }
            layout.palette = rows?.palette ?? 0
            rows = layout
            ended = false
          }
          sequence += 1
          frames += 1
          frameHasData = false
        case "fdAT": break
        default:
          if strict {
            switch kind {
            case "sRGB": guard size == 1, payload[payload.startIndex] < 4 else { return false }
            case "cICP", "gAMA": guard size == 4 else { return false }
            case "cHRM": guard size == 32 else { return false }
            case "pHYs": guard size == 9 else { return false }
            case "iCCP": guard standardPNGProfile(payload) else { return false }
            case "eXIf": guard rasterEXIF(payload) else { return false }
            default: return false
            }
          } else if tag[tag.startIndex] < 97 { return false }
        }
      }
      return false
    }
    try Task.checkCancellation()
    return result
  }
}
