import AppKit

let path = URL(fileURLWithPath: CommandLine.arguments[1])
for side in [16, 32, 128, 256, 512] {
  for scale in 1...2 {
    let size = side * scale
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    let c = context.cgContext
    c.scaleBy(x: CGFloat(size) / 128, y: CGFloat(size) / 128)
    c.setShadow(
      offset: CGSize(width: 0, height: -3), blur: 5,
      color: NSColor.brown.withAlphaComponent(0.35).cgColor)
    let base = NSBezierPath(
      roundedRect: CGRect(x: 10, y: 10, width: 108, height: 108), xRadius: 26, yRadius: 26)
    NSColor(red: 1, green: 0.91, blue: 0.8, alpha: 1).setFill()
    base.fill()
    NSGradient(
      starting: NSColor(red: 1, green: 0.98, blue: 0.95, alpha: 1),
      ending: NSColor(red: 1, green: 0.85, blue: 0.7, alpha: 1))!.draw(in: base, angle: -90)
    c.setShadow(
      offset: CGSize(width: 0, height: -2), blur: 2,
      color: NSColor.brown.withAlphaComponent(0.35).cgColor)
    let shapes: [[CGFloat]] = [
      [27, 42, 48, 63, 68, 42], [49, 65, 70, 44, 70, 65], [71, 42, 85, 28, 85, 63],
      [51, 67, 84, 67, 84, 100], [86, 99, 102, 83, 86, 68], [72, 64, 84, 64, 72, 46],
      [58, 74, 68, 84, 75, 76, 65, 67],
    ]
    for (i, points) in shapes.enumerated() {
      let p = NSBezierPath()
      p.move(to: NSPoint(x: points[0], y: points[1]))
      for j in stride(from: 2, to: points.count, by: 2) {
        p.line(to: NSPoint(x: points[j], y: points[j + 1]))
      }
      p.close()
      NSGradient(
        starting: NSColor(red: 1, green: i % 2 == 0 ? 0.69 : 0.52, blue: 0.12, alpha: 1),
        ending: NSColor(red: 0.93, green: 0.29, blue: 0, alpha: 1))!.draw(in: p, angle: -90)
    }
    NSGraphicsContext.current = nil
    let name = "icon_\(side)x\(side)" + (scale == 2 ? "@2x" : "") + ".png"
    try rep.representation(using: .png, properties: [:])!.write(
      to: path.appendingPathComponent(name))
  }
}
