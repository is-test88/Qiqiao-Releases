import Vision

struct ImageReading: Sendable, Equatable, Codable {
  var text = ""
  var codes: [String] = []
  var issue: String?
  var empty: Bool { text.isEmpty && codes.isEmpty }

  enum Layout { case original, readable }

  static func words(_ image: CGImage, rows: Range<Double> = 0..<1, background: Bool = false,
                    layout: Layout = .original) throws -> String {
    let blocks = try recognize(image, rows: rows, background: background)
    // Do not reconcile numbers across resolutions with different cell orders.
    // Audits use the original Vision observations, without layout heuristics.
    let original = blocks.map(\.text).joined(separator: "\n")
    guard layout == .readable else { return original }
    if let table = tableRows(blocks) { return table }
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
      let reduced = try recognize(copy, rows: rows, background: background)
      let transform = CGAffineTransform(scaleX: CGFloat(w) / CGFloat(image.width), y: CGFloat(h) / CGFloat(image.height))
      guard tableRows(reduced) == nil, sameLines(blocks, reduced, transform: transform) else { return nil }
      return reduced.map(\.text).joined(separator: "\n")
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

  struct Block {
    let text: String
    let bounds: CGRect // pixels, bottom-left origin
  }

  static func sameLines(_ original: [Block], _ reduced: [Block], transform: CGAffineTransform) -> Bool {
    guard original.count == reduced.count else { return false }
    return zip(original, reduced).allSatisfy { a, b in
      let bounds = a.bounds.applying(transform)
      let tolerance = 0.4 * min(bounds.height, b.bounds.height)
      return tolerance > 0 && abs(bounds.midY - b.bounds.midY) <= tolerance
        && abs(bounds.minX - b.bounds.minX) <= tolerance && abs(bounds.maxX - b.bounds.maxX) <= tolerance
        && digits(a.text).map(\.count) == digits(b.text).map(\.count)
    }
  }

  /// Vision can interleave the columns of a table. Only regroup complete,
  /// separated rows with repeated numeric columns. Keep paragraphs, ragged
  /// cells and ambiguous layouts in their original order.
  static func tableRows(_ blocks: [Block]) -> String? {
    guard blocks.count >= 9, blocks.allSatisfy({ !$0.bounds.isEmpty && !$0.text.isEmpty
      && !$0.text.contains(where: { $0.isNewline || $0 == "\t" }) }) else { return nil }
    let ordered = blocks.sorted { $0.bounds.midY > $1.bounds.midY }
    var rows = [[Block]]()
    for block in ordered {
      if let anchor = rows.last?.first?.bounds {
        let height = min(block.bounds.height, anchor.height)
        if anchor.midY - block.bounds.midY <= 0.35 * height {
          rows[rows.count - 1].append(block)
          continue
        }
        guard anchor.minY >= block.bounds.maxY - 0.15 * height else { return nil }
      }
      rows.append([block])
    }
    guard rows.count >= 3, let columns = rows.first?.count, columns >= 3,
      rows.allSatisfy({ $0.count == columns }) else { return nil }
    var previousBottom: CGFloat?
    for i in rows.indices {
      rows[i].sort { $0.bounds.minX < $1.bounds.minX }
      if let previousBottom, rows[i].contains(where: { $0.bounds.maxY > previousBottom }) { return nil }
      previousBottom = rows[i].map(\.bounds.minY).min()
      for (left, right) in zip(rows[i], rows[i].dropFirst()) {
        guard right.bounds.minX - left.bounds.maxX >= 0.15 * min(left.bounds.height, right.bounds.height)
        else { return nil }
      }
    }
    // A pair of numbered lists has repeated number columns too. Require
    // a text header and adjacent numeric fields, including every data row.
    guard rows[0].allSatisfy({ $0.text.contains(where: \.isLetter) }) else { return nil }
    // Parallel directories may consist entirely of numbers. Repeated labels
    // or a persistent wide gutter between groups make the reading order
    // ambiguous. Keep the Vision order instead of interleaving the groups.
    let labels = rows[0].map { block in
      block.text.folding(options: [.caseInsensitive, .widthInsensitive],
                         locale: Locale(identifier: "en_US_POSIX"))
        .filter { $0.isLetter || $0.isNumber }
    }
    guard Set(labels).count == columns else { return nil }
    if columns >= 4 {
      for split in 2...(columns - 2) {
        let separated = rows.allSatisfy { row in
          func gap(_ index: Int) -> CGFloat {
            row[index].bounds.minX - row[index - 1].bounds.maxX
          }
          let height = max(row[split - 1].bounds.height, row[split].bounds.height)
          return gap(split) > 3 * max(height, gap(split - 1), gap(split + 1))
        }
        if separated { return nil }
      }
    }
    var previousNumeric = false, adjacentNumbers = false
    for column in 0..<columns {
      let first = rows[1][column].bounds
      for (index, row) in rows.enumerated() where index != 1 {
        let box = row[column].bounds
        let height = min(first.height, box.height)
        let shift = min(abs(first.minX - box.minX), abs(first.maxX - box.maxX), abs(first.midX - box.midX))
        if shift <= 1.5 * height { continue }
        // A shorter heading may be aligned by gaps instead of tab stops.
        guard index == 0, column > 0,
          abs((box.minX - row[column - 1].bounds.maxX) -
              (first.minX - rows[1][column - 1].bounds.maxX)) <= height else { return nil }
      }
      let numeric = rows.dropFirst().allSatisfy { row in
        let text = row[column].text
        return text.contains(where: \.isNumber) && !text.contains(where: \.isLetter)
      }
      if numeric && previousNumeric { adjacentNumbers = true }
      previousNumeric = numeric
    }
    guard adjacentNumbers else { return nil }
    return rows.map { $0.map(\.text).joined(separator: "\t") }.joined(separator: "\n")
  }

  private static func recognize(_ image: CGImage, rows: Range<Double>, background: Bool) throws -> [Block] {
    try Task.checkCancellation()
    let request = VNRecognizeTextRequest()
    request.preferBackgroundProcessing = background
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    try VNImageRequestHandler(cgImage: image).perform([request])
    try Task.checkCancellation()
    let pixels = CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height))
    return (request.results ?? []).compactMap { observation -> Block? in
      // Vision uses a bottom-left origin. Assign overlapping tiles by line center.
      guard rows.contains(1 - Double(observation.boundingBox.midY)),
        let text = observation.topCandidates(1).first?.string else { return nil }
      return Block(text: text, bounds: observation.boundingBox.applying(pixels))
    }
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
    do { reading.text = try words(image, layout: .readable) } catch { reading.issue = "文字识别失败" }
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
      { return ImageReading(issue: e.rowMessage) } catch { return ImageReading(issue: "无法读取图片") }
      let reading = try ClipImageReader.Inspection.shelf.perform(image).reading
      do { try file.verify() }
      catch let e as ShelfImages.Failure { return ImageReading(issue: e.rowMessage) }
      return reading
    }
    try Task.checkCancellation()
    return result
  }
}
