import Accelerate
import CoreVideo
import IOSurface
import QuartzCore

// The only writer finishes before publication. Neither a mutable buffer nor a
// surface ID leaves this type. The CGImage and the layer share the same pixels.
final class PinSurface: @unchecked Sendable {
  let image: CGImage
  private let surface: IOSurfaceRef
  var byteCount: Int { IOSurfaceGetAllocSize(surface) }

  private init(_ surface: IOSurfaceRef, image: CGImage) {
    self.surface = surface
    self.image = image
  }

  // A screenshot already arrives in rows. Write them directly into the
  // display buffer instead of uploading a second copy on every zoom change.
  static func preview(_ rows: PNGStripSource, edge: Int) throws -> PinSurface? {
    let (width, height) = PNGStripThumbnail.previewSize(rows, edge: edge)
    guard rows.componentDepth == 8, width * height >= 65_536,
      let space = CGColorSpace(name: rows.previewProfile.name),
      let buffer = allocate(width, height, space: space, deep: false)
    else { return nil }
    let stride = IOSurfaceGetBytesPerRow(buffer)
    guard IOSurfaceLock(buffer, [], nil) == KERN_SUCCESS else { return nil }
    do {
      var index = 0
      try PNGStripThumbnail.rows(rows, width: width, height: height, transparent: true,
        profile: rows.previewProfile) { row in
          guard index < height, row.count == width * 4, let pixels = row.baseAddress
          else { throw PNGStripSource.Failure.corrupt }
          IOSurfaceGetBaseAddress(buffer).advanced(by: index * stride)
            .copyMemory(from: pixels, byteCount: row.count)
          index += 1
        }
      guard index == height else { throw PNGStripSource.Failure.corrupt }
    } catch {
      IOSurfaceUnlock(buffer, [], nil)
      throw error
    }
    guard IOSurfaceUnlock(buffer, [], nil) == KERN_SUCCESS,
      let provider = provider(buffer),
      let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: stride, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { throw CocoaError(.fileReadCorruptFile) }
    return PinSurface(buffer, image: image)
  }

  // Core Graphics can keep the image alive after the pin has closed. Pair
  // each CPU read with a lock and let the provider own its own reference.
  private static func provider(_ buffer: IOSurfaceRef) -> CGDataProvider? {
    var access = CGDataProviderDirectCallbacks(version: 0, getBytePointer: { info in
      guard let info else { return nil }
      let surface = Unmanaged<IOSurfaceRef>.fromOpaque(info).takeUnretainedValue()
      guard IOSurfaceLock(surface, .readOnly, nil) == KERN_SUCCESS else { return nil }
      return UnsafeRawPointer(IOSurfaceGetBaseAddress(surface))
    }, releaseBytePointer: { info, _ in
      if let info {
        let surface = Unmanaged<IOSurfaceRef>.fromOpaque(info).takeUnretainedValue()
        IOSurfaceUnlock(surface, .readOnly, nil)
      }
    }, getBytesAtPosition: nil, releaseInfo: { info in
      if let info { Unmanaged<IOSurfaceRef>.fromOpaque(info).release() }
    })
    let owner = Unmanaged.passRetained(buffer)
    let result = CGDataProvider(directInfo: owner.toOpaque(), size: off_t(IOSurfaceGetAllocSize(buffer)),
      callbacks: &access)
    if result == nil { owner.release() }
    return result
  }

  private static func allocate(_ width: Int, _ height: Int, space: CGColorSpace, deep: Bool) -> IOSurfaceRef? {
    guard (1...2048).contains(width), (1...2048).contains(height),
      let profile = space.copyPropertyList() else { return nil }
    let options: [CFString: Any] = [
      kIOSurfaceWidth: width, kIOSurfaceHeight: height, kIOSurfaceBytesPerElement: deep ? 8 : 4,
      kIOSurfacePixelFormat: deep ? kCVPixelFormatType_64RGBALE : kCVPixelFormatType_32RGBA,
    ]
    guard let buffer = IOSurfaceCreate(options as CFDictionary),
      IOSurfaceGetBytesPerRow(buffer) >= width * (deep ? 8 : 4) else { return nil }
    IOSurfaceSetValue(buffer, kIOSurfaceColorSpace, profile)
    return buffer
  }

  func display(in layer: CALayer, source: CGRect) {
    let w = CGFloat(image.width), h = CGFloat(image.height)
    if layer.contents == nil { layer.contents = surface }
    // Image rows run from the top, non-flipped layer coordinates from the bottom.
    layer.contentsRect = CGRect(x: source.minX / w, y: 1 - source.maxY / h,
                               width: source.width / w, height: source.height / h)
  }

  // Each layer has one owner and one fixed source. During a pinch the crop
  // changes every frame, but its display size often stays the same. Keep
  // just the preceding frame for reuse. Never write into the front buffer
  // or a previous frame still being read by the compositor.
  final class Tiles {
    enum Frame {
      case ready(IOSurfaceRef)
      case needsRefinement(IOSurfaceRef)
      case waitingForDisplay
      case unsupported
    }

    private let image: CGImage
    private var front: IOSurfaceRef?
    private var spare: IOSurfaceRef?

    init(_ image: CGImage) { self.image = image }

    func discardSpare() { spare = nil }

