import Vision

struct ImageReading: Sendable, Equatable, Codable {
  var text = ""
  var codes: [String] = []
  var issue: String?
  var empty: Bool { text.isEmpty && codes.isEmpty }

  static func words(_ image: CGImage, rows: Range<Double> = 0..<1, background: Bool = false) throws -> String {
    let original = try recognize(image, rows: rows, background: background)
    // Vision sometimes confuses digits in dense Retina captures. Keep the
    // original layout and spelling, and only reconcile independent digit runs.
    guard image.width >= 800, image.height >= 800,
      image.width <= 12_000_000 / image.height,
      original.split(whereSeparator: { !$0.isNumber }).lazy.filter({ $0.count >= 4 }).prefix(4).count == 4
    else { return original }
    func reduced(_ scale: Double) throws -> String? {
      try Task.checkCancellation()
      let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
      guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      context.interpolationQuality = .high
      context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      guard let copy = context.makeImage() else { return nil }
      return try recognize(copy, rows: rows, background: background)
    }
    do {
      guard let first = try reduced(0.75),
        digits(original) != digits(first), let second = try reduced(0.5) else { return original }
      return reconcileDigits(original, first, second)
    } catch {
      try Task.checkCancellation()
      return original
    }
  }

  private static func digits(_ text: String) -> [Substring] {
    text.split { !$0.isASCII || !$0.isNumber }
  }

  static func reconcileDigits(_ original: String, _ first: String, _ second: String) -> String {
    let runs = digits(original), a = digits(first), b = digits(second)
    guard runs.count == a.count, a == b, zip(runs, a).allSatisfy({ $0.count == $1.count })
    else { return original }
    var output = ""
    var start = original.startIndex
    for (run, replacement) in zip(runs, a) where run.count >= 4 && run != replacement {
      guard zip(run, replacement).filter({ $0 != $1 }).count == 1 else { continue }
      output += original[start..<run.startIndex]
      output += replacement
      start = run.endIndex
    }
    output += original[start...]
    return output
  }

  private static func recognize(_ image: CGImage, rows: Range<Double>, background: Bool) throws -> String {
    try Task.checkCancellation()
    let request = VNRecognizeTextRequest()
    request.preferBackgroundProcessing = background
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    try VNImageRequestHandler(cgImage: image).perform([request])
    try Task.checkCancellation()
    return (request.results ?? []).compactMap { observation -> String? in
      // Vision uses a bottom-left origin. Assign overlapping tiles by line center.
      guard rows.contains(1 - Double(observation.boundingBox.midY)) else { return nil }
      return observation.topCandidates(1).first?.string
    }.joined(
      separator: "\n")
  }
  static func payloads(_ image: CGImage) throws -> [String] {
    try Task.checkCancellation()
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image).perform([request])
    try Task.checkCancellation()
    return (request.results ?? []).compactMap(\.payloadStringValue).filter { !$0.isEmpty }
  }
  @concurrent static func screenCodes(_ image: CGImage) async throws -> ImageReading {
    try await ReadingWorker.run { try ClipImageReader.Inspection.codes.perform(image).reading }
  }
  static func shelfReading(_ image: CGImage) -> ImageReading {
    var reading = ImageReading()
    do { reading.text = try words(image) } catch { reading.issue = "文字识别失败" }
    do { reading.codes = try payloads(image) } catch {
      reading.issue = reading.issue == nil ? "二维码识别失败" : "识别失败，请换张图片重试"
    }
    return reading
  }
  @concurrent static func read(_ file: URL) async throws -> ImageReading {
    try await read(ShelfImageInput(file))
  }
  @concurrent static func read(_ file: ShelfImageInput) async throws -> ImageReading {
    try Task.checkCancellation()
    let result = try await ReadingWorker.run { () -> ImageReading in
      let image: CGImage
      do { image = try ShelfImages(format: .jpeg).pixels(file) } catch let e as ShelfImages.Failure
      { return ImageReading(issue: e.message) } catch { return ImageReading(issue: "无法读取图片") }
      let reading = try ClipImageReader.Inspection.shelf.perform(image).reading
      do { try file.verify() }
      catch let e as ShelfImages.Failure { return ImageReading(issue: e.message) }
      return reading
    }
    try Task.checkCancellation()
    return result
  }
}
