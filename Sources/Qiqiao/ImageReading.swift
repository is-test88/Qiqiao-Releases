import Vision

struct ImageReading: Sendable, Equatable {
  var text = ""
  var codes: [String] = []
  var issue: String?
  var empty: Bool { text.isEmpty && codes.isEmpty }

  static func words(_ image: CGImage) throws -> String {
    try Task.checkCancellation()
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    try VNImageRequestHandler(cgImage: image).perform([request])
    try Task.checkCancellation()
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
      separator: "\n")
  }
  private static func payloads(_ image: CGImage) throws -> [String] {
    try Task.checkCancellation()
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image).perform([request])
    try Task.checkCancellation()
    return (request.results ?? []).compactMap(\.payloadStringValue).filter { !$0.isEmpty }
  }
  @concurrent static func screenCodes(_ image: CGImage) async throws -> ImageReading {
    try await ReadingWorker.run { ImageReading(codes: try payloads(image)) }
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
      var reading = ImageReading()
      do { reading.text = try words(image) } catch { reading.issue = "文字识别失败" }
      do { reading.codes = try payloads(image) } catch {
        reading.issue = reading.issue == nil ? "二维码识别失败" : "识别失败，请换张图片重试"
      }
      do { try file.verify() }
      catch let e as ShelfImages.Failure { return ImageReading(issue: e.message) }
      return reading
    }
    try Task.checkCancellation()
    return result
  }
}
