import AppKit
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import Qiqiao

private struct DeliverySample: Sendable {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("交付 样本'$(example)-" + UUID().uuidString, isDirectory: true)
  var wide: URL { root.appendingPathComponent("wide.png") }
  var tall: URL { root.appendingPathComponent("tall.png") }

  var batch: ShotBatchDelivery {
    ShotBatchDelivery(files: [ShelfImageInput(tall), ShelfImageInput(wide)])
  }

  init() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    for (file, width, height) in [(wide, 192, 128), (tall, 128, 192)] {
      let context = try Self.canvas(width, height)
      context.setFillColor(red: file == wide ? 1 : 0, green: 0, blue: file == tall ? 1 : 0, alpha: 1)
      context.fill(CGRect(x: 32, y: 0, width: width - 32, height: height))
      let image = try #require(context.makeImage())
      let writer = try #require(CGImageDestinationCreateWithURL(
        file as CFURL, UTType.png.identifier as CFString, 1, nil))
      let properties = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: "private-metadata"]]
      CGImageDestinationAddImage(writer, image, properties as CFDictionary)
      try #require(CGImageDestinationFinalize(writer))
    }
  }

  func clean() { try? FileManager.default.removeItem(at: root) }

  static func canvas(_ width: Int, _ height: Int) throws -> CGContext {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let c = try #require(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.clear(CGRect(x: 0, y: 0, width: width, height: height))
    return c
  }

  static func image(_ file: URL, type: UTType = .png) throws -> CGImage {
    let data = try Data(contentsOf: file)
    #expect(data.range(of: Data("private-metadata".utf8)) == nil)
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    #expect(CGImageSourceGetCount(source) == 1)
    #expect(CGImageSourceGetType(source) as String? == type.identifier)
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyGPSDictionary] == nil)
    let values = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]
    #expect(values?[kCGImagePropertyPNGDescription] == nil)
    // ImageIO also hands back the full raster for small images without a
    // thumbnail. Check the file's real image and auxiliary entries instead.
    #expect(ExportRasterAudit.hasOnlyPrimaryImage(data, source: source))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  }

  static func render(_ page: CGPDFPage) throws -> CGImage {
    let box = page.getBoxRect(.mediaBox)
    let context = try canvas(Int(box.width), Int(box.height))
    context.drawPDFPage(page)
    let dictionary = try #require(page.dictionary)
    var object: CGPDFObjectRef?
    #expect(!CGPDFDictionaryGetObject(dictionary, "Thumb", &object))
    #expect(!CGPDFDictionaryGetObject(dictionary, "Annots", &object))
    #expect(!CGPDFDictionaryGetObject(dictionary, "Metadata", &object))
    return try #require(context.makeImage())
  }

  // Looking only at the rendered page would miss a second image hidden behind
  // an opaque rectangle or layer. Compare the actual exported image stream too.
  static func imageStream(_ page: CGPDFPage) throws -> Data {
    let dictionary = try #require(page.dictionary)
    var resources: CGPDFDictionaryRef?
    try #require(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources))
    let available = try #require(resources)
    var objects: CGPDFDictionaryRef?
    try #require(CGPDFDictionaryGetDictionary(available, "XObject", &objects))
    let images = try #require(objects)
    try #require(CGPDFDictionaryGetCount(images) == 1)
    var pixels: Data?
    CGPDFDictionaryApplyBlock(images, { _, value, _ in
      var reference: CGPDFStreamRef?
      guard CGPDFObjectGetValue(value, .stream, &reference), let reference,
        let fields = CGPDFStreamGetDictionary(reference) else { return false }
      var name: UnsafePointer<CChar>?
      guard CGPDFDictionaryGetName(fields, "Subtype", &name), let name,
        String(cString: name) == "Image" else { return false }
      var object: CGPDFObjectRef?
      #expect(!CGPDFDictionaryGetObject(fields, "Alternates", &object))
      #expect(!CGPDFDictionaryGetObject(fields, "Metadata", &object))
      var format = CGPDFDataFormat.raw
      pixels = CGPDFStreamCopyData(reference, &format) as Data?
      return true
    }, nil)
    return try #require(pixels)
  }

  static func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> NSColor {
    try #require(NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
  }

  func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
  }
}