    func next(source: CGRect, pixels: CGSize, inMotion: Bool = false) -> Frame {
      // Check ownership before size. Even a one-pixel size change must not
      // allocate a third surface while the server still owns the oldest one.
      if let spare, IOSurfaceIsInUse(spare) { return .waitingForDisplay }
      // Two full Retina frames can occupy more than 16 MB during a pinch.
      // Bound only intermediate frames to 4 MiB of samples. Keep the same
      // crop, profile and component depth. A settled frame always reads
      // directly from the original preview, never from a smaller frame.
      let width = min(source.width, pixels.width), height = min(source.height, pixels.height)
      let samples = CGFloat(4 * 1024 * 1024 / 8)
      let refine = inMotion && width > 0 && height > 0 && width * height > samples
      var target = pixels
      if refine {
        let scale = sqrt(samples / (width * height))
        target = CGSize(width: max(1, floor(width * scale)), height: max(1, floor(height * scale)))
      }
      guard let tile = PinSurface.tile(image, source: source, pixels: target, spare: &spare) else {
        front = nil
        spare = nil
        return .unsupported
      }
      spare = front
      front = tile
      return refine ? .needsRefinement(tile) : .ready(tile)
    }
  }

  // A full 16-bit upload alone can take 32 MiB. Sample the visible region
  // from the existing immutable, premultiplied PinRaster16 backing instead.
  private static func tile(_ image: CGImage, source: CGRect, pixels: CGSize,
                           spare: inout IOSurfaceRef?) -> IOSurfaceRef? {
    guard image.bitsPerComponent == 16, image.bitsPerPixel == 64,
      image.bitmapInfo.rawValue == CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue,
      image.decode == nil, let space = image.colorSpace, space.model == .rgb,
      image.width <= 2048, image.height <= 2048, image.bytesPerRow == image.width * 8,
      !source.isEmpty, source == source.integral,
      CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(source),
      pixels.width > 0, pixels.height > 0, let data = image.dataProvider?.data,
      CFDataGetLength(data) == image.bytesPerRow * image.height, let start = CFDataGetBytePtr(data)
    else { return nil }
    let w = Int(ceil(min(source.width, pixels.width)))
    let h = Int(ceil(min(source.height, pixels.height)))
    if let old = spare, IOSurfaceGetWidth(old) != w || IOSurfaceGetHeight(old) != h {
      spare = nil
    }
    guard let buffer = spare ?? allocate(w, h, space: space, deep: true),
      IOSurfaceLock(buffer, [], nil) == KERN_SUCCESS else { return nil }
    let raw = start.advanced(by: Int(source.minY) * image.bytesPerRow + Int(source.minX) * 8)
    let ok = withExtendedLifetime(data) {
      let input = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw),
        height: vImagePixelCount(source.height), width: vImagePixelCount(source.width), rowBytes: image.bytesPerRow)
      return resample(input, into: buffer)
    }
    guard IOSurfaceUnlock(buffer, [], nil) == KERN_SUCCESS, ok else { return nil }
    return buffer
  }

  // A single full-image vImageScale pass needs a large intermediate buffer.
  // Two separable passes with zero shear need at most 16 rows. Every band
  // reads the original image, including filter taps beyond its own edges.
  private static func resample(_ source: vImage_Buffer, into buffer: IOSurfaceRef) -> Bool {
    var input = source
    let width = IOSurfaceGetWidth(buffer), height = IOSurfaceGetHeight(buffer)
    let output = IOSurfaceGetBaseAddress(buffer), stride = IOSurfaceGetBytesPerRow(buffer)
    if width == Int(source.width), height == Int(source.height) {
      for y in 0..<height {
        output.advanced(by: y * stride)
          .copyMemory(from: source.data.advanced(by: y * source.rowBytes), byteCount: width * 8)
      }
      return true
    }
    // The wider filter suppresses aliasing near 1:1. Below quarter size
    // its lobes spread dark outlines several pixels beyond text edges.
    func quality(_ scale: Float) -> vImage_Flags {
      vImage_Flags(scale < 0.25 ? kvImageNoFlags : kvImageHighQualityResampling)
    }
    let sx = Float(width) / Float(source.width)
    let sy = Float(height) / Float(source.height)
    guard let xFilter = vImageNewResamplingFilter(sx, quality(sx)) else { return false }
    defer { vImageDestroyResamplingFilter(xFilter) }
    guard let yFilter = vImageNewResamplingFilter(sy, quality(sy)) else { return false }
    defer { vImageDestroyResamplingFilter(yFilter) }
    let flags = vImage_Flags(kvImageEdgeExtend | kvImageDoNotTile)
    let row = (Int(input.width) * 8 + 63) & ~63
    let step = 16
    guard let scratch = malloc(row * step) else { return false }
    defer { free(scratch) }
    for y in Swift.stride(from: 0, to: height, by: step) {
      let count = min(height - y, step)
      var band = vImage_Buffer(data: scratch, height: vImagePixelCount(count), width: input.width, rowBytes: row)
      var tile = vImage_Buffer(data: output.advanced(by: stride * y), height: band.height,
        width: vImagePixelCount(width), rowBytes: stride)
      // vImage scales from the bottom edge of each destination band.
      let offset = Float(y) + Float(count) * (1 - sy)
      guard vImageVerticalShear_ARGB16U(&input, &band, 0, 0, offset, 0, yFilter, nil, flags) == kvImageNoError,
        vImageHorizontalShear_ARGB16U(&band, &tile, 0, 0, 0, 0, xFilter, nil, flags) == kvImageNoError
      else { return false }
    }
    return true
  }
}
