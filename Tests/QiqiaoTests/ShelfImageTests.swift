import AppKit
import Testing

@testable import Qiqiao

private struct ImageFixture {
  let dir: URL
  let file: URL
  let image: CGImage
  init() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    file = dir.appendingPathComponent("source.png")
    let c = try #require(
      CGContext(
        data: nil, width: 128, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.clear(CGRect(x: 0, y: 0, width: 128, height: 64))
    for i in 0..<64 {
      c.setFillColor(red: CGFloat(i % 2), green: 0, blue: 0, alpha: 1)
      c.fill(CGRect(x: 64 + i, y: 0, width: 1, height: 64))
    }
    image = try #require(c.makeImage())
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(
      to: file)
  }
  func clean() { try? FileManager.default.removeItem(at: dir) }
}

@Test @MainActor func shelfImageLabelsFollowContentWithoutExposingScratchNames() async throws {
  let fixture = try ImageFixture()
  defer { fixture.clean() }
  let bytes = try Data(contentsOf: fixture.file)
  let pasted = try ShelfAccess.materialize(.png(bytes))
  let files = [fixture.file, pasted.url]
  let shelf = Shelf(urls: files, accesses: [pasted.url: pasted.access])
  let job = ShelfImageJob()
  job.begin(files, shelf: shelf, output: .pdf)
  let title = job.displayName(for: pasted.url)
  #expect(!title.isEmpty && !title.contains(pasted.url.lastPathComponent))
  #expect(job.locationHint(for: pasted.url) == title)
  #expect(job.locationHint(for: fixture.file) == fixture.file.path)
  job.move(pasted.url, by: -1)
  #expect(job.inputs == [pasted.url, fixture.file])
  #expect(job.displayName(for: pasted.url) == title)
  let message = job.displayMessage(for: .input(pasted.url.lastPathComponent))
  #expect(message.contains(title) && !message.contains(pasted.url.lastPathComponent))
  job.close()
  job.begin(files, shelf: shelf)
  job.start(fixture.dir)
  await job.task?.value
  let folder = try #require(job.result)
  let output = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
  #expect(output == ["001-source.png", "002-\(title).png"])
  let real = fixture.dir.appendingPathComponent(pasted.url.lastPathComponent)
  #expect(ShelfFileNames([real]).title(real) == real.lastPathComponent)
  job.close()
  job.begin([fixture.file], shelf: shelf)
  #expect(job.displayName(for: fixture.file) == fixture.file.lastPathComponent)
}

@Test @MainActor func shelfUsesContentLabelsForOwnedFilesOnly() async throws {
  let fixture = try ImageFixture()
  defer { fixture.clean() }
  let bytes = try Data(contentsOf: fixture.file)
  var shelf = try await Model.temporaryShot(bytes)
  let shot = try #require(shelf.urls.first)
  let link = try #require(URL(string: "https://example.org/notes?draft=yes"))
  let text = try ShelfAccess.materialize(.text("会议记录"))
  let site = try ShelfAccess.materialize(.link(link))
  let paste = try ShelfAccess.materialize(.png(bytes))
  for item in [text, site, paste] {
    shelf.urls.append(item.url)
    shelf.accesses[item.url] = item.access
  }
  let original = fixture.dir.appendingPathComponent(shot.lastPathComponent)
  shelf.urls.append(original)
  let names = ShelfFileNames(shelf.urls, accesses: shelf.accesses)
  let titles = shelf.urls.map { names.rowTitle($0, content: shelf.accesses[$0]?.content) }
  #expect(titles == ["截图 1", "会议记录", "example.org", "图片 4", original.lastPathComponent])
  #expect(shelf.urls.map(names.title) == ["截图 1", "文字 2", "链接 3", "图片 4", original.lastPathComponent])
  #expect(names.hint(shot) == "截图 1" && names.stem(shot) == "截图 1")
  #expect(names.hint(original) == original.path)
  let job = ShelfImageJob()
  job.begin([shot, original], shelf: shelf)
  let ambiguous = ShelfImages.Failure.input(shot.lastPathComponent)
  #expect(job.displayMessage(for: ambiguous) == ambiguous.rowMessage)
}