@Test func shotBatchDeliveryOrderAndAlpha() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let batch = sample.batch
  let source = try Data(contentsOf: sample.tall)
  try #require(source.range(of: Data("private-metadata".utf8)) != nil)
  let old = sample.root.appendingPathComponent("七巧截图")
  try Data("occupied".utf8).write(to: old)
  let saved = try await batch.export(.originals, to: sample.root)
  #expect(saved.url.lastPathComponent == "七巧截图 2")
  #expect(try Data(contentsOf: old) == Data("occupied".utf8))
  #expect(saved.files.map(\.lastPathComponent) == ["001-截图.png", "002-截图.png"])
  let pdf = try await batch.export(.pdf, to: sample.root)
  let document = try #require(CGPDFDocument(pdf.url as CFURL))
  try #require(document.numberOfPages == 2)
  for (index, file) in saved.files.enumerated() {
    let page = try #require(document.page(at: index + 1))
    for image in [try DeliverySample.image(file), try DeliverySample.render(page)] {
      #expect(image.width == (index == 0 ? 128 : 192))
      #expect(image.height == (index == 0 ? 192 : 128))
      let color = try DeliverySample.pixel(image, 80, 70)
      #expect((index == 0 ? color.blueComponent : color.redComponent) > 0.98)
      #expect(try DeliverySample.pixel(image, 8, 32).alphaComponent == 0)
    }
  }
  let longImage = try await batch.export(.longImage, to: sample.root)
  let image = try DeliverySample.image(longImage.url)
  #expect(image.width == 192 && image.height == 320)
  #expect(try DeliverySample.pixel(image, 96, 191).blueComponent > 0.98)
  #expect(try DeliverySample.pixel(image, 96, 192).redComponent > 0.98)
  #expect(try DeliverySample.pixel(image, 16, 32).alphaComponent == 0)
  #expect(try DeliverySample.pixel(image, 48, 32).alphaComponent == 0)
  #expect(try Data(contentsOf: sample.tall) == source)
}

@Test func shotBatchDeliveryCompressionMeasuresRealFiles() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let batch = sample.batch
  let originals = try [sample.tall, sample.wide].map { try Data(contentsOf: $0) }
  for format in ShelfImages.Format.allCases {
    let options = ShelfImages(format: format, edge: 96, quality: 85)
    let before = try sample.names()
    let estimate = try await batch.preview(options)
    #expect(try sample.names() == before)
    #expect(estimate.originalBytes == Int64(originals[0].count + originals[1].count))
    let receipt = try await batch.export(.compressed(options), to: sample.root)
    try #require(receipt.files.count == 2)
    let sizes = try receipt.files.map { try Data(contentsOf: $0).count }
    #expect(estimate.outputBytes == Int64(sizes.reduce(0, +)))
    for (index, file) in receipt.files.enumerated() {
      let image = try DeliverySample.image(file, type: format.type)
      #expect(image.width == (index == 0 ? 64 : 96))
      #expect(image.height == (index == 0 ? 96 : 64))
      let color = try DeliverySample.pixel(image, 4, 32)
      if format == .png {
        #expect(color.alphaComponent == 0)
      } else {
        #expect(color.alphaComponent == 1)
        #expect(min(color.redComponent, color.greenComponent, color.blueComponent) > 0.94)
      }
    }
  }
  #expect(try Data(contentsOf: sample.tall) == originals[0])
  #expect(try Data(contentsOf: sample.wide) == originals[1])
}

