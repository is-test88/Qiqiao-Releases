import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// A snapshot of one ordered selection. Keep the original file revisions and the
/// temporary-file owners alive through the chooser, encoder and pasteboard commit.
struct ShotBatchDelivery: Sendable {
  enum Output: Sendable {
    case originals, longImage, pdf, compressed(ShelfImages)
  }
  enum PathFormat: Sendable { case lines, terminal }
  enum Failure: LocalizedError, Equatable {
    case largeCopy, unsafePath, changedOutput, published(URL)

    var errorDescription: String? {
      switch self {
      case .largeCopy: "图片较大，请分批复制或直接拖出。"
      case .unsafePath: "路径含换行或控制字符，请选用其他文件夹。"
      case .changedOutput: "已保存的文件已变化或无法读取，请检查文件或重新保存。"
      case .published(let url): "已写入「\(url.lastPathComponent)」，但未通过回读检查。请先在访达核对。"
      }
    }
  }

  private let files: [ShelfImageInput]
  private let scopes: [ShelfAccess]

  init(files: [ShelfImageInput], accesses: [URL: ShelfAccess] = [:]) {
    self.files = files
    scopes = files.compactMap { accesses[$0.url] }
  }

  static func checkedPath(_ file: URL) throws -> String {
    let path = file.path
    guard path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
      throw Failure.unsafePath
    }
    return path
  }

  struct Receipt: Sendable {
    let url: URL
    var files: [URL] { entries.map(\.url) }
    let selection: [ShelfImageInput]
    let isOriginal: Bool
    fileprivate let entries: [ShelfImageInput]
    fileprivate let scope: ShelfAccess?

    fileprivate static func canRead(_ file: URL) -> Bool {
      let descriptor = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
      guard descriptor >= 0 else { return false }
      defer { close(descriptor) }
      var info = stat(), byte: UInt8 = 0
      return fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        && pread(descriptor, &byte, 1, 0) == 1
    }

    // Saving and copying are separate commit points. A retry reopens the exact
    // published files, never creates a second folder or copies a temporary URL.
    @concurrent private func paths(_ format: PathFormat) async throws -> String {
      defer { withExtendedLifetime(scope) {} }
      var paths: [String] = []
      for entry in entries {
        try Task.checkCancellation()
        let file = entry.url
        guard !ShelfLink.referencesPromise(file), !ShelfScratch.isTemporary(file) else {
          throw Failure.changedOutput
        }
        let path = try ShotBatchDelivery.checkedPath(file)
        try entry.verify()
        guard Self.canRead(file) else { throw Failure.changedOutput }
        switch format {
        case .lines: paths.append(path)
        case .terminal: paths.append("'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'")
        }
      }
      return paths.joined(separator: format == .lines ? "\n" : " ")
    }

    @MainActor @discardableResult
    func copyPaths(
      _ format: PathFormat, to board: NSPasteboard, original: Int,
      beforeCommit: () throws -> Void = {}
    ) async throws -> Int {
      guard board.changeCount == original else { throw ShelfIntakeError.changed }
      let text: String
      do { text = try await paths(format) }
      catch is ShelfImages.Failure { throw Failure.changedOutput }
      try beforeCommit()
      // Selection checks may resume on a later main-actor turn. Verify the
      // revisions again immediately before changing the clipboard.
      do { for entry in entries { try entry.verify() } }
      catch is ShelfImages.Failure { throw Failure.changedOutput }
      return try ShelfTextPayload(text: text, rtf: nil).publish(to: board, original: original)
    }
  }

  private func checkSelection() throws {
    try Task.checkCancellation()
    guard !files.isEmpty else { throw ShelfImages.Failure.configuration }
    // The batch receives flattened, single-frame PNGs from ShotBatch. Never
    // silently treat a renamed document, animation or a preview as that output.
    for input in files {
      try autoreleasepool {
        // For the scanline profile, the actual operation verifies every CRC,
        // pixel row and the exact trailer before committing any output.
        if try PNGStripSource(rgbCapture: input) != nil { return }
        let (source, _) = try ShelfImages.inspect(input)
        guard CGImageSourceGetType(source) as String? == UTType.png.identifier,
          CGImageSourceGetStatus(source) == .statusComplete
        else { throw ShelfImages.Failure.input(input.url.lastPathComponent) }
      }
    }
  }

  private func originalPNG(_ input: ShelfImageInput) throws -> Data {
    if let strips = try PNGStripSource(rgbCapture: input) {
      do { return try strips.sanitizedPNG(preservingDepth: true) }
      catch PNGStripSource.Failure.unsupported { /* A foreign profile or metadata requires a complete rebuild. */ }
    }
    return try Flatten.encodePNG(ShelfImages.capturePixels(input))
  }

  // A paste must publish all images atomically. For a large selection,
  // let clean pages be evicted before AppKit copies each item. Never map a
  // path the user (or another process) can edit, truncate, or replace.
  private func clipboardPNG(_ input: ShelfImageInput, remaining: Int, scratchBudget: UInt64) throws -> Data {
    guard (input.byteCount ?? 0) >= 512 * 1024, let source = try PNGStripSource(rgbCapture: input)
    else { return try originalPNG(input) }
    guard remaining > 0 else { throw Failure.largeCopy }
    do {
      return try ImageWriteStream.optionalScratch(budget: min(UInt64(remaining), scratchBudget)) { stream in
        try source.sanitizedPNG(preservingDepth: true) { bytes in
          guard bytes.count <= remaining - Int(stream.count) else { throw Failure.largeCopy }
          try stream.appendToScratch(bytes)
        }
        return try stream.mappedSnapshot(allowingSave: false)
      } ?? originalPNG(input)
    } catch PNGStripSource.Failure.unsupported {
      return try Flatten.encodePNG(ShelfImages.capturePixels(input))
    }
  }

  @concurrent func originals(scratchBudget: UInt64 = .max) async throws -> [Data] {
    defer { withExtendedLifetime(scopes) {} }
    try checkSelection()
    var remaining = 128 * 1024 * 1024
    let images = try files.map { file in
      try autoreleasepool {
        let png = try clipboardPNG(file, remaining: remaining, scratchBudget: scratchBudget)
        guard png.count <= remaining else { throw Failure.largeCopy }
        remaining -= png.count
        return png
      }
    }
    for input in files { try input.verify() }
    return images
  }

  @MainActor @discardableResult
  func copyOriginals(to board: NSPasteboard, original: Int) async throws -> Int {
    guard board.changeCount == original else { throw ShelfIntakeError.changed }
    let pngs = try await originals()
    let items = try pngs.map { png in
      let item = NSPasteboardItem()
      guard Clip.put(png, as: .png, on: item) else { throw CocoaError(.fileWriteUnknown) }
      return item
    }
    try Task.checkCancellation()
    guard board.changeCount == original else { throw ShelfIntakeError.changed }
    let version = board.clearContents()
    guard board.writeObjects(items), board.changeCount == version else { throw ShelfIntakeError.changed }
    return version
  }

  struct Preview: Sendable {
    let originalBytes: Int64
    let outputBytes: Int64
  }

  /// Measure real encoded sizes one image at a time. No extra full-batch cache
  /// or files survive a dismissed popover.
  @concurrent func preview(_ options: ShelfImages) async throws -> Preview {
    defer { withExtendedLifetime(scopes) {} }
    try checkSelection()
    var before: Int64 = 0
    var after: Int64 = 0
    for input in files {
      try autoreleasepool {
        guard let bytes = try input.url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
          throw ShelfImages.Failure.sourceChanged
        }
        before += Int64(bytes)
        // Estimate from the exact export encoder. A preview has no reason to
        // retain even a single encoded image once its bytes have been counted.
        try options.render(input, capture: true) { after += Int64($0.count) }
      }
    }
    for input in files { try input.verify() }
    return Preview(originalBytes: before, outputBytes: after)
  }

  @concurrent func export(
    _ output: Output, to folder: URL, progress: @Sendable (Int) async -> Void = { _ in }
  ) async throws -> Receipt {
    try await export(output, to: ShelfImageDestination(folder), progress: progress)
  }

  @concurrent func export(
    _ output: Output, to destination: ShelfImageDestination,
    progress: @Sendable (Int) async -> Void = { _ in }
  ) async throws -> Receipt {
    defer { withExtendedLifetime(scopes) {} }
    guard destination.isCurrent else { throw ShelfImages.Failure.changed }
    try checkSelection()
    let scope = destination.access, folder = destination.root
    guard !ShelfScratch.isTemporary(folder), !ShelfLink.referencesPromise(folder)
    else { throw ShelfImages.Failure.configuration }
    switch output {
    case .longImage, .pdf:
      let composition: ShelfComposition
      if case .longImage = output {
        guard files.count > 1 else { throw ShelfImages.Failure.configuration }
        composition = ShelfComposition(output: .collage, preservesTransparency: true)
      } else {
        composition = ShelfComposition(output: .pdf, preservesTransparency: true)
      }
      let entry = try await composition.published(selection: files, to: destination, progress: progress)
      // Carry the fd-verified revision into the receipt. A replacement at
      // the same name after publication must never become a trusted snapshot.
      guard Receipt.canRead(entry.url), entry == ShelfImageInput(entry.url) else { throw Failure.published(entry.url) }
      return Receipt(url: entry.url, selection: files, isOriginal: false, entries: [entry], scope: scope)
    case .originals, .compressed:
      let options: ShelfImages?
      if case .compressed(let settings) = output { options = settings } else { options = nil }
      let stage = try ShelfImageStage(in: destination)
      var revisions: [(String, ShelfRelocation)] = []
      for (index, input) in files.enumerated() {
        try Task.checkCancellation()
        let name = String(format: "%03d", index + 1) + "-截图." + (options?.format.suffix ?? "png")
        if let options {
          try await stage.streamFile(name) { sink in
            try autoreleasepool {
              try options.render(input, capture: true, write: sink.write(contentsOf:))
            }
          }
        } else {
          do {
            try await stage.streamFile(name) { sink in
              try autoreleasepool {
                guard let strips = try PNGStripSource(rgbCapture: input) else { throw PNGStripSource.Failure.unsupported }
                try strips.sanitizedPNG(preservingDepth: true, write: sink.write(contentsOf:))
              }
            }
          } catch PNGStripSource.Failure.unsupported {
            // A trailing ancillary chunk may be found after the first IDAT
            // was emitted. streamFile has already discarded the partial file.
            try autoreleasepool {
              try stage.write(Flatten.encodePNG(ShelfImages.capturePixels(input)), as: name)
            }
          }
        }
        try autoreleasepool {
          let staged = try stage.verifiedFile(name)
          let revision = try ShelfRelocation(staged)
          revisions.append((name, revision))
        }
        await progress(index + 1)
      }
      for input in files { try input.verify() }
      let url = try stage.publish(stem: "七巧截图")
      // A late cancellation cannot undo an already published folder. Complete
      // the identity check and return its receipt so the UI can resume copying.
      let entries = try revisions.map { name, revision in
        let file = url.appendingPathComponent(name)
        let snapshot = ShelfImageInput(file)
        guard revision.matchesFile(file), Receipt.canRead(file)
        else { throw Failure.published(url) }
        return snapshot
      }
      return Receipt(url: url, selection: files, isOriginal: options == nil, entries: entries, scope: scope)
    }
  }
}
