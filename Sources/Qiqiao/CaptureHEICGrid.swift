import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Large captures use the HEIF grid format that ImageIO also emits. Encode
/// a short row at a time so the system never needs a second full-size frame.
/// Input is flattened, upright RGB. The output has just one visible item.
struct CaptureHEICGrid {
  private static let side = 512
  private let width, height, rows, columns: Int
  private let failure = ShelfImages.Failure.heicLayout

  init(width: Int, height: Int) throws {
    guard width > 0, height > 0, width <= 50_000_000 / height,
      max(width, height) <= Self.side * 256 else { throw ShelfImages.Failure.heicLayout }
    self.width = width
    self.height = height
    columns = (width + Self.side - 1) / Self.side
    rows = (height + Self.side - 1) / Self.side
  }

  func encode(_ data: Data, quality: Int, into destination: ImageWriteStream) throws {
    guard data.count == width * height * 3, (1...100).contains(quality) else { throw failure }
    var lengths = [Int]()
    var brands = Data(), codec = Data(), color = Data(), light = Data()
    // ImageIO downsamples chroma differently for odd dimensions. At full
    // quality it uses 4:4:4, so even an odd capture only needs one tile.
    let odd = !width.isMultiple(of: 2) || !height.isMultiple(of: 2)
    let size = Self.side, group = odd && quality < 100 ? 2 : 1
    let completed: Void? = try ImageWriteStream.withScratch(limit: 256 * 1024 * 1024, { spool in
      try data.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
        for row in 0..<rows {
          for column in stride(from: 0, to: columns, by: group) {
            try Task.checkCancellation()
            try autoreleasepool {
              let sample = try segment(source, x: column * size, y: row * size, group: group, quality: quality)
              if lengths.isEmpty {
                // A slice could keep the entire first encoded tile alive.
                brands = sample.type
                codec = Data(sample.codec)
                color = Data(sample.color)
                light = Data(sample.light)
              }
              if light != sample.light { light = Data() }
              guard sample.type == brands, sample.codec == codec, sample.color == color else { throw failure }
              for picture in sample.pictures.prefix(min(group, columns - column)) {
                lengths.append(picture.count)
                try spool.write(contentsOf: picture)
              }
            }
          }
        }
      }
    }) { descriptor, length in
      guard lengths.count == rows * columns else { throw failure }
      let prefix = header(brands: brands, codec: codec, color: color, light: light, lengths: lengths, total: length)
      try destination.write(contentsOf: prefix)
      let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
      try ShelfImageInput.readBlocks(file, length: length) { block, _ in
        guard destination.put(block) == block.count else { throw CocoaError(.fileWriteUnknown) }
      }
    }
    guard completed != nil else { throw ShelfImages.Failure.heicUnavailable }
  }

  // A short ImageIO row can reuse the preceding row's last column as
  // padding. Supply every pixel of each retained tile, including black
  // right and bottom margins. The extra column requests an odd-width grid
  // and falls entirely in a discarded tile.
  private func segment(_ input: UnsafeRawBufferPointer, x: Int, y: Int, group: Int, quality: Int)
    throws -> ExportRasterAudit.HEICRow {
    let side = Self.side
    let w = min(width - x, group * side), h = min(height - y, side)
    let padded = group == 1 ? side : group * side + 1
    var rgb = Data(count: padded * side * 3)
    rgb.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
      for line in 0..<h {
        let start = ((y + line) * width + x) * 3
        let row = bytes.baseAddress! + line * padded * 3
        row.copyMemory(from: input.baseAddress! + start, byteCount: 3 * w)
      }
    }
    let image = try ShelfCompression.raster(rgb, width: padded, height: side, name: "")
    var data = Data()
    try ShelfCompressionSink { data.append($0) }
      .encode(image, options: ShelfImages(format: .heic, quality: quality), name: "")
    guard let result = ExportRasterAudit.encodedRow(data, width: padded, height: side, side: side),
      result.pictures.count == (padded + side - 1) / side else { throw failure }
    return result
  }

  // ISO/IEC 23008-12 grid. Tile IDs 1...N in row-major order, followed by
  // the primary grid. Only the grid descriptor lives in idat. All mdat
  // extents are single HEVC pictures, consecutive and independently audited.
  private func header(brands: Data, codec: Data, color: Data, light: Data, lengths: [Int], total: Int) -> Data {
    func u16(_ n: Int) -> Data { withUnsafeBytes(of: UInt16(n).bigEndian) { Data($0) } }
    func u32(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
    func box(_ name: String, _ body: Data) -> Data { u32(body.count + 8) + Data(name.utf8) + body }
    func dimensions(_ w: Int, _ h: Int) -> Data { box("ispe", u32(0) + u32(w) + u32(h)) }
    let id = lengths.count + 1
    let type = box("ftyp", brands)
    let handler = box("hdlr", Data(count: 8) + Data("pict".utf8) + Data(count: 13))
    let local = box("dinf", box("dref", u32(0) + u32(1) + box("url ", u32(1))))
    let primary = box("pitm", u32(0) + u16(id))
    var entries = u32(0) + u16(id)
    var references = u16(id) + u16(lengths.count)
    // Property indices below are one-based. 0x80 marks an essential property.
    var properties = Data()
    var propertyCount: UInt8 = 0
    func property(_ box: Data, essential: Bool = false) -> UInt8 {
      properties += box
      propertyCount += 1
      return propertyCount | (essential ? 0x80 : 0)
    }
    var common = [property(box("colr", color), essential: true)]
    if !light.isEmpty { common.append(property(box("clli", light))) }
    let tileSize = property(dimensions(Self.side, Self.side), essential: true)
    let gridSize = property(dimensions(width, height))
    let rotation = property(box("irot", Data([0])), essential: true)
    let pixelInfo = property(box("pixi", u32(0) + Data([3, 8, 8, 8])))
    let decoder = property(box("hvcC", codec), essential: true)
    func links(_ indices: [UInt8]) -> Data { Data([UInt8(indices.count)] + indices) }
    let tileLinks = links([tileSize] + common + [decoder])
    let gridLinks = links(common + [gridSize, pixelInfo, rotation])
    var associations = u32(0) + u32(id)
    for index in 1..<id {
      entries += box("infe", u32(0x02000001) + u16(index) + u16(0) + Data("hvc1\0".utf8))
      references += u16(index)
      associations += u16(index) + tileLinks
    }
    entries += box("infe", u32(0x02000000) + u16(id) + u16(0) + Data("grid\0".utf8))
    associations += u16(id) + gridLinks
    let wide = max(width, height) > 65535
    var grid = Data([0, wide ? 1 : 0, UInt8(rows - 1), UInt8(columns - 1)])
    grid += wide ? u32(width) + u32(height) : u16(width) + u16(height)
    var meta = u32(0) + handler + local + primary + box("iinf", entries)
    meta += box("iref", u32(0) + box("dimg", references))
    meta += box("iprp", box("ipco", properties) + box("ipma", associations))
    meta += box("idat", grid)
    // iloc v1: eight-byte preamble and one 16-byte record per item.
    let locationsSize = 8 + 16 * id
    var offset = type.count + 8 + meta.count + 8 + locationsSize + 16
    var locations = u32(0x01000000) + u16(0x4400) + u16(id)
    for (index, length) in lengths.enumerated() {
      locations += u16(index + 1) + u16(0) + u32(1) + u32(offset) + u32(length)
      offset += length
    }
    locations += u16(id) + u16(1) + u32(1) + u32(0) + u32(grid.count)
    let payload = u32(1) + Data("mdat".utf8) + u32(0) + u32(total + 16)
    return type + box("meta", meta + box("iloc", locations)) + payload
  }
}