@MainActor @Test func shotBatchDeliveryClipboardAndPathRetry() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let original = board.clearContents()
  let batch = sample.batch
  let receipt = try await batch.export(.originals, to: sample.root)
  #expect(board.changeCount == original)
  let names = try sample.names()
  let newer = board.clearContents()
  try #require(board.setString("用户的新内容", forType: .string))
  await #expect(throws: ShelfIntakeError.changed) {
    try await receipt.copyPaths(.lines, to: board, original: original)
  }
  await #expect(throws: ShelfIntakeError.changed) {
    try await batch.copyOriginals(to: board, original: original)
  }
  #expect(board.changeCount == newer && board.string(forType: .string) == "用户的新内容")
  let lines = try await receipt.copyPaths(.lines, to: board, original: newer)
  #expect(board.string(forType: .string) == receipt.files.map(\.path).joined(separator: "\n"))
  let terminal = try await receipt.copyPaths(.terminal, to: board, original: lines)
  let arguments = try #require(board.string(forType: .string))
  #expect(arguments.contains(#"样本'\''$(example)"#))
  #expect(arguments.hasPrefix("'/") && arguments.hasSuffix(".png'"))
  #expect(arguments.contains("001-截图.png' '/"))
  #expect(try sample.names() == names)
  let copied = try await batch.copyOriginals(to: board, original: terminal)
  let items = try #require(board.pasteboardItems)
  try #require(items.count == 2)
  for (index, item) in items.enumerated() {
    let bytes = try #require(item.data(forType: .png))
    #expect(item.types == [.png])
    #expect(try bytes == Data(contentsOf: receipt.files[index]))
  }
  try Data("替代文件".utf8).write(to: receipt.files[0], options: .atomic)
  await #expect(throws: ShotBatchDelivery.Failure.self) {
    try await receipt.copyPaths(.lines, to: board, original: copied)
  }
  #expect(board.changeCount == copied)
  #expect(try sample.names() == names)
}

@MainActor @Test(arguments: [true, false])
func shotBatchPathsMustStillExistAtTheActualClipboardCommit(replace: Bool) async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let receipt = try await sample.batch.export(.originals, to: sample.root)
  let destination = try #require(receipt.files.last)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  try #require(board.setString("保留", forType: .string))
  let before = board.changeCount
  await #expect(throws: ShotBatchDelivery.Failure.changedOutput) {
    try await receipt.copyPaths(.lines, to: board, original: before) {
      try FileManager.default.removeItem(at: destination)
      if replace { try Data("其他内容".utf8).write(to: destination) }
    }
  }
  #expect(board.changeCount == before && board.string(forType: .string) == "保留")
}

@Test func shotBatchDeliveryCancelAndRetry() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let batch = sample.batch
  let names = try sample.names()
  let outputs: [ShotBatchDelivery.Output] = [
    .originals, .compressed(ShelfImages(format: .jpeg)), .longImage, .pdf,
  ]
  for output in outputs {
    let task = Task {
      try await batch.export(output, to: sample.root) { done in
        if done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try sample.names() == names)
  }
  let absent = sample.root.appendingPathComponent("missing-folder")
  await #expect(throws: CocoaError.self) { try await batch.export(.pdf, to: absent) }
  #expect(try sample.names() == names)
  let retry = try await batch.export(.pdf, to: sample.root)
  #expect(CGPDFDocument(retry.url as CFURL)?.numberOfPages == 2)
}

@Test func shotBatchDeliveryRejectsChangedInputAndDisguisedFiles() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let batch = sample.batch
  let replacement = try Data(contentsOf: sample.wide)
  let names = try sample.names()
  await #expect(throws: ShelfImages.Failure.sourceChanged) {
    try await batch.export(.originals, to: sample.root) { done in
      if done == 1 { try? replacement.write(to: sample.tall, options: .atomic) }
    }
  }
  #expect(try sample.names() == names)
  let disguised = try ShelfImages(format: .jpeg).render(ShelfImageInput(sample.wide))
  try disguised.write(to: sample.tall, options: .atomic)
  await #expect(throws: ShelfImages.Failure.input("tall.png")) {
    try await sample.batch.export(.longImage, to: sample.root)
  }
  #expect(try sample.names() == names)
}

