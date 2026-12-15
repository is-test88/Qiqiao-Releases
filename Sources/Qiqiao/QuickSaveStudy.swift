#if PREVIEW_FIXTURES
  import AppKit

  @MainActor enum QuickSaveStudy {
    private enum Failure: Error {
      case image, destination, damagedBookmarkAccepted, unexpectedFiles, readback
    }

    private static func png(width: Int) throws -> Data {
      guard
        let context = CGContext(
          data: nil, width: width, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw Failure.image }
      context.setFillColor(red: 0.95, green: 0.4, blue: 0.1, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: width, height: 24))
      guard let image = context.makeImage(),
        let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
      else { throw Failure.image }
      return data
    }

    static func verify() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let fm = FileManager.default
      let folder = fm.temporaryDirectory.appendingPathComponent("快存 " + UUID().uuidString)
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: folder) }
      let bookmark = try QuickFolder.bookmark(folder)
      let stem = "七巧 截图"
      let first = try png(width: 32)
      let second = try png(width: 48)
      let original = try await QuickFolder.save(
        first, bookmark: bookmark, stem: stem, suffix: "png")
      let copy = try await QuickFolder.save(second, bookmark: bookmark, stem: stem, suffix: "png")
      guard original.lastPathComponent == stem + ".png", copy.lastPathComponent == stem + " 2.png",
        [original, copy].allSatisfy({
          $0.resolvingSymlinksInPath().deletingLastPathComponent().path
            == folder.resolvingSymlinksInPath().path
        })
      else { throw Failure.destination }

      // Check the final directory and both original payloads after the failed write.
      let invalid = Data("invalid-bookmark".utf8)
      do {
        _ = try await QuickFolder.save(first, bookmark: invalid, stem: "不得写入", suffix: "png")
        throw Failure.damagedBookmarkAccepted
      } catch let failure as Failure { throw failure } catch { try Task.checkCancellation() }
      let files = try fm.contentsOfDirectory(atPath: folder.path)
      guard Set(files) == [original.lastPathComponent, copy.lastPathComponent]
      else { throw Failure.unexpectedFiles }
      for (url, expected, width) in [(original, first, 32), (copy, second, 48)] {
        let bytes = try Data(contentsOf: url)
        guard bytes == expected, let image = NSBitmapImageRep(data: bytes),
          image.pixelsWide == width, image.pixelsHigh == 24
        else { throw Failure.readback }
      }
      print(
        "quick-save sandbox=1 bookmark=1 png=2 collision=renamed originals=preserved damaged=blocked"
      )
    }
  }
#endif
