import SwiftUI

@MainActor @Observable final class ShelfImageJob {
  private var selection: [ShelfImageInput] = []
  private var names = ShelfFileNames()
  func displayName(for file: URL) -> String { names.title(file) }
  func locationHint(for file: URL) -> String { names.hint(file) }
  func displayMessage(for failure: ShelfImages.Failure) -> String {
    failure.displayMessage { filename in
      // A decoder may only report a basename. Never attribute the failure to
      // a different input if two folders contain that same name.
      let matches = selection.filter { $0.url.lastPathComponent == filename }
      return matches.count == 1 ? names.title(matches[0].url) : nil
    }
  }

  var inputs: [URL] { selection.map(\.url) }
  var count: Int { selection.count }
  var active: Bool { !selection.isEmpty }
  var composition = ShelfComposition()
  private(set) var composing = false
  var options = ShelfImages()
  var limit = ""
  private(set) var completed = 0
  private(set) var result: URL?
  private(set) var message = ""
  private(set) var task: Task<Void, Never>?
  private var scopes: [ShelfAccess] = []
  var running: Bool { task != nil }
  var valid: Bool { composing || limit.isEmpty || (1...50000).contains(Int(limit) ?? 0) }
  func begin(_ files: [URL], shelf: Shelf, output: ShelfComposition.Output? = nil) {
    guard !running, !files.isEmpty else { return }
    selection = files.map { shelf.accesses[$0]?.sealedShot ?? ShelfImageInput($0) }
    names = ShelfFileNames(files, accesses: shelf.accesses)
    composing = output != nil
    if let output { composition.output = output }
    scopes = files.compactMap { shelf.accesses[$0] }
    result = nil
    message = ""
    completed = 0
  }
  func move(_ file: URL, by delta: Int) {
    guard composing, !running, result == nil, delta == 1 || delta == -1,
      let i = selection.firstIndex(where: { $0.url == file }), selection.indices.contains(i + delta)
    else { return }
    selection.swapAt(i, i + delta)
  }
  func close() {
    guard !running else { return }
    selection = []
    names = ShelfFileNames()
    result = nil
    scopes = []
    message = ""
  }
  func pick() {
    guard valid, !running, active else { return }
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--workspace-export-check") { exit(160) }
    #endif
    let picker = NSOpenPanel()
    picker.canChooseFiles = false
    picker.canChooseDirectories = true
    picker.level = .floating
    picker.prompt = "导出到此处"
    picker.message = composing ? "将导出一个文件，重名时自动编号。" : "将新建“七巧图片”文件夹，重名时自动编号。"
    guard picker.runModal() == .OK, let folder = picker.url else { return }
    start(folder)
  }
  func start(_ folder: URL) {
    guard valid, !running, active, result == nil else { return }
    options.edge = Int(limit)
    message = ""
    completed = 0
    let destination: ShelfImageDestination
    do { destination = try ShelfImageDestination(folder) }
    catch {
      message = (error as? ShelfImages.Failure)?.message ?? "无法访问导出文件夹，请重新选择"
      return
    }
    task = Task { [selection, names, composing, composition, options] in
      defer { task = nil }
      do {
        let report: @Sendable (Int) async -> Void = { count in
          await self.advance(count)
        }
        if composing {
          result = try await composition.export(selection: selection, to: destination, progress: report)
        } else {
          result = try await options.export(selection: selection, to: destination, names: names, progress: report)
        }
        if let access = destination.access { scopes.append(access) }
      } catch is CancellationError {
        message = "已取消导出"
      } catch ShelfComposition.Failure.tooLarge {
        message = "拼图过大，请先缩小图片或减少张数"
      } catch let failure as ShelfImages.Failure {
        message = displayMessage(for: failure)
      } catch {
        message = "导出失败，请检查目标文件夹权限和可用空间"
      }
    }
  }
  private func advance(_ count: Int) { completed = count }
  func cancel() {
    message = "正在取消…"
    task?.cancel()
  }
}

struct ShelfImageControls: View {
  @Bindable var job: ShelfImageJob
  @FocusState private var editingSize: Bool

  private var title: String {
    guard job.composing else { return "转换格式" }
    return job.composition.output == .pdf ? "导出 PDF" : "拼图"
  }