@MainActor @Test func shotBatchDeliverySealedMosaicAcrossFormats() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let secretRect = CGRect(x: 48, y: 32, width: 96, height: 64)
  let mark = Mark(ink: .mosaic, points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.75)])
  var snapshots: [[Data]] = []
  for inside in [0.0, 1.0] {
    let c = try DeliverySample.canvas(192, 128)
    c.setFillColor(gray: 0.85, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: 192, height: 128))
    c.setFillColor(gray: inside, alpha: 1)
    c.fill(secretRect)
    let source = try #require(c.makeImage())
    let result = try await Flatten.png(source, marks: [mark])
    try result.write(to: sample.wide, options: .atomic)
    let batch = sample.batch
    try await batch.copyOriginals(to: board, original: board.changeCount)
    let bytes = try #require(board.pasteboardItems?.last?.data(forType: .png))
    var saved = [bytes]
    let kinds: [ShotBatchDelivery.Output] = [
      .originals, .longImage, .compressed(ShelfImages(format: .png, edge: 96)),
      .compressed(ShelfImages(format: .jpeg)), .compressed(ShelfImages(format: .heic)),
    ]
    for kind in kinds {
      let output = try await batch.export(kind, to: sample.root)
      let url = try #require(output.files.last)
      let type: UTType
      if case .compressed(let options) = kind { type = options.format.type } else { type = .png }
      let raster = try DeliverySample.image(url, type: type)
      let bitmap = try DeliverySample.canvas(raster.width, raster.height)
      bitmap.draw(raster, in: CGRect(x: 0, y: 0, width: raster.width, height: raster.height))
      let decoded = try #require(bitmap.makeImage()?.dataProvider?.data)
      saved.append(decoded as Data)
    }
    let pdf = try await batch.export(.pdf, to: sample.root)
    let document = try #require(CGPDFDocument(pdf.url as CFURL))
    let catalog = try #require(document.catalog)
    var object: CGPDFObjectRef?
    #expect(!CGPDFDictionaryGetObject(catalog, "OCProperties", &object))
    #expect(!CGPDFDictionaryGetObject(catalog, "Names", &object))
    let page = try #require(document.page(at: 2))
    let image = try DeliverySample.render(page)
    saved.append(try DeliverySample.imageStream(page))
    #expect(try DeliverySample.pixel(image, 96, 64).alphaComponent == 1)
    let pixels = try #require(image.dataProvider?.data)
    saved.append(pixels as Data)
    snapshots.append(saved)
  }
  #expect(snapshots[0] == snapshots[1])
}

@MainActor @Test func shotBatchDeliveryOriginalPreservesP3AndDepth() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
  let context = try #require(CGContext(
    data: nil, width: 128, height: 64, bitsPerComponent: 16, bytesPerRow: 0, space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue))
  context.clear(CGRect(x: 0, y: 0, width: 128, height: 64))
  context.setFillColor(red: 1, green: 0.137, blue: 0.03, alpha: 1)
  context.fill(CGRect(x: 16, y: 0, width: 112, height: 64))
  let image = try #require(context.makeImage())
  let source = try Flatten.encodePNG(image)
  try source.write(to: sample.wide, options: .atomic)
  let batch = ShotBatchDelivery(files: [ShelfImageInput(sample.wide)])
  let saved = try await batch.export(.originals, to: sample.root)
  let file = try #require(saved.files.first)
  let original = try DeliverySample.image(sample.wide)
  try #require(original.bitsPerComponent == 16)
  let exported = try DeliverySample.image(file)
  #expect(exported.width == 128 && exported.height == 64)
  #expect(exported.bitsPerComponent == 16)
  #expect(exported.colorSpace == original.colorSpace)
  #expect(exported.colorSpace?.isWideGamutRGB == true)
  #expect(try DeliverySample.pixel(exported, 0, 0).alphaComponent == 0)
  let before = try #require(original.dataProvider?.data) as Data
  let after = try #require(exported.dataProvider?.data) as Data
  #expect(before == after)
  try await batch.copyOriginals(to: board, original: board.changeCount)
  #expect(try board.data(forType: .png) == Data(contentsOf: file))
  let mixed = try await sample.batch.export(.longImage, to: sample.root)
  let stitched = try DeliverySample.image(mixed.url)
  #expect(stitched.width == 128 && stitched.height == 256)
  #expect(stitched.colorSpace == original.colorSpace && stitched.bitsPerComponent == 16)
  let pixels = try #require(stitched.dataProvider?.data) as Data
  #expect(pixels.suffix(after.count) == after)
}

@Test func shotBatchDeliveryRetainsPromisedInputsOnlyForItsLifetime() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let data = try Data(contentsOf: sample.tall)
  let original: URL
  let receipt: ShotBatchDelivery.Receipt
  do {
    var shelf = try await Model.temporaryShot(data)
    original = try #require(shelf.urls.first)
    let batch = ShotBatchDelivery(files: [ShelfImageInput(original)], accesses: shelf.accesses)
    shelf = Shelf()
    try #require(FileManager.default.isReadableFile(atPath: original.path))
    await #expect(throws: ShelfImages.Failure.configuration) {
      try await batch.export(.originals, to: original.deletingLastPathComponent())
    }
    receipt = try await batch.export(.originals, to: sample.root)
  }
  #expect(!FileManager.default.fileExists(atPath: original.path))
  let file = try #require(receipt.files.first)
  #expect(try DeliverySample.image(file).height == 192)
}

