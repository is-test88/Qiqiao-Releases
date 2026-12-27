import Compression
import CoreGraphics
import Foundation
import os

struct WindowShotPlan: Sendable {
  let width: Int
  let height: Int
  let tiles: [Tile]

  struct Tile: Sendable {
    let display: ShotDisplay
    let windows: [WindowSurface]
    let source: CGRect
    let width: Int
    let height: Int
    let destination: CGRect
  }

  struct Segment: Sendable {
    let image: CGImage
    let destination: CGRect
  }

  private static let pixelLimit = 50_000_000

  private static func valid(_ rect: CGRect) -> Bool {
    !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite
      && rect.maxX.isFinite && rect.maxY.isFinite && rect.size.width > 0 && rect.size.height > 0
      && rect.minX < rect.maxX && rect.minY < rect.maxY
  }

  private static func dimensions(_ rect: CGRect) throws -> (Int, Int) {
    guard valid(rect), rect.width >= 1, rect.height >= 1,
      rect.width * rect.height <= CGFloat(pixelLimit)
    else { throw ShotError.size }
    return (Int(rect.width), Int(rect.height))
  }

  init(windows: [WindowSurface], displays: [ShotDisplay], shadow: Bool) throws {
    guard !windows.isEmpty, Set(windows.map(\.number)).count == windows.count,
      windows.allSatisfy({ Self.valid($0.bounds) })
    else { throw ShotError.invalid }

    let margin: CGFloat = shadow ? 40 : 0
    var panels = [ShotDisplay]()
    for display in displays {
      guard Self.valid(display.quartz), display.frame.size == display.quartz.size,
        display.scale.isFinite, display.scale > 0
      else { throw ShotError.changed }
      // A mirrored screen contributes only once, at its best available resolution.
      if let index = panels.firstIndex(where: { $0.quartz == display.quartz }) {
        if panels[index].scale < display.scale { panels[index] = display }
      } else {
        panels.append(display)
      }
    }
    guard
      windows.allSatisfy({ window in
        panels.contains { !window.bounds.intersection($0.quartz).isEmpty }
      })
    else { throw ShotError.changed }

    var parts = [(ShotDisplay, [WindowSurface], CGRect, Int, Int)]()
    var canvas = CGRect.null
    var scale: CGFloat = 0
    var remaining = Self.pixelLimit
    for panel in panels {
      var region = CGRect.null
      let visible = windows.filter { window in
        // A shadow alone cannot authorize a capture on a neighboring display.
        guard !window.bounds.intersection(panel.quartz).isEmpty else { return false }
        let clipped = window.bounds.insetBy(dx: -margin, dy: -margin).intersection(panel.quartz)
        guard !clipped.isEmpty else { return false }
        region = region.union(clipped)
        return true
      }
      guard !visible.isEmpty else { continue }
      guard
        parts.allSatisfy({ other in
          other.0.id != panel.id && other.0.quartz.intersection(panel.quartz).isEmpty
        })
      else { throw ShotError.changed }
      let local = region.offsetBy(dx: -panel.quartz.minX, dy: -panel.quartz.minY)
      let native = local.applying(CGAffineTransform(scaleX: panel.scale, y: panel.scale)).integral
      let (w, h) = try Self.dimensions(native)
      guard w * h <= remaining else { throw ShotError.size }
      remaining -= w * h
      let source = CGRect(
        x: native.minX / panel.scale, y: native.minY / panel.scale,
        width: native.width / panel.scale, height: native.height / panel.scale
      )
      .intersection(CGRect(origin: .zero, size: panel.quartz.size))
      guard Self.valid(source) else { throw ShotError.changed }
      canvas = canvas.union(source.offsetBy(dx: panel.quartz.minX, dy: panel.quartz.minY))
      scale = max(scale, panel.scale)
      parts.append((panel, visible, source, w, h))
    }

    let output = CGRect(
      x: 0, y: 0, width: (canvas.width * scale).rounded(), height: (canvas.height * scale).rounded()
    )
    (width, height) = try Self.dimensions(output)
    tiles = try parts.map { display, targets, source, w, h in
      // Round shared edges, not each tile's size, then flip only the destination.
      let global = source.offsetBy(dx: display.quartz.minX, dy: display.quartz.minY)
      let left = ((global.minX - canvas.minX) * scale).rounded()
      let right = ((global.maxX - canvas.minX) * scale).rounded()
      let top = ((global.minY - canvas.minY) * scale).rounded()
      let bottom = ((global.maxY - canvas.minY) * scale).rounded()
      let destination = CGRect(
        x: left, y: output.height - bottom, width: right - left, height: bottom - top)
      guard Self.valid(destination), output.contains(destination) else { throw ShotError.changed }
      return Tile(
        display: display, windows: targets, source: source, width: w, height: h,
        destination: destination)
    }
  }

