import AppKit
import Testing

@testable import Qiqiao

private func canvas(_ w: Int, _ h: Int) throws -> CGContext {
  try #require(
    CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
}

private struct Pages {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var red: URL { dir.appendingPathComponent("red.png") }
  var blue: URL { dir.appendingPathComponent("blue.png") }
  init() throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    for (file, w, h) in [(red, 80, 40), (blue, 40, 80)] {
      let c = try canvas(w, h)
      c.setFillColor(red: file == red ? 1 : 0, green: 0, blue: file == blue ? 1 : 0, alpha: 1)
      c.fill(CGRect(x: 0, y: 0, width: w, height: h))
      let image = try #require(c.makeImage())
      let bytes = try #require(
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try bytes.write(to: file)
    }
  }
  func clean() { try? FileManager.default.removeItem(at: dir) }
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> NSColor {
  try #require(NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
}

@MainActor @Test func shelfPDFPageOrderAndMargins() async throws {
  let f = try Pages()
  defer { f.clean() }
  let job = ShelfImageJob()
  job.limit = "not an image size"
  job.begin([f.red, f.blue], shelf: Shelf(), output: .pdf)
  job.move(f.blue, by: -1)
  job.move(f.blue, by: -1)
  #expect(job.inputs == [f.blue, f.red])
  job.composition.paper = .letter
  job.start(f.dir)
  job.move(f.blue, by: 1)
  await job.task?.value
  let result = try #require(job.result)
  let doc = try #require(CGPDFDocument(result as CFURL))
  #expect(doc.numberOfPages == 2)
  for i in 1...2 {
    let page = try #require(doc.page(at: i))
    let rect = page.getBoxRect(.mediaBox)
    #expect(
      rect.size == (i == 1 ? CGSize(width: 612, height: 792) : CGSize(width: 792, height: 612)))
    let c = try canvas(Int(rect.width), Int(rect.height))
    c.drawPDFPage(page)
    let image = try #require(c.makeImage())
    let center = try pixel(image, Int(rect.midX), Int(rect.midY))
    #expect((i == 1 ? center.blueComponent : center.redComponent) > 0.95)
    #expect(center.greenComponent < 0.05)
    #expect(try pixel(image, 5, 5).greenComponent > 0.95)
  }
}

@Test func shelfCollageOrderGapAndCollision() async throws {
  let f = try Pages()
  defer { f.clean() }
  let existing = f.dir.appendingPathComponent("七巧拼图.png")
  try Data("existing".utf8).write(to: existing)
  for layout in ShelfComposition.Layout.allCases {
    let settings = ShelfComposition(output: .collage, layout: layout, gap: 8)
    let result = try await settings.export([f.red, f.blue], to: f.dir)
    let image = try await ImageTools.load(result)
    switch layout {
    case .vertical:
      #expect(image.width == 80 && image.height == 128)
      #expect(try pixel(image, 40, 20).redComponent > 0.95)
      #expect(try pixel(image, 40, 44).greenComponent > 0.95)
      #expect(try pixel(image, 40, 88).blueComponent > 0.95)
    case .horizontal, .grid:
      #expect(image.width == (layout == .grid ? 168 : 128) && image.height == 80)
      #expect(try pixel(image, 40, 40).redComponent > 0.95)
      #expect(try pixel(image, 84, 40).greenComponent > 0.95)
      #expect(try pixel(image, 120, 40).blueComponent > 0.95)
    }
  }
  #expect(try Data(contentsOf: existing) == Data("existing".utf8))
  #expect(try FileManager.default.contentsOfDirectory(atPath: f.dir.path).count == 6)
}

@Test func shelfCompositionBoundsAndRollback() async throws {
  let f = try Pages()
  defer { f.clean() }
  let grid = ShelfComposition(output: .collage, layout: .grid)
  #expect(throws: ShelfComposition.Failure.tooLarge) {
    try grid.plan([CGSize(width: 20000, height: 1), CGSize(width: 1, height: 20000)])
  }
  let broken = f.dir.appendingPathComponent("broken.png")
  try Data([0, 1]).write(to: broken)
  for kind in ShelfComposition.Output.allCases {
    await #expect(throws: ShelfImages.Failure.input("broken.png")) {
      try await ShelfComposition(output: kind).export([f.red, broken], to: f.dir)
    }
  }
  #expect(try FileManager.default.contentsOfDirectory(atPath: f.dir.path).count == 3)
}