@MainActor @Test func shotBatchDeliveryRejectsAmbiguousPathsWithoutReplacingPasteboard() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let root = sample.root.appendingPathComponent("folder\nname", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let original = board.clearContents()
  try #require(board.setString("preserve", forType: .string))
  let saved = try await sample.batch.export(.originals, to: root)
  for kind in [ShotBatchDelivery.PathFormat.lines, .terminal] {
    await #expect(throws: ShotBatchDelivery.Failure.self) {
      try await saved.copyPaths(kind, to: board, original: original)
    }
  }
  #expect(board.changeCount == original && board.string(forType: .string) == "preserve")
  #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
}

@MainActor @Test func shotBatchDeliveryBarFitsWithoutOpeningTheClipboard() throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  var requests = 0
  for urls in [[], [sample.tall], [sample.tall, sample.wide]] {
    let bar = ShotBatchDeliveryBar(
      files: urls.map(ShelfImageInput.init), accesses: [:], onBusy: { _ in }, report: { _ in },
      board: { requests += 1; return board })
    let host = NSHostingView(rootView: bar.fixedSize())
    let size = host.fittingSize
    #expect(size.width > 0 && size.width <= 610)
    #expect(size.height >= 36 && size.height <= 44)
  }
  #expect(requests == 0)
}

@Test(arguments: [false, true])
func shotBatchDeliveryRejectsReplacedDestinationBeforeEncoding(link: Bool) async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let manager = FileManager.default
  let chosen = sample.root.appendingPathComponent("chosen", isDirectory: true)
  let held = sample.root.appendingPathComponent("held", isDirectory: true)
  let substitute = sample.root.appendingPathComponent("substitute", isDirectory: true)
  try manager.createDirectory(at: chosen, withIntermediateDirectories: false)
  let destination = try ShelfImageDestination(chosen)
  try manager.moveItem(at: chosen, to: held)
  if link {
    try manager.createDirectory(at: substitute, withIntermediateDirectories: false)
    try manager.createSymbolicLink(at: chosen, withDestinationURL: substitute)
  } else {
    try manager.createDirectory(at: chosen, withIntermediateDirectories: false)
  }
  #expect(!destination.isCurrent)
  #expect(throws: ShelfImages.Failure.changed) { try ShelfImageStage(in: destination) }
  let batch = sample.batch
  let outputs: [ShotBatchDelivery.Output] = [
    .originals, .compressed(ShelfImages(format: .jpeg)), .longImage, .pdf,
  ]
  for output in outputs {
    await #expect(throws: ShelfImages.Failure.changed) {
      try await batch.export(output, to: destination)
    }
  }
  #expect(try manager.contentsOfDirectory(atPath: held.path).isEmpty)
  #expect(try manager.contentsOfDirectory(atPath: chosen.path).isEmpty)
  let retried = try await batch.export(.originals, to: ShelfImageDestination(held))
  #expect(retried.files.count == 2)
  #expect(try manager.contentsOfDirectory(atPath: chosen.path).isEmpty)
}

@MainActor @Test(arguments: ["jpeg", "pdf", "collage"])
func shotBatchDeliveryShelfPickerBindsDirectoryBeforeTaskStarts(kind: String) async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let job = ShelfImageJob()
  let files = [sample.tall, sample.wide]
  job.begin(files, shelf: Shelf(), output: kind == "jpeg" ? nil : (kind == "pdf" ? .pdf : .collage))
  job.options.format = .jpeg
  let manager = FileManager.default
  let chosen = sample.root.appendingPathComponent("chosen", isDirectory: true)
  let held = sample.root.appendingPathComponent("held", isDirectory: true)
  try manager.createDirectory(at: chosen, withIntermediateDirectories: false)
  job.start(chosen)
  // No suspension until after replacement. The job's main-actor task has not
  // run yet, just as when Finder renames a folder after chooser confirmation.
  try manager.moveItem(at: chosen, to: held)
  try manager.createDirectory(at: chosen, withIntermediateDirectories: false)
  await job.task?.value
  #expect(job.result == nil && job.message.contains("已变化"))
  #expect(job.inputs == files)
  #expect(try manager.contentsOfDirectory(atPath: held.path).isEmpty)
  #expect(try manager.contentsOfDirectory(atPath: chosen.path).isEmpty)
  job.start(held)
  await job.task?.value
  #expect(job.result != nil)
  #expect(try manager.contentsOfDirectory(atPath: held.path).count == 1)
  job.close()
}