@MainActor @Test func explicitShelfConversionChecksBytesEvenWhenTheExtensionIsMisleading() async throws {
  let fixture = try ImageFixture()
  defer { fixture.clean() }
  let file = fixture.dir.appendingPathComponent("照片.txt")
  try FileManager.default.copyItem(at: fixture.file, to: file)
  let model = Model()
  model.select(.shelf)
  model.shelf = Shelf(urls: [file])
  let request = ShelfMenuRequest(model: model, origin: model.deck.selected, selection: [file])
  #expect(!ShelfBrowser.imageBatch(request.files) && request.canTryImages(in: model.shelf))
  request.export(in: model, pending: false)
  model.imageJob.start(fixture.dir)
  await model.imageJob.task?.value
  let result = try #require(model.imageJob.result)
  let image = try await ImageTools.load(result.appendingPathComponent("001-照片.png"))
  #expect(image.width == fixture.image.width && image.height == fixture.image.height)
  model.imageJob.close()
  let text = try ShelfAccess.materialize(.text("plain"))
  model.shelf = Shelf(urls: [text.url], accesses: [text.url: text.access])
  let typed = ShelfMenuRequest(model: model, origin: model.deck.selected, selection: [text.url])
  #expect(!typed.canTryImages(in: model.shelf))
}

@Test func shelfAlphaQualityAndSize() async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  for format in ShelfImages.Format.allCases {
    let folder = try await ShelfImages(format: format, edge: 2048).export([f.file], to: f.dir)
    let image = try await ImageTools.load(
      folder.appendingPathComponent("001-source." + format.suffix))
    #expect(image.width == 128 && image.height == 64)
    let pixel = try #require(
      NSBitmapImageRep(cgImage: image).colorAt(x: 8, y: 8)?.usingColorSpace(.sRGB))
    if format == .png {
      #expect(pixel.alphaComponent == 0)
    } else {
      #expect(pixel.alphaComponent == 1)
      #expect(min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) > 0.95)
    }
  }
  let low = try await ShelfImages(format: .jpeg, quality: 60).export([f.file], to: f.dir)
  let high = try await ShelfImages(format: .jpeg, quality: 100).export([f.file], to: f.dir)
  let a = try Data(contentsOf: low.appendingPathComponent("001-source.jpg"))
  let b = try Data(contentsOf: high.appendingPathComponent("001-source.jpg"))
  #expect(a.count < b.count)
}

@Test func cancelledImageBatchLeavesNoOutput() async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let task = Task {
    try await ShelfImages().export([f.file, f.file], to: f.dir) { count in
      if count == 1 { withUnsafeCurrentTask { $0?.cancel() } }
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(try FileManager.default.contentsOfDirectory(atPath: f.dir.path) == ["source.png"])
}

@MainActor @Test func shelfImageJobLifecycle() async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let job = ShelfImageJob()
  job.begin([f.file], shelf: Shelf())
  job.limit = "0"
  job.start(f.dir)
  #expect(!job.running && !job.valid)
  job.limit = "64"
  job.start(f.dir)
  job.close()
  #expect(job.running && job.inputs == [f.file])
  await job.task?.value
  #expect(job.completed == 1 && !job.running)
  let result = try #require(job.result)
  let image = try await ImageTools.load(result.appendingPathComponent("001-source.png"))
  #expect(image.width == 64 && image.height == 32)
  job.close()
  #expect(job.inputs.isEmpty && job.result == nil)
}

@Test func shelfMultiPageRejected() async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let pages = f.dir.appendingPathComponent("pages.tif")
  let writer = try #require(
    CGImageDestinationCreateWithURL(pages as CFURL, "public.tiff" as CFString, 2, nil))
  CGImageDestinationAddImage(writer, f.image, nil)
  CGImageDestinationAddImage(writer, f.image, nil)
  #expect(CGImageDestinationFinalize(writer))
  await #expect(throws: ShelfImages.Failure.multiple("pages.tif")) {
    try await ShelfImages().export([pages], to: f.dir)
  }
}

@Test(arguments: ["batch", "pdf", "collage"])
func shelfExportCancellationLeavesUnrelatedFiles(kind: String) async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let parent = f.dir, source = f.file
  let job = Task {
    let intervene: @Sendable (Int) async -> Void = { count in
      guard count == 1 else { return }
      do {
        let stage = try #require(FileManager.default.contentsOfDirectory(at: parent,
          includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix(".七巧-") })
        try Data([42]).write(to: stage.appendingPathComponent("unrelated"), options: .withoutOverwriting)
      } catch { Issue.record(error) }
      withUnsafeCurrentTask { $0?.cancel() }
    }
    if kind == "batch" {
      return try await ShelfImages().export([source, source], to: parent, progress: intervene)
    }
    return try await ShelfComposition(output: kind == "pdf" ? .pdf : .collage)
      .export([source, source], to: parent, progress: intervene)
  }
  await #expect(throws: CancellationError.self) { try await job.value }
  let remaining = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
  let stage = try #require(remaining.first { $0.lastPathComponent.hasPrefix(".七巧-") })
  #expect(try FileManager.default.contentsOfDirectory(atPath: stage.path) == ["unrelated"])
  #expect(try Data(contentsOf: stage.appendingPathComponent("unrelated")) == Data([42]))
  #expect(remaining.count == 2)
}