  @concurrent func compose(_ images: [CGImage]) async throws -> CGImage {
    try Task.checkCancellation()
    guard images.count == tiles.count,
      zip(images, tiles).allSatisfy({ $0.width == $1.width && $0.height == $1.height })
    else { throw ShotError.changed }
    if let first = images.first, tiles.count == 1, first.width == width, first.height == height {
      return first
    }
    let first = images.first?.colorSpace
    let common = first?.model == .rgb && images.allSatisfy { $0.colorSpace == first }
    guard let space = common ? first : CGColorSpace(name: CGColorSpace.displayP3)
    else { throw ShotError.size }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    // Quartz may read on any thread. The context and its backing bytes
    // belong exclusively to the locked renderer, never to a callback caller.
    let raster = OSAllocatedUnfairLock(uncheckedState: try WindowRaster(self, space: space, info: info))
    let result = ScrollDocument.raster(width: width, height: height, space: space, info: info) {
      output, offset, count in
      raster.withLockUnchecked { $0.read(into: output, offset: offset, count: count, plan: self, images: images) }
    }
    try Task.checkCancellation()
    guard let result else { throw ShotError.size }
    return result
  }
}

// Keep the immutable captures. Flatten only the rows Quartz asks for. Reading
// a one-pixel mosaic edge repeatedly visits the same rows. Cache losslessly
// compressed strips up to 8 MiB, regenerating noisy strips from their source.
private struct WindowRaster {
  private let context: CGContext
  private let data: UnsafeMutableRawPointer
  private let size: Int
  private let capacity: Int
  private let padding: Int
  private var buffer: [UInt8]
  private var current = -1
  private var attempted = Set<Int>()
  private var packed = [Int: ScrollArchive.Block]()

  init(_ plan: WindowShotPlan, space: CGColorSpace, info: CGBitmapInfo) throws {
    let line = plan.width * 4
    let rows = min(plan.height, max(1, (512 << 10) / line))
    // Keep the original sampling grid, including neighbors for high-quality
    // interpolation when a low-resolution display crosses a strip boundary.
    let padding = rows == plan.height ? 0 : min(12, plan.height)
    guard let context = CGContext(data: nil, width: plan.width, height: rows + padding * 2,
      bitsPerComponent: 8, bytesPerRow: line, space: space, bitmapInfo: info.rawValue),
      let bytes = context.data else { throw ShotError.size }
    context.setBlendMode(.copy)
    self.context = context
    self.padding = padding
    data = bytes.advanced(by: line * padding)
    size = line * plan.height
    capacity = line * rows
    let blockCount = (plan.height + rows - 1) / rows
    buffer = [UInt8](repeating: 0, count: min(capacity, (8 << 20) / blockCount))
  }

  mutating func read(into output: UnsafeMutableRawPointer, offset: Int, count: Int,
    plan: WindowShotPlan, images: [CGImage]) -> Int {
    guard offset >= 0, offset < size, count > 0 else { return 0 }
    let length = min(count, size - offset)
    var copied = 0
    while copied < length {
      let (block, start) = (offset + copied).quotientAndRemainder(dividingBy: capacity)
      if current != block {
        if packed[block]?.load(into: data) != true {
          render(block, plan: plan, images: images)
        }
        current = block
      }
      let n = min(length - copied, capacity - start)
      (output + copied).copyMemory(from: data + start, byteCount: n)
      copied += n
    }
    return length
  }

  private mutating func render(_ block: Int, plan: WindowShotPlan, images: [CGImage]) {
    let y = block * capacity / context.bytesPerRow
    context.saveGState()
    context.translateBy(x: 0, y: CGFloat(y + context.height - padding - plan.height))
    let clip = context.boundingBoxOfClipPath
    context.clear(clip)
    for (image, tile) in zip(images, plan.tiles) where clip.intersects(tile.destination) {
      context.interpolationQuality =
        tile.destination.width == CGFloat(tile.width)
          && tile.destination.height == CGFloat(tile.height) ? .none : .high
      context.draw(image, in: tile.destination)
    }
    context.restoreGState()
    context.flush()
    guard capacity < size, attempted.insert(block).inserted else { return }
    let length = min(size - block * capacity, capacity)
    let written = compression_encode_buffer(&buffer, buffer.count,
      data.assumingMemoryBound(to: UInt8.self), length, nil, COMPRESSION_LZ4_RAW)
    if written > 0 && written < length {
      packed[block] = ScrollArchive.Block(count: length, data: Data(buffer.prefix(written)))
    }
  }
}