@Test func shotBatchDeliveryRejectsRetargetedDirectoryAlias() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let manager = FileManager.default
  let first = sample.root.appendingPathComponent("first", isDirectory: true)
  let second = sample.root.appendingPathComponent("second", isDirectory: true)
  let alias = sample.root.appendingPathComponent("alias", isDirectory: true)
  try manager.createDirectory(at: first, withIntermediateDirectories: false)
  try manager.createDirectory(at: second, withIntermediateDirectories: false)
  try manager.createSymbolicLink(at: alias, withDestinationURL: first)
  let destination = try ShelfImageDestination(alias)
  try #require(destination.isCurrent)
  try manager.removeItem(at: alias)
  try manager.createSymbolicLink(at: alias, withDestinationURL: second)
  // Both directories still exist. Checking only the resolved path would miss
  // that the originally chosen alias now leads somewhere else.
  await #expect(throws: ShelfImages.Failure.changed) {
    try await sample.batch.export(.pdf, to: destination)
  }
  #expect(try manager.contentsOfDirectory(atPath: first.path).isEmpty)
  #expect(try manager.contentsOfDirectory(atPath: second.path).isEmpty)
}

@MainActor @Test func shotBatchDeliveryReceiptsSurviveClosingAndRebindByRevision() async throws {
  let sample = try DeliverySample()
  defer { sample.clean() }
  let files = [ShelfImageInput(sample.tall), ShelfImageInput(sample.wide)]
  let receipts = ShotBatchReceipts()
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  func newBar() -> ShotBatchDeliveryBar {
    ShotBatchDeliveryBar(files: files, accesses: [:], onBusy: { _ in }, report: { _ in },
      receipts: receipts, board: { board })
  }
  let original = board.clearContents()
  let result = try await sample.batch.export(.originals, to: sample.root)
  let before = try sample.names()
  let newer = board.clearContents()
  try #require(board.setString("用户刚复制的内容", forType: .string))
  do {
    let bar = newBar()
    bar.receipts.synchronize(files)
    bar.receipts.record(result)
    await #expect(throws: ShelfIntakeError.changed) {
      try await bar.receipts.copyPaths(.terminal, for: files, to: board, original: original)
    }
    #expect(board.string(forType: .string) == "用户刚复制的内容")
  }
  let reopened = newBar()
  reopened.receipts.synchronize(files)
  let pending = try #require(reopened.receipts.retry)
  #expect(pending == .terminal && reopened.receipts.saved?.url == result.url)
  let retried = try await reopened.receipts.copyPaths(pending, for: files, to: board, original: newer)
  #expect(retried.files == result.files && reopened.receipts.retry == nil)
  #expect(board.string(forType: .string)?.contains("001-截图.png' '/") == true)
  #expect(try sample.names() == before)
  receipts.synchronize(Array(files.reversed()))
  #expect(receipts.saved == nil && receipts.latest == nil)
  receipts.record(result)
  #expect(receipts.saved == nil)
  receipts.synchronize(files)
  receipts.record(result)
  let revision = board.changeCount
  try Data(contentsOf: sample.tall).write(to: sample.tall, options: .atomic)
  await #expect(throws: ShelfImages.Failure.sourceChanged) {
    try await receipts.copyPaths(.lines, for: files, to: board, original: revision)
  }
  #expect(receipts.saved == nil && receipts.retry == nil && board.changeCount == revision)
  let replacement = files.map { ShelfImageInput($0.url) }
  #expect(replacement != files)
  receipts.synchronize(replacement)
  receipts.record(result)
  #expect(receipts.latest == nil && receipts.saved == nil)
}