@Test(arguments: ["batch", "pdf", "collage"], ["directory", "file", "extra"])
func shelfExportRejectsSubstitutedOutput(kind: String, change: String) async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let parent = f.dir, source = f.file
  let replacement = Data([41, 42])
  let saved = parent.appendingPathComponent("preserved")
  let interfere: @Sendable (Int) async -> Void = { count in
    guard count == 1 else { return }
    let fm = FileManager.default
    do {
      let stage = try #require(fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
        .first { $0.lastPathComponent.hasPrefix(".七巧-") })
      if change == "directory" {
        try fm.moveItem(at: stage, to: saved)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
      }
      if change == "file" {
        let item = try #require(fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil).first)
        try replacement.write(to: item, options: .atomic)
      } else {
        try replacement.write(to: stage.appendingPathComponent("other"), options: .withoutOverwriting)
      }
    } catch { Issue.record(error) }
  }
  await #expect(throws: ShelfImages.Failure.changed) {
    if kind == "batch" {
      _ = try await ShelfImages().export([source], to: parent, progress: interfere)
    } else {
      _ = try await ShelfComposition(output: kind == "pdf" ? .pdf : .collage)
        .export([source], to: parent, progress: interfere)
    }
  }
  let fm = FileManager.default
  let remaining = try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
  #expect(!remaining.contains { $0.lastPathComponent.hasPrefix("七巧") })
  let stage = try #require(remaining.first { $0.lastPathComponent.hasPrefix(".七巧-") })
  let contents = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
  #expect(contents.count == 1)
  let kept = try #require(contents.first)
  #expect(try Data(contentsOf: kept) == replacement)
}

@MainActor @Test(arguments: ["batch", "pdf", "collage"])
func shelfImageSelectionCannotSwitchSourceWhilePicking(kind: String) async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let job = ShelfImageJob()
  job.begin([f.file], shelf: Shelf(), output: kind == "batch" ? nil : (kind == "pdf" ? .pdf : .collage))
  let swapped = try #require(
    NSBitmapImageRep(cgImage: f.image).representation(using: .jpeg, properties: [:]))
  try swapped.write(to: f.file, options: .atomic)
  job.start(f.dir)
  await job.task?.value
  #expect(job.result == nil && job.message.contains("重新选择"))
  #expect(try FileManager.default.contentsOfDirectory(atPath: f.dir.path) == ["source.png"])
  #expect(try Data(contentsOf: f.file) == swapped)
  job.close()
  job.begin([f.file], shelf: Shelf())
  job.start(f.dir)
  await job.task?.value
  #expect(job.result != nil)
}

@Test(arguments: ["batch", "pdf", "collage"], ["pending", "finished", "inPlace"])
func shelfImageRejectsChangedSourceDuringBatch(kind: String, change: String) async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let parent = f.dir, first = f.file, second = parent.appendingPathComponent("second.png")
  try FileManager.default.copyItem(at: first, to: second)
  let replaced = change == "finished" ? first : second
  let swapped = try #require(
    NSBitmapImageRep(cgImage: f.image).representation(using: .jpeg, properties: [:]))
  let replace: @Sendable (Int) async -> Void = { count in
    guard count == 1 else { return }
    do { try swapped.write(to: replaced, options: change == "inPlace" ? [] : .atomic) }
    catch { Issue.record(error) }
  }
  do {
    if kind == "batch" {
      _ = try await ShelfImages().export([first, second], to: parent, progress: replace)
    } else {
      _ = try await ShelfComposition(output: kind == "pdf" ? .pdf : .collage)
        .export([first, second], to: parent, progress: replace)
    }
    Issue.record("导出期间原图变化，仍然发布了结果")
  } catch let failure as ShelfImages.Failure {
    #expect(failure.message.contains("重新选择"))
  }
  #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted() == ["second.png", "source.png"])
  #expect(try Data(contentsOf: replaced) == swapped)
}

