import CoreImage
import Vision

enum ClipForeground {
  enum Failure: LocalizedError, Equatable {
    case tooLarge, noSubject, timedOut, processing

    var errorDescription: String? {
      switch self {
      case .tooLarge: "图片超过 5000 万像素，请缩小后重试。原图已保留。"
      case .noSubject: "未找到清晰主体，请换一张主体更突出的图片。原图已保留。"
      case .timedOut: "本机去背景超时，可稍后重试。原图已保留。"
      case .processing: "本机去背景失败，可稍后重试或更换图片。原图已保留。"
      }
    }
  }

  static func removeBackground(_ image: CGImage) async throws -> CGImage {
    try Task.checkCancellation()
    guard image.width > 0, image.height > 0, image.width <= 50_000_000 / image.height else {
      throw Failure.tooLarge
    }
    do {
      return try await ReadingWorker.run {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
          throw Failure.noSubject
        }
        let mask = try observation.generateScaledMaskForImage(
          forInstances: observation.allInstances, from: handler)
        return try apply(mask, to: image)
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch ReadingWorker.Failure.timedOut {
      throw Failure.timedOut
    } catch let failure as Failure {
      throw failure
    } catch {
      throw Failure.processing
    }
  }

  static func apply(_ mask: CVPixelBuffer, to image: CGImage) throws -> CGImage {
    guard CVPixelBufferGetWidth(mask) == image.width,
      CVPixelBufferGetHeight(mask) == image.height,
      let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { throw Failure.processing }

    // Treat mask samples as coverage, not color. Blending toward transparent black
    // multiplies existing alpha by coverage, including on antialiased edges.
    let source = CIImage(cgImage: image)
    let coverage = CIImage(cvPixelBuffer: mask, options: [.colorSpace: NSNull()])
    let result = source.applyingFilter(
      "CIBlendWithMask",
      parameters: [
        kCIInputMaskImageKey: coverage,
        kCIInputBackgroundImageKey: CIImage.clear.cropped(to: source.extent),
      ])
    let context = CIContext(options: [.cacheIntermediates: false])
    let peak = result.applyingFilter(
      "CIAreaMaximum",
      parameters: [
        kCIInputExtentKey: CIVector(cgRect: source.extent)
      ])
    var rgba = [UInt8](repeating: 0, count: 4)
    context.render(
      peak, toBitmap: &rgba, rowBytes: 4,
      bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: space)
    guard rgba[3] > 0 else { throw Failure.noSubject }
    guard
      let output = context.createCGImage(
        result, from: source.extent,
        format: .RGBA8, colorSpace: space, deferred: false)
    else { throw Failure.processing }
    return output
  }
}
