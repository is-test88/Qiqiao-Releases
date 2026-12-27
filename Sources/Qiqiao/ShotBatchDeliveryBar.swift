import SwiftUI

struct ShotBatchDeliveryBar: View {
  let files: [ShelfImageInput]
  let accesses: [URL: ShelfAccess]
  let onBusy: (Bool) -> Void
  let report: (String) -> Void
  var receipts = ShotBatchReceipts()
  var board: () -> NSPasteboard = { .general }

  @State private var work: Task<Void, Never>?
  @State private var progress = ""
  @State private var compressed = false
  @State private var requested: (files: [ShelfImageInput], options: ShelfImages)?
  private var saved: ShotBatchDelivery.Receipt? { receipts.saved }

  var body: some View {
    HStack(spacing: 8) {
      if let work {
        ProgressView().controlSize(.small)
        Text(progress).font(.callout).monospacedDigit()
        Spacer()
        Button("取消") {
          progress = "正在取消…"
          work.cancel()
        }.keyboardShortcut(.cancelAction)
      } else if let retry = receipts.retry, let saved {
        Label("图片已保存，路径还未复制", systemImage: "folder.badge.checkmark")
          .font(.callout)
        Spacer()
        Button("在访达显示") { reveal(saved) }
        Button("返回") { receipts.dismissRetry() }
        Button("重试复制路径") { copyPaths(retry) }.buttonStyle(ClayButton(primary: true))
      } else {
        actions.disabled(files.isEmpty)
      }
    }
    .buttonStyle(ClayButton())
    .lineLimit(1).frame(maxWidth: .infinity, minHeight: 36)
    .onChange(of: files, initial: true) { previous, current in
      if previous != current {
        work?.cancel()
        requested = nil
        compressed = false
      }
      receipts.synchronize(current)
    }
    .onDisappear { requested = nil; work?.cancel() }
  }

  @ViewBuilder private var actions: some View {
    Button("复制图片", systemImage: "doc.on.doc") { copyImages() }
      .buttonStyle(ClayButton(primary: true))
      .panelHint("按列表顺序复制原尺寸图片，保留透明背景和遮挡")
    Button("导出 PDF", systemImage: "doc.richtext") { save(.pdf) }
      .panelHint("每张一页，按列表顺序导出")
    Button("压缩副本", systemImage: "arrow.down.right.and.arrow.up.left") {
      requested = nil
      compressed = true
    }.sheet(isPresented: $compressed, onDismiss: {
      // The folder picker must open after this sheet closes, for the selection that was measured.
      defer { requested = nil }
      guard let requested, requested.files == files else { return }
      save(.compressed(requested.options))
    }) {
      ShotCompressionPreview(delivery: delivery, cancel: { compressed = false }) { options in
        requested = (files, options)
        compressed = false
      }
    }.panelHint("先查看格式、文件大小与透明背景处理")
    // Conditional actions follow the fixed ones so changing the selection
    // cannot put a different command under a stationary pointer.
    if files.count > 1 {
      Button("拼长图", systemImage: "rectangle.portrait.on.rectangle.portrait") {
        save(.longImage)
      }.panelHint("按顺序居中竖拼，保留透明区域")
    }
    Spacer(minLength: 0)
    Menu {
      Button(saved == nil ? "保存原尺寸 PNG 副本…" : "另存原尺寸 PNG 副本…") { save(.originals) }
      Button(saved == nil ? "保存并复制路径（每行一条）…" : "复制已保存路径（每行一条）") {
        copyPaths(.lines)
      }
      Button(saved == nil ? "保存并复制路径（终端参数）…" : "复制已保存路径（终端参数）") {
        copyPaths(.terminal)
      }
      if let latest = receipts.latest {
        Divider()
        Button("在访达显示「\(latest.url.lastPathComponent)」") { reveal(latest) }
      }
    } label: {
      Text("更多")
    }.clayMenu().fixedSize().panelHint("保存原尺寸副本、复制文件路径或在访达显示")
  }

  private var delivery: ShotBatchDelivery { ShotBatchDelivery(files: files, accesses: accesses) }

  private func reveal(_ output: ShotBatchDelivery.Receipt) {
    NSWorkspace.shared.activateFileViewerSelecting([output.url])
  }

  private func perform(_ title: String, action: @escaping @MainActor () async throws -> Void) {
    guard !files.isEmpty, work == nil else { return }
    progress = title
    onBusy(true)
    work = Task {
      defer {
        work = nil
        onBusy(false)
      }
      do {
        try Task.checkCancellation()
        try await action()
      } catch {
        report(Self.message(for: error))
      }
    }
  }

  private func copyImages() {
    let target = board(), original = target.changeCount
    perform("正在准备图片…") {
      try await delivery.copyOriginals(to: target, original: original)
      report("已按顺序复制 \(files.count) 张原尺寸 PNG")
    }
  }

  private func copyPaths(_ format: ShotBatchDelivery.PathFormat) {
    guard saved != nil else { save(.originals, paths: format); return }
    let target = board(), original = target.changeCount
    perform("正在检查已保存的文件…") {
      try await publishPaths(format, target, original)
    }
  }