@MainActor @Test func shelfReadingCannotRecognizeReplacement() async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let session = ReadingSession()
  session.begin([f.file], shelf: Shelf())
  // Rewrite before the main-actor task can begin decoding the queued image.
  let data = try Data(contentsOf: f.file)
  try data.write(to: f.file, options: .atomic)
  await session.task?.value
  let result = try #require(session.rows.first?.value)
  #expect(result.empty && result.issue?.contains("重新选择") == true)
  #expect(session.textBatch.combined.isEmpty)
}

@Test(arguments: ["batch", "pdf", "collage"])
func shelfExportStopsAfterParentRenameWithoutTouchingReplacement(kind: String) async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let fm = FileManager.default
  let out = f.dir.appendingPathComponent("out", isDirectory: true)
  let moved = f.dir.appendingPathComponent("moved", isDirectory: true)
  try fm.createDirectory(at: out, withIntermediateDirectories: false)
  let change: @Sendable (Int) async -> Void = { _ in
    let fm = FileManager.default
    do {
      let stage = try #require(fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first)
      try fm.moveItem(at: out, to: moved)
      try fm.createDirectory(at: stage, withIntermediateDirectories: true)
      try Data([5]).write(to: stage.appendingPathComponent("other"), options: .withoutOverwriting)
    } catch { Issue.record(error) }
  }
  await #expect(throws: ShelfImages.Failure.changed) {
    if kind == "batch" {
      _ = try await ShelfImages().export([f.file], to: out, progress: change)
    } else {
      _ = try await ShelfComposition(output: kind == "pdf" ? .pdf : .collage)
        .export([f.file], to: out, progress: change)
    }
  }
  #expect(try fm.contentsOfDirectory(atPath: moved.path).isEmpty)
  let replacement = try fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
  #expect(replacement.count == 1)
  let stage = try #require(replacement.first)
  #expect(try Data(contentsOf: stage.appendingPathComponent("other")) == Data([5]))
}

@Test(arguments: ["batch", "pdf", "collage"])
func shelfExportToDropFolderRespectsDanglingNames(kind: String) async throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let fm = FileManager.default
  let out = f.dir.appendingPathComponent("out", isDirectory: true)
  try fm.createDirectory(at: out, withIntermediateDirectories: false)
  let missing = f.dir.appendingPathComponent("absent")
  let stem = kind == "batch" ? "七巧图片" : (kind == "pdf" ? "七巧文档" : "七巧拼图")
  let ext = kind == "batch" ? "" : (kind == "pdf" ? ".pdf" : ".png")
  let link = out.appendingPathComponent(stem + ext)
  try fm.createSymbolicLink(at: link, withDestinationURL: missing)
  try fm.setAttributes([.posixPermissions: 0o300], ofItemAtPath: out.path)
  defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: out.path) }
  #expect(!fm.isReadableFile(atPath: out.path))
  let result: URL
  if kind == "batch" {
    result = try await ShelfImages().export([f.file], to: out)
  } else {
    result = try await ShelfComposition(output: kind == "pdf" ? .pdf : .collage)
      .export([f.file], to: out)
  }
  #expect(result.lastPathComponent == stem + " 2" + ext)
  #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == missing.path)
  #expect(!fm.fileExists(atPath: missing.path))
  #expect(fm.fileExists(atPath: result.path))
}

@Test func shelfStageDoesNotRemoveAnEmptyReplacement() throws {
  let f = try ImageFixture()
  defer { f.clean() }
  let fm = FileManager.default
  let moved = f.dir.appendingPathComponent("original-stage")
  func substitute() throws -> URL {
    let stage = try ShelfImageStage(in: f.dir)
    try stage.write(Data([3]), as: "one")
    let name = try #require(fm.contentsOfDirectory(at: f.dir, includingPropertiesForKeys: nil)
      .first { $0.lastPathComponent.hasPrefix(".七巧-") })
    try fm.moveItem(at: name, to: moved)
    try fm.createDirectory(at: name, withIntermediateDirectories: false)
    #expect(throws: ShelfImages.Failure.changed) { try stage.publish(stem: "output") }
    return name
  }
  let replacement = try substitute()
  #expect(try fm.contentsOfDirectory(atPath: moved.path).isEmpty)
  #expect(try fm.contentsOfDirectory(atPath: replacement.path).isEmpty)
}