  private var hint: String {
    if !job.valid { return "最长边请输入 1 到 50000 的整数，留空保留原尺寸" }
    if !job.message.isEmpty { return job.message }
    guard job.composing else { return "" }
    let format = job.composition.output == .pdf ? "每张图片一页" : "拼成一张 PNG"
    return format + (job.composition.preservesTransparency ? "，保留透明背景" : "，透明区域填白")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(title).font(WorkspaceType.section).accessibilityAddTraits(.isHeader)
        Spacer()
        if job.composing && job.result == nil && !job.running {
          compositionControls
        } else {
          Text("副本会移除位置和拍摄信息，原图不变")
            .font(.callout).foregroundStyle(Color.studioDetail)
        }
      }
      if job.running || job.result != nil {
        Spacer()
        status
        Spacer()
      } else {
        if !job.composing {
          outputOptions
        }
        ShelfImageList(job: job)
        HStack(spacing: 12) {
          if !hint.isEmpty {
            Text(hint).font(.callout)
              .lineLimit(2).truncationMode(.middle).help(hint)
          }
          Spacer()
          Button { job.close() } label: {
            Text("返回").padding(.horizontal, 4).frame(minHeight: 34)
          }
          Button {
            job.pick()
          } label: {
            Text("选择导出位置…").padding(.horizontal, 6)
              .frame(minHeight: 34)
          }.buttonStyle(ClayButton(primary: true)).fixedSize().disabled(!job.valid)
            .panelHint("导出静态图片副本，移除位置和拍摄信息，保留原图")
        }
      }
    }

    .padding(12)
  }

  private var outputOptions: some View {
    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
      GridRow {
        Text("格式")
        format
        Text(job.options.format == .png ? "保留透明背景" : "透明区域填白")
      }
      GridRow {
        Text("质量")
        if job.options.format == .png {
          Text("无损").frame(height: 31)
        } else {
          quality
        }
      }
      GridRow {
        Text("最长边")
        HStack(spacing: 10) { sizeControls }.help("按比例缩小，不放大。留空保留原尺寸。")
      }
    }
    .font(.callout)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 23).padding(.vertical, 14)
    .background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 9))
  }

  @ViewBuilder private var compositionControls: some View {
    if job.composition.output == .pdf {
      Text("纸张")
      ClaySegments(values: ShelfComposition.Paper.allCases, selection: $job.composition.paper)
      { $0.rawValue }.frame(width: 260).help("每页自动匹配图片的横竖方向")
    } else {
      ClaySegments(
        values: ShelfComposition.Layout.allCases, selection: $job.composition.layout
      ) { $0.rawValue }.frame(width: 218)
      Menu {
        ForEach([0, 4, 8, 16, 32], id: \.self) { gap in
          Button("\(gap) 像素") { job.composition.gap = gap }
        }
      } label: {
        Text("间距 \(job.composition.gap)").frame(minWidth: 44, alignment: .leading)
      }.clayMenu().fixedSize()
        .accessibilityLabel("图片间距 \(job.composition.gap) 像素")
    }
  }

  @ViewBuilder private var format: some View {
    ClaySegments(values: ShelfImages.Format.allCases, selection: $job.options.format) {
      $0.rawValue
    }.frame(width: 282)
  }

  @ViewBuilder private var sizeControls: some View {
    TextField("原尺寸", text: $job.limit).textFieldStyle(.plain).padding(.horizontal, 10).frame(
      width: 102, height: 30
    ).bed(10).focused($editingSize)
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(
        editingSize ? Color.honey : .clear, lineWidth: 1.5))
      .accessibilityLabel("最长边像素，留空保留原尺寸")
    Text("像素")
    Menu("预设") {
      Button("原尺寸") { job.limit = "" }
      ForEach([640, 1080, 1920, 2560, 3840], id: \.self) { size in
        Button("\(size) 像素") { job.limit = String(size) }
      }
    }.clayMenu().fixedSize()
  }

  @ViewBuilder private var quality: some View {
    ClaySegments(values: [60, 75, 85, 95, 100], selection: $job.options.quality) {
      "\($0)%"
    }.frame(width: 282)
  }

  @ViewBuilder private var status: some View {
    if let result = job.result {
      HStack {
        Label("已导出到「\(result.lastPathComponent)」", systemImage: "checkmark.circle.fill")
          .lineLimit(1).truncationMode(.middle).help(result.path)
        Spacer()
        Button("在访达显示") { NSWorkspace.shared.activateFileViewerSelecting([result]) }.fixedSize()
        Button("完成") { job.close() }.buttonStyle(ClayButton(primary: true)).fixedSize()
      }
    } else if job.running {
      ProgressView(value: Double(job.completed), total: Double(job.count))
      HStack {
        Text(job.message.isEmpty ? "已处理 \(job.completed) / \(job.count)" : job.message)
        Spacer()
        Button("取消导出") { job.cancel() }.disabled(job.task?.isCancelled == true)
      }
    }
  }
}

private struct ShelfImageList: View {
  let job: ShelfImageJob
  @FocusState private var focused: URL?

  var body: some View {
    ScrollViewReader { proxy in
      let inputs = job.inputs
      ClayScroll {
        LazyVStack(spacing: 6) {
          ForEach(Array(inputs.enumerated()), id: \.element) { i, file in
            let title = job.displayName(for: file)
            let name = Text(title).lineLimit(1).truncationMode(.middle)
              .frame(maxWidth: .infinity, alignment: .leading)
            Group {
              if job.composing && inputs.count > 1 {
                ShelfOrderRow(item: file, focus: $focused, title: title, index: i,
                  count: inputs.count, move: { step in
                    focused = file
                    job.move(file, by: step)
                  }) {
                  HStack(spacing: 12) {
                    Text("\(i + 1)").monospacedDigit().frame(minWidth: 20)
                    name
                  }.help(job.locationHint(for: file) + "\n选中后按 ↑ ↓ 排序")
                }
              } else {
                name.help(job.locationHint(for: file))
              }
            }.padding(.vertical, 6).padding(.horizontal, 9).id(file)
          }
        }
      }
      .background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 9))
      .onChange(of: inputs) { _, _ in
        if let focused { proxy.scrollTo(focused) }
      }
      .onChange(of: focused) { _, file in
        if let file { proxy.scrollTo(file) }
      }
    }
  }
}
