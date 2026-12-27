import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

// ImageIO can return the full-size raster even when both thumbnail generation
// flags are false. Inspect the directory entries, not a generated preview.
enum ExportRasterAudit {
  /// The cache may predate the current encoder. Never forward its bytes just
  /// because ImageIO recognizes a PNG or its public chunks look ordinary.
  static func cleanPNG(_ data: Data, maximumBytes: Int = 128 * 1024 * 1024) throws -> Data {
    if data.count <= maximumBytes, let source = try PNGStripSource(bytes: data) {
      do {
        let png = try source.sanitizedPNG()
        guard png.count <= maximumBytes else { throw CocoaError(.fileWriteUnknown) }
        return png
      } catch PNGStripSource.Failure.unsupported { /* Rebuild foreign encodings below. */ }
    }
    guard data.count <= maximumBytes, try readablePNG(.bytes(data)),
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetType(source) as String? == UTType.png.identifier,
      CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
      w > 0, h > 0, w <= 50_000_000 / h,
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width == w, image.height == h,
      let flat = Flatten.image(image, marks: []),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw CocoaError(.fileReadCorruptFile) }
    let result = try Flatten.scanlines(flat, marks: []) ?? (data.count >= LargeImageBuffer.threshold
      ? LargeImageBuffer.png(flat, limit: maximumBytes) : Flatten.encodePNG(flat))
    guard result.count <= maximumBytes, png(result, checkStream: false) else { throw CocoaError(.fileWriteUnknown) }
    return result
  }

  /// Structural check for a completed encoder output. Use cleanPNG when
  /// importing from an untrusted source, including a pin restored from disk.
  static func isCleanPNG(_ data: Data) -> Bool {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetType(source) as String? == UTType.png.identifier,
      CGImageSourceGetStatus(source) == .statusComplete else { return false }
    return hasOnlyPrimaryImage(data, source: source)
  }

  static func hasOnlyPrimaryImage(_ data: Data, source: CGImageSource) -> Bool {
    guard CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
      let type = CGImageSourceGetType(source) else { return false }
    switch type as String {
    case UTType.png.identifier: return png(data)
    case UTType.jpeg.identifier: return jpeg(data)
    case UTType.heic.identifier, UTType.heif.identifier:
      guard let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
        let contents = properties[kCGImagePropertyFileContentsDictionary] as? [CFString: Any],
        let images = contents[kCGImagePropertyImages] as? [[CFString: Any]], images.count == 1
      else { return false }
      return heic(data) && [kCGImagePropertyThumbnailImages, kCGImagePropertyAuxiliaryData].allSatisfy { key in
        images[0][key] == nil || (images[0][key] as? [Any])?.isEmpty == true
      }
    default: return false
    }
  }

  // ImageIO writes a small EXIF directory even for a freshly drawn bitmap.
  // Accept just that directory, with inline values and no unused bytes, child
  // metadata, linked thumbnail, or offset to a second copy of the source.
  static func rasterEXIF(_ exif: Data) -> Bool {
    let little = exif.starts(with: [0x49, 0x49, 42, 0])
    guard little || exif.starts(with: [0x4d, 0x4d, 0, 42]),
      exif.count == 56 || exif.count == 68 else { return false }
    func field(_ offset: Int, _ width: Int = 2) -> Int {
      let start = exif.startIndex + offset
      let bytes = exif[start..<(start + width)]
      return little ? bytes.reversed().reduce(0) { $0 << 8 | Int($1) } : integer(bytes)
    }
    let count = field(26)
    guard field(4, 4) == 8, field(8) == 1, field(10) == 0x8769, field(12) == 4,
      field(14, 4) == 1, field(18, 4) == 26, field(22, 4) == 0,
      count == (exif.count - 32) / 12, field(exif.count - 4, 4) == 0
    else { return false }
    var tags = Set<Int>()
    for index in 0..<count {
      let offset = 28 + index * 12
      let tag = field(offset)
      guard tags.insert(tag).inserted, field(offset + 4, 4) == 1 else { return false }
      switch tag {
      case 0xa001: // ColorSpace
        guard field(offset + 2) == 3, field(offset + 10) == 0 else { return false }
      case 0xa002, 0xa003: // PixelXDimension, PixelYDimension
        guard field(offset + 2) == 4 else { return false }
      default: return false
      }
    }
    return tags.contains(0xa002) && tags.contains(0xa003)
  }

  static func integer(_ bytes: Data) -> Int {
    bytes.reduce(0) { $0 << 8 | Int($1) }
  }

  // Generate the profile from a blank system bitmap, never a captured image.
  static func systemPNGProfile(_ name: CFString) -> Data? {
    systemPNGColor(name)?.icc
  }

  private static func systemPNGColor(_ name: CFString) -> (icc: Data, cicp: Data?)? {
    guard let space = CGColorSpace(name: name), space.model == .rgb,
      let bitmap = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let sample = bitmap.makeImage(), let canonical = try? Flatten.encodePNG(sample)
    else { return nil }
    guard let tag = canonical.range(of: Data("iCCP".utf8)), tag.lowerBound >= 4 else { return nil }
    let length = integer(canonical[(tag.lowerBound - 4)..<tag.lowerBound])
    guard length <= 65_536, length <= canonical.endIndex - tag.upperBound else { return nil }
    let end = tag.upperBound + length
    let next = canonical.dropFirst(end + 4)
    let cicp = next.starts(with: [0, 0, 0, 4] + Array("cICP".utf8)) ? Data(next.prefix(16)) : nil
    return (canonical.subdata(in: tag.upperBound..<end), cicp)
  }

  // An iCCP name alone says nothing about its compressed private tags.
  static func standardPNGProfile(_ payload: Data) -> Bool {
    verifiedPNGColor(payload) != nil
  }

  static func verifiedPNGColor(_ payload: Data) -> (name: String, cicp: Data?)? {
    guard payload.count <= 65_536, let zero = payload.firstIndex(of: 0),
      let name = String(data: payload[..<zero], encoding: .ascii), name.hasPrefix("kCGColorSpace"),
      let reference = systemPNGColor(name as CFString) else { return nil }
    if payload == reference.icc { return (name, reference.cicp) }
    // Some system profiles (e.g. Adobe RGB) receive a fresh ICC creation
    // timestamp at encode time. Only those twelve bytes can differ.
    func profile(_ chunk: Data) -> Data? {
      let prefix = Data(name.utf8) + Data([0, 0])
      guard chunk.starts(with: prefix), chunk.count > prefix.count else { return nil }
      var output = Data(count: 65_536)
      var n = uLong(output.count), input = uLong(chunk.count - prefix.count)
      let status = chunk.dropFirst(prefix.count).withUnsafeBytes { bytes in
        output.withUnsafeMutableBytes { buffer in
          uncompress2(buffer.bindMemory(to: UInt8.self).baseAddress, &n,
            bytes.bindMemory(to: UInt8.self).baseAddress, &input)
        }
      }
      guard status == Z_OK, input == chunk.count - prefix.count, n >= 128 else { return nil }
      output.resetBytes(in: 24..<36)
      return output.prefix(Int(n))
    }
    guard let known = profile(reference.icc), let actual = profile(payload), actual == known else { return nil }
    return (name, reference.cicp)
  }

  // ImageIO includes an empty IPTC resource and its fixed empty digest, even
  // when no source metadata was supplied. Never accept arbitrary APP13 data.
  private static let emptyIPTC = Data("Photoshop 3.0\0".utf8)
    + Data("8BIM".utf8) + Data([4, 4, 0, 0, 0, 0, 0, 0])
    + Data("8BIM".utf8) + Data([4, 37, 0, 0, 0, 0, 0, 16])
    + Data([0xd4, 0x1d, 0x8c, 0xd9, 0x8f, 0, 0xb2, 4, 0xe9, 0x80, 9, 0x98, 0xec, 0xf8, 0x42, 0x7e])

  private static func standardICC(_ profile: Data) -> Bool {
    guard profile.count <= 65_536, let color = CGColorSpace(iccData: profile as CFData) else { return false }
    // Linear sRGB does not always round-trip with its name attached.
    let name = color.name ?? CGColorSpace.linearSRGB
    guard let standard = CGColorSpace(name: name)?.copyICCData() else { return false }
    return profile == standard as Data
  }

  // Quantization and Huffman table lengths come from the table precision
  // and code counts. Do not let an arbitrary length hide a second raster.
  private static func validTable(_ payload: Data, huffman: Bool) -> Bool {
    var remaining = payload
    var tables = Set<UInt8>()
    while let descriptor = remaining.first {
      guard descriptor & 0x0f <= 3, descriptor >> 4 <= 1, tables.insert(descriptor).inserted else { return false }
      remaining = remaining.dropFirst()
      let length: Int
      if huffman {
        guard remaining.count >= 16 else { return false }
        let symbols = remaining.prefix(16).reduce(0) { $0 + Int($1) }
        guard (1...256).contains(symbols) else { return false }
        length = 16 + symbols
      } else {
        length = descriptor >> 4 == 0 ? 64 : 128
      }
      guard remaining.count >= length else { return false }
      remaining = remaining.dropFirst(length)
    }
    return !tables.isEmpty
  }

  static func jpeg(_ data: Data, segment: ((UInt8, Data) -> Void)? = nil) -> Bool {
    guard data.starts(with: [0xff, 0xd8]) else { return false }
    var cursor = data.startIndex + 2
    var hasFrame = false, hasScan = false, progressive = false
    var metadata = Set<UInt8>()
    while cursor <= data.endIndex - 2, data[cursor] == 0xff {
      let marker = data[cursor + 1]
      if marker == 0xd9 { return hasScan && cursor + 2 == data.endIndex }
      guard !hasScan || progressive else { return false }
      guard cursor <= data.endIndex - 4 else { return false }
      let length = integer(data[(cursor + 2)..<(cursor + 4)])
      let end = cursor + 2 + length
      guard length >= 2, end <= data.endIndex else { return false }
      let payload = data[(cursor + 4)..<end]
      cursor = end
      if (0xe0...0xef).contains(marker) {
        guard !hasScan, metadata.insert(marker).inserted else { return false }
      }
      switch marker {
      case 0xe0:
        guard payload.count == 14, payload.starts(with: "JFIF\0".utf8),
          payload.suffix(2).elementsEqual([0, 0]) else { return false }
      case 0xe1:
        guard payload.starts(with: "Exif\0\0".utf8), rasterEXIF(payload.dropFirst(6)) else { return false }
      case 0xe2:
        guard payload.starts(with: "ICC_PROFILE\0\u{1}\u{1}".utf8),
          standardICC(payload.dropFirst(14)) else { return false }
      case 0xed: guard payload == emptyIPTC else { return false }
      case 0xc0, 0xc1, 0xc2: // baseline, extended sequential, progressive
        guard !hasFrame, payload.count >= 6,
          payload.count == 6 + 3 * Int(payload[payload.startIndex + 5]) else { return false }
        hasFrame = true
        progressive = marker == 0xc2
      case 0xc4, 0xdb: guard validTable(payload, huffman: marker == 0xc4) else { return false }
      case 0xdd: guard payload.count == 2 else { return false }
      case 0xda:
        guard hasFrame, let components = payload.first, components > 0,
          payload.count == 4 + 2 * Int(components),
          let next = endOfScan(data, from: cursor) else { return false }
        hasScan = true
        cursor = next
      default: return false
      }
      segment?(marker, payload)
    }
    return false
  }

  // Skip compressed bytes in bulk. FF00 is a literal FF, restart markers
  // belong to the same scan. Everything else returns to the marker parser.
  private static func endOfScan(_ data: Data, from cursor: Int) -> Int? {
    data.withUnsafeBytes { bytes -> Int? in
      guard let start = bytes.baseAddress else { return nil }
      var index = cursor - data.startIndex
      while index < bytes.count - 1, let found = memchr(start + index, 0xff, bytes.count - index) {
        index = start.distance(to: UnsafeRawPointer(found))
        guard index < bytes.count - 1 else { return nil }
        switch bytes[index + 1] {
        case 0, 0xd0...0xd7: index += 2
        case 0xff: index += 1
        default: return index + data.startIndex
        }
      }
      return nil
    }
  }

  struct HEICRow {
    let type, codec, color, light: Data
    let pictures: [Data]
  }

  /// Accept only the expected, upright system-encoded row. Reject a codec
  /// that chose another tile geometry rather than producing a shifted grid.
  static func encodedRow(_ data: Data, width: Int, height: Int, side: Int) -> HEICRow? {
    var result: HEICRow?
    guard heic(data, row: { type, fields, tile, pictures in
      guard let size = fields["ispe"], size.count == 12, tile.count == 12,
        integer(size.dropFirst(4).prefix(4)) == width, integer(size.suffix(4)) == height,
        integer(tile.dropFirst(4).prefix(4)) == side, integer(tile.suffix(4)) == side,
        fields["clap"] == nil, fields["irot"] == nil || fields["irot"] == Data([0]),
        fields["clli"] == nil || fields["clli"]?.count == 4,
        let codec = fields["hvcC"], let color = fields["colr"]
      else { return }
      // A row's progressive-display brand does not establish that the
      // larger grid also meets the progressive-display constraints.
      guard type.count % 4 == 0 else { return }
      var brands = Data(type.prefix(8))
      var rest = type.dropFirst(8)
      while !rest.isEmpty {
        if !rest.starts(with: "MiPr".utf8) { brands += rest.prefix(4) }
        rest = rest.dropFirst(4)
      }
      result = HEICRow(type: brands, codec: codec, color: color, light: fields["clli"] ?? Data(), pictures: pictures)
    }) else { return nil }
    return result
  }

  // Check the directory and actual extents. Free boxes, a second mdat and
  // unreferenced tails are invisible to an ordinary image count check.
  private static func heic(_ data: Data, row: ((Data, [String: Data], Data, [Data]) -> Void)? = nil) -> Bool {
    var sizes = [Data](), pictures = [Data]()
    guard let root = boxes(data, allowing: ["ftyp", "meta", "mdat"]),
      let type = root["ftyp"], type.starts(with: "heic".utf8), (12...64).contains(type.count),
      let content = root["meta"], content.count >= 4, let pixels = root["mdat"],
      let meta = boxes(content.dropFirst(4),
        allowing: ["hdlr", "dinf", "pitm", "iinf", "iref", "iprp", "idat", "iloc"]),
      let primary = meta["pitm"], primary.count == 6,
      let info = meta["iinf"], info.count >= 6, let locations = meta["iloc"], locations.count >= 8,
      let props = meta["iprp"], let properties = boxes(props, allowing: ["ipco", "ipma"]),
      let directory = properties["ipco"],
      let fields = boxes(directory,
        allowing: ["colr", "clli", "ispe", "clap", "irot", "pixi", "hvcC"], onSize: { sizes.append($0) }),
      let config = fields["hvcC"], config.count >= 23, config.first == 1,
      let color = fields["colr"],
      (color.starts(with: "nclx".utf8) && color.count == 11)
        || (color.starts(with: "prof".utf8) && standardICC(color.dropFirst(4)))
    else { return false }
    let nalLengthSize = Int(config[config.startIndex + 21] & 3) + 1
    let count = integer(info.dropFirst(4).prefix(2))
    let grid = locations.first == 1
    let recordSize = grid ? 16 : 14
    guard count > 0, info.count == 6 + 21 * count, integer(primary.suffix(2)) == count,
      locations.first == 0 || grid, locations.count == 8 + recordSize * count,
      integer(locations.dropFirst(4).prefix(2)) == 0x4400,
      integer(locations.dropFirst(6).prefix(2)) == count else { return false }
    // ImageIO uses one extent per item, in file order. A grid's final item
    // points at the small grid descriptor in idat, not another hidden image.
    var offset = pixels.startIndex - data.startIndex
    for index in 0..<count {
      let item = info.dropFirst(6 + 21 * index).prefix(21)
      let record = locations.dropFirst(8 + recordSize * index).prefix(recordSize)
      let isGrid = grid && index == count - 1
      guard integer(item.prefix(4)) == 21, item.dropFirst(4).starts(with: "infe\u{2}".utf8),
        integer(item.dropFirst(12).prefix(2)) == index + 1,
        item.suffix(5).elementsEqual((isGrid ? "grid\0" : "hvc1\0").utf8),
        integer(record.prefix(2)) == index + 1,
        integer(record.dropFirst(2).prefix(recordSize - 14)) == (isGrid ? 1 : 0),
        integer(record.suffix(12).prefix(4)) == 1 else { return false }
      let start = integer(record.suffix(8).prefix(4))
      let length = integer(record.suffix(4))
      if isGrid {
        guard let descriptor = meta["idat"], start == 0, length == descriptor.count,
          length == 8 || length == 12,
          integer(descriptor.prefix(2)) == (length == 8 ? 0 : 1),
          validGrid(descriptor, sizes: sizes, pictures: count - 1),
          let references = meta["iref"], references.count >= 4,
          let tiles = boxes(references.dropFirst(4), allowing: ["dimg"])?["dimg"],
          tiles.count == 4 + 2 * (count - 1), integer(tiles.prefix(2)) == count,
          integer(tiles.dropFirst(2).prefix(2)) == count - 1 else { return false }
        for tile in 1..<count where integer(tiles.dropFirst(2 + 2 * tile).prefix(2)) != tile { return false }
      } else {
        guard start == offset, length > 0, length <= pixels.endIndex - data.startIndex - start,
          singlePicture(data[(data.startIndex + start)..<(data.startIndex + start + length)],
            lengthSize: nalLengthSize) else { return false }
        if row != nil { pictures.append(data[(data.startIndex + start)..<(data.startIndex + start + length)]) }
        offset += length
      }
    }
    guard offset == pixels.endIndex - data.startIndex else { return false }
    if !grid {
      guard count == 1, meta["idat"] == nil, meta["iref"] == nil, sizes.count == 1 else { return false }
    }
    row?(type, fields, sizes[0], pictures)
    return true
  }

  private static func validGrid(_ descriptor: Data, sizes: [Data], pictures: Int) -> Bool {
    guard sizes.count == 2, sizes.allSatisfy({ $0.count == 12 }) else { return false }
    let rows = Int(descriptor[descriptor.startIndex + 2]) + 1
    let columns = Int(descriptor[descriptor.startIndex + 3]) + 1
    let tileWidth = integer(sizes[0].dropFirst(4).prefix(4)), tileHeight = integer(sizes[0].suffix(4))
    let size = (descriptor.count - 4) / 2
    let width = integer(descriptor.dropFirst(4).prefix(size)), height = integer(descriptor.suffix(size))
    // Extra referenced rows or columns must not hide a second picture
    // entirely outside the visible canvas.
    return rows * columns == pictures && tileWidth > 0 && tileHeight > 0 && width > 0 && height > 0
      && (width - 1) / tileWidth + 1 == columns && (height - 1) / tileHeight + 1 == rows
      && width == integer(sizes[1].dropFirst(4).prefix(4)) && height == integer(sizes[1].suffix(4))
  }

  // Even if both mdat and iloc count an appended file as part of the last
  // tile, it cannot be another picture or an unframed payload in its HEVC
  // sample. Only the first slice has first_slice_segment_in_pic_flag set.
  private static func singlePicture(_ sample: Data, lengthSize: Int) -> Bool {
    var bytes = sample
    var first = true
    while !bytes.isEmpty {
      guard bytes.count >= lengthSize + 3 else { return false }
      let size = integer(bytes.prefix(lengthSize))
      bytes = bytes.dropFirst(lengthSize)
      guard size >= 3, size <= bytes.count, bytes[bytes.startIndex] < 64,
        (bytes[bytes.startIndex + 2] & 0x80 != 0) == first else { return false }
      bytes = bytes.dropFirst(size)
      first = false
    }
    return !first
  }

  // ISO BMFF boxes may use either 32-bit or extended sizes. Require explicit
  // bounds even for the final box, and reject duplicate or unknown payloads.
  private static func boxes(_ data: Data, allowing: Set<String>, onSize: ((Data) -> Void)? = nil) -> [String: Data]? {
    var result: [String: Data] = [:]
    var cursor = data.startIndex
    while cursor <= data.endIndex - 8 {
      var length = integer(data[cursor..<(cursor + 4)])
      let kind = String(decoding: data[(cursor + 4)..<(cursor + 8)], as: UTF8.self)
      let header = length == 1 ? 16 : 8
      if header == 16 {
        guard cursor <= data.endIndex - header, data[cursor + 8] < 128 else { return nil }
        length = integer(data[(cursor + 8)..<(cursor + header)])
      }
      guard length >= header, length <= data.endIndex - cursor, allowing.contains(kind),
        result[kind] == nil || (kind == "ispe" && onSize != nil) else { return nil }
      let body = data[(cursor + header)..<(cursor + length)]
      if kind == "ispe" { onSize?(body) }
      result[kind] = body
      cursor += length
    }
    return cursor == data.endIndex ? result : nil
  }
}
