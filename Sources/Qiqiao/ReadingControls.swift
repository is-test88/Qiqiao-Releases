import SwiftUI

@MainActor @Observable final class ReadingSession {
  struct Row: Identifiable {
    let id = UUID()
    let name: String
    let value: ImageReading
  }
  private(set) var rows: [Row] = []
  private(set) var total = 0
  private(set) var task: Task<Void, Never>?
  private(set) var copying = false
  var active: Bool { total > 0 }
  struct TextBatch {
    let items: [String]
    var combined: String { items.joined(separator: "\n\n") }
  }
  var textBatch: TextBatch { TextBatch(items: rows.map(\.value.text).filter { !$0.isEmpty }) }
  func close() {
    task?.cancel()
    task = nil
    rows = []
    total = 0
    copying = false
  }
  func show(_ values: [Row]) {
    close()
    rows = values
    total = values.count
  }
  func scan(
    _ image: CGImage, qr: Bool, board: NSPasteboard, original: Int? = nil,
    notice: @escaping (String) -> Void
  ) {
    close()
    total = 1
    copying = !qr
    let original = original ?? board.changeCount
    task = Task {
      do {
        if qr {
          let result = try await ImageReading.screenCodes(image)
          try Task.checkCancellation()
          if !result.empty {
            rows = [.init(name: "框选区域", value: result)]
            task = nil
            return
          }
          notice("没有识别到二维码，请框选完整图案")
        } else {
          let message = try await Capture.copyText(image, board: board, original: original)
          try Task.checkCancellation()
          notice(message)
        }
      } catch {
        guard !Task.isCancelled else { return }
        notice(error is ReadingWorker.Failure ? "识别超时，请稍后重试" : "识别失败，请重新选取清晰的区域")
      }
      if !Task.isCancelled { close() }
    }
  }
  func begin(
    _ files: [URL], shelf: Shelf,
    read: @escaping @Sendable (ShelfImageInput) async throws -> ImageReading = ImageReading.read
  ) {
    close()
    guard !files.isEmpty else { return }
    total = files.count
    let inputs = files.map { (ShelfImageInput($0), shelf.accesses[$0]?.content?.title) }
    let scopes = files.compactMap { shelf.accesses[$0] }
    task = Task {
      defer { withExtendedLifetime(scopes) {} }
      for (file, title) in inputs {
        guard !Task.isCancelled else { return }
        var value: ImageReading
        do { value = try await read(file) } catch is ReadingWorker.Failure {
          value = ImageReading(issue: "本机识别超时，请稍后重试")
        } catch { value = ImageReading(issue: "未能识别，请检查文件与访问权限") }
        guard !Task.isCancelled else { return }
        let filename = file.url.lastPathComponent
        // The row title already identifies the item. Omit any duplicate backing filename.
        let suffix = " · " + filename
        if let issue = value.issue, issue.hasSuffix(suffix) {
          value.issue = String(issue.dropLast(suffix.count))
        }
        rows.append(Row(name: title ?? filename, value: value))
      }
      task = nil
    }
  }
  static func write(_ text: String, to board: NSPasteboard) -> Int? {
    text.isEmpty ? nil : Clip.writePlain(text, to: board)
  }
}

struct ReadingControls: View {
  let model: Model
  var standalone: ReadingSession? = nil
  var session: ReadingSession { standalone ?? model.reading }
  private var capture: Bool { standalone != nil || model.tab == .capture }

  private func copy(_ value: String, receipt: String) {
    #if PREVIEW_FIXTURES
      let board = model.fixtureCopyBoard ?? NSPasteboard.general
    #else
      let board = NSPasteboard.general
    #endif
    guard let version = ReadingSession.write(value, to: board) else {
      model.say("复制失败")
      return
    }
    model.markCopy(version: version)
    model.say(receipt)
  }

  var body: some View {
    // Bind the command to the displayed batch, even if another result arrives during a click.
    let batch = session.textBatch
    VStack(spacing: 14) {
      HStack {
        Label(
          session.copying ? "截图提取文字" : (capture ? "二维码内容" : "提取文字与二维码"),
          systemImage: "viewfinder"
        ).font(.title3.bold()).accessibilityAddTraits(.isHeader)
        if session.task != nil {
          ProgressView().controlSize(.small)
          Text("本机识别中 · \(session.rows.count)/\(session.total)").font(.caption)
        } else if !capture {
          Text("· \(session.total) 项").font(.callout)
        }
        Spacer()
        if batch.items.count > 1 {
          Button {
            copy(batch.combined, receipt: "已合并复制 \(batch.items.count) 项文字")
          } label: {
            Text("合并复制 \(batch.items.count) 项文字").frame(minHeight: 34)
          }.buttonStyle(ClayButton(primary: true))
            .help("按暂存架顺序合并已识别的文字，不含文件名和二维码内容")
        }
        Button { session.close() } label: {
          Text(session.task == nil ? "返回" : "取消识别").frame(minHeight: 34)
        }
      }
      if session.rows.isEmpty {
        Text("首次使用可能需要等待系统准备识别模型").font(.callout).frame(maxHeight: .infinity)
      } else {
        ClayScroll {
          LazyVStack(spacing: 8) {
            ForEach(session.rows) { row in
              VStack(alignment: .leading, spacing: 6) {
                if !capture {
                  Text(verbatim: row.name).font(.callout.bold())
                    .lineLimit(1).truncationMode(.middle).help(row.name)
                }
                if !row.value.text.isEmpty {
                  result(row.value.text, name: row.name, code: nil)
                }
                ForEach(Array(row.value.codes.enumerated()), id: \.offset) { index, payload in
                  result(payload, name: row.name, code: index + 1)
                }
                if let issue = row.value.issue {
                  Text(verbatim: issue).font(.callout)
                } else if row.value.empty {
                  Text("未识别到文字或二维码").font(.callout)
                }
              }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 4).clayRow()
            }
          }
        }
      }
      let hint = session.copying ? "识别后自动复制 · 不覆盖等待期间新复制的内容" : "仅在本机识别 · 二维码不会自动打开 · 返回后清除结果"
      let message = model.note.isEmpty ? hint : model.note
      Text(verbatim: message).font(.callout).lineLimit(1).help(message)
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
    }.padding(.horizontal, 12).padding(.vertical, 12)
  }

  private func result(_ value: String, name: String, code: Int?) -> some View {
    let label = code == nil ? "复制文字" : "复制二维码内容"
    let detail = code.map { "复制第 \($0) 个二维码内容" } ?? label
    return HStack(alignment: .top, spacing: 16) {
      Text(verbatim: value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button {
        copy(value, receipt: code == nil ? "已复制文字" : "已复制二维码内容")
      } label: {
        Label(label, systemImage: "doc.on.doc")
      }.buttonStyle(ClayButton(inline: true)).fixedSize().accessibilityLabel("\(name)，\(detail)")
    }
  }
}
