import CoreGraphics
import Darwin
import Foundation

/// One foreground inspection, sent only to the existing local reader. Render
/// the same strips as a PNG export, but skip the PNG round trip. A textured
/// 4K screen can exceed the history request limit even after compression.
struct InspectionFrame {
  static let flag: UInt8 = 0x80
  private static let maximumPixels = 16_000_000
  private let source: CGImage
  private let marks: [Mark]
  private let space: CGColorSpace

  init?(_ image: CGImage, marks: [Mark]) {
    guard image.width > 0, image.height > 0, image.width <= Self.maximumPixels / image.height,
      image.width <= 131_072,
      !marks.isEmpty || image.bitsPerComponent <= 8 else { return nil }
    if marks.isEmpty, let name = image.colorSpace?.name, name == CGColorSpace.displayP3 {
      guard let profile = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
      space = profile
    } else {
      guard !marks.isEmpty || image.colorSpace?.name == CGColorSpace.sRGB,
        let profile = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
      space = profile
    }
    source = image
    self.marks = marks
  }

  func write(to pipe: FileHandle) throws {
    // No paths, metadata, row padding, selection margins or annotation
    // layers cross the pipe. Only final, premultiplied RGBA is transmitted.
    let header = [UInt32(source.width).bigEndian, UInt32(source.height).bigEndian,
                  UInt32(space.name == CGColorSpace.displayP3 ? 1 : 0).bigEndian]
    try header.withUnsafeBytes { try pipe.write(contentsOf: $0) }
    try Flatten.renderStrips(source, marks: marks, space: space) { _, pixels in
      try pipe.write(contentsOf: pixels)
    }
  }

  static func read(from pipe: FileHandle) throws -> CGImage {
    let fd = pipe.fileDescriptor
    func readExactly(_ address: UnsafeMutableRawPointer, count: Int) throws {
      var done = 0
      while done < count {
        let n = Darwin.read(fd, address.advanced(by: done), min(count - done, 1 << 20))
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw POSIXError(.EPIPE) }
        done += n
      }
    }
    var header = [UInt32](repeating: 0, count: 3)
    try header.withUnsafeMutableBytes { try readExactly($0.baseAddress!, count: $0.count) }
    let width = Int(header[0].bigEndian), height = Int(header[1].bigEndian), profile = header[2].bigEndian
    guard width > 0, height > 0, width <= maximumPixels / height, width <= 131_072,
      profile <= 1, let space = CGColorSpace(name: profile == 1 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)
    else { throw POSIXError(.EINVAL) }
    return try LargeImageBuffer.rgb(width: width, height: height, alpha: .premultipliedLast, space: space) {
      try readExactly($0, count: $1 * height)
    }
  }
}