  private func publishPaths(
    _ format: ShotBatchDelivery.PathFormat, _ target: NSPasteboard, _ original: Int
  ) async throws {
    let receipt = try await receipts.copyPaths(format, for: files, to: target, original: original)
    let label = format == .lines ? "逐行路径" : "终端参数"
    report("已复制 \(receipt.files.count) 项\(label)")
  }

  private func save(_ output: ShotBatchDelivery.Output, paths: ShotBatchDelivery.PathFormat? = nil) {
    // Capture the clipboard revision before the modal chooser enters its nested run loop.
    let target = paths == nil ? nil : board()
    let original = target?.changeCount
    perform("准备导出…") {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.canCreateDirectories = true
      panel.level = .modalPanel
      panel.prompt = "保存到此处"
      switch output {
      case .longImage: panel.message = "按当前顺序拼为一张原尺寸 PNG，保留透明背景。"
      case .pdf: panel.message = "按当前顺序导出 PDF，每张图一页。"
      case .compressed: panel.message = "压缩副本将保存在新文件夹中，原图不变。"
      case .originals:
        panel.message = paths == nil
          ? "按当前顺序保存原尺寸 PNG 副本，重名自动编号。"
          : "先保存原尺寸 PNG，再复制本机路径。远程设备无法读取时，可改用原图或拖出。"
      }
      guard panel.runModal() == .OK, let folder = panel.url else { throw CancellationError() }
      let destination = try ShelfImageDestination(folder)
      if paths != nil { _ = try ShotBatchDelivery.checkedPath(destination.root) }
      let count = files.count
      progress = "正在导出 0 / \(count)"
      let result = try await delivery.export(output, to: destination) { done in
        await updateProgress(done, total: count)
      }
      receipts.record(result)
      if let paths, let target, let original {
        try await publishPaths(paths, target, original)
      } else {
        report("已保存到 \(result.url.path)")
      }
    }
  }

  private func updateProgress(_ done: Int, total: Int) {
    guard !Task.isCancelled else { return }
    progress = "正在导出 \(done) / \(total)"
  }

  fileprivate static func message(for error: Error) -> String {
    if error is CancellationError { return "已取消，本批截图已保留" }
    if let failure = error as? ShelfImages.Failure { return failure.rowMessage }
    if let failure = error as? ShotBatchDelivery.Failure { return failure.localizedDescription }
    if let failure = error as? ShelfIntakeError, failure == .changed { return "剪贴板已有新内容，未覆盖" }
    if case ShelfComposition.Failure.tooLarge = error { return "长图尺寸超限，请减少所选图片或改用 PDF" }
    return "操作失败，截图已保留。请检查访问权限和剩余空间后重试"
  }
}

private struct ShotCompressionPreview: View {
  let delivery: ShotBatchDelivery
  let cancel: () -> Void
  let save: (ShelfImages) -> Void
  private struct Settings: Hashable {
    var format = ShelfImages.Format.jpeg
    var edge = 1920
    var quality = 85
    var options: ShelfImages {
      ShelfImages(format: format, edge: edge == 0 ? nil : edge, quality: quality)
    }
  }

  @State private var settings = Settings()
  @State private var measured: Settings?
  @State private var summary = "正在计算体积…"

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("压缩副本").font(.headline)
      ClaySegments(values: ShelfImages.Format.allCases, selection: $settings.format) { $0.rawValue }
      HStack {
        Menu("最长边 " + (settings.edge == 0 ? "原尺寸" : "\(settings.edge) px")) {
          ForEach([1080, 1920, 2560, 0], id: \.self) { edge in
            Button(edge == 0 ? "原尺寸" : "\(edge) px") { settings.edge = edge }
          }
        }.clayMenu().fixedSize().help("小于所选尺寸的图片保持原大小")
        if settings.format != .png {
          Menu("质量 \(settings.quality)%") {
            ForEach([60, 75, 85, 95], id: \.self) { quality in
              Button("\(quality)%") { settings.quality = quality }
            }
          }.clayMenu().fixedSize()
        }
      }
      Text(settings.format == .png ? "保留透明背景" : "有损压缩，透明区域将变为白色")
        .font(.callout)
      Text(summary).monospacedDigit().font(.callout.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("取消", action: cancel).keyboardShortcut(.cancelAction)
        Button("保存副本…") { save(settings.options) }
          .buttonStyle(ClayButton(primary: true)).disabled(measured != settings)
      }
    }.frame(width: 306).padding(16)
      .task(id: settings) {
        let current = settings
        measured = nil
        summary = "正在计算体积…"
        do {
          try await Task.sleep(for: .milliseconds(120))
          let result = try await delivery.preview(current.options)
          try Task.checkCancellation()
          guard settings == current else { return }
          let before = ByteCountFormatter.string(fromByteCount: result.originalBytes, countStyle: .file)
          let after = ByteCountFormatter.string(fromByteCount: result.outputBytes, countStyle: .file)
          summary = before + " → " + after + (result.outputBytes >= result.originalBytes ? "（未变小）" : "")
          measured = current
        } catch {
          if !Task.isCancelled { summary = ShotBatchDeliveryBar.message(for: error) }
        }
      }
  }
}
