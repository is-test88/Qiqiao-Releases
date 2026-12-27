import SwiftUI

struct ClipPasteActions: View {
  let item: Clip
  let paste: (PasteFormat) -> Void

  var body: some View {
    Button("粘贴") { paste(.automatic) }
    Button("粘贴为文本") { paste(.plain) }
      .disabled(!item.hasTextRepresentation)
  }
}

struct ClipPreviewView: View {
  let item: Clip
  var navigation: PickerSession? = nil
  var groupName: String? = nil
  let close: () -> Void
  let copy: () -> Void
  let paste: ((PasteFormat) -> Void)?

  private var kind: String {
    if item.partCount > 1 { return "\(item.partCount) 项" }
    if ClipColor.detect(item) != nil { return "颜色" }
    for type in [ClipKind.file, .image, .url, .rich, .text] where type.includes(item) {
      return type.rawValue
    }
    return "预览"
  }

  private func step(_ session: PickerSession, _ delta: Int) -> some View {
    let next = session.index + delta
    return Button {
      if session.rows.indices.contains(next) { session.select(session.rows[next], previewing: true) }
    } label: {
      Image(systemName: delta < 0 ? "chevron.left" : "chevron.right").frame(width: 26, height: 26)
    }.disabled(!session.rows.indices.contains(next)).accessibilityLabel(delta < 0 ? "上一条" : "下一条")
      .panelHint(delta < 0 ? "上一条 ←" : "下一条 →")
  }

  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3) }
          .accessibilityLabel("收起预览").panelHint("收起预览 Esc")
        let title = item.nickname ?? kind
        Text(verbatim: title).font(.headline).lineLimit(1).help(title + "\n" + item.created.formatted())
          .accessibilityValue(item.created.formatted())
        if let groupName, groupName != title {
          Text(verbatim: groupName).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
            .help(groupName).accessibilityLabel("收藏板，" + groupName)
        }
        if !item.source.isEmpty && item.source != title && item.source != groupName {
          Text(verbatim: item.source).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
            .help(item.source).accessibilityLabel("来源，" + item.source)
        }
        Spacer(minLength: 0)
        if let navigation {
          step(navigation, -1)
          Text("\(navigation.index + 1) / \(navigation.rows.count)").font(.caption.monospacedDigit()).fixedSize()
          step(navigation, 1)
        }
      }.buttonStyle(.plain).padding(.horizontal, 6).frame(height: 30)
      ClipPreviewContents(item: item).id(item.id)
        .font(.system(size: 16)).lineSpacing(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(ClipImage.supports(item) ? 4 : 16)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.68), in: RoundedRectangle(cornerRadius: 10))
        .contextMenu {
          Button("仅复制", action: copy)
          if let paste { ClipPasteActions(item: item, paste: paste) }
        }
        .accessibilityAction(named: "复制", copy)
    }.foregroundStyle(.primary).panelHintLayer()
  }
}

private struct ClipPreviewContents: View {
  private typealias Tag = NSPasteboard.PasteboardType
  let item: Clip
  // Each image request needs a stable identity across layout and scrolling updates.
  @State private var slices: [Clip]

  init(item: Clip) {
    self.item = item
    _slices = State(
      initialValue: item.compactText == nil ? item.parts.map { part in
        Clip(
          parts: [part], title: "", source: item.source,
          size: part.values.reduce(0) { $0 + $1.count })
      } : [])
  }

  var body: some View {
    if ClipImage.supports(item) {
      ReadingImage(item: item)
    } else if let color = ClipColor.detect(item) {
      swatch(color, part: item.parts[0])
    } else if let sheet = item.sheetBlocks {
      ClayScroll {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(sheet.ranges.indices, id: \.self) { i in
            SheetPage(sheet: sheet, index: i)
          }
        }
      }
    } else if let text = item.compactText {
      ReadingText(source: .blocks(text))
    } else if let data = readingText, data.count > ClipPreviewText.stride {
      ReadingText(source: .bytes(data))
    } else {
      ClayScroll {
        LazyVStack(alignment: .leading, spacing: 6) {
          ForEach(slices.indices, id: \.self) { index in
            if item.parts.count > 1 {
              Text("第 \(index + 1) 项").font(.caption.bold()).foregroundStyle(Color.clayCaption)
                .accessibilityAddTraits(.isHeader)
            }
            preview(slices[index])
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private var readingText: Data? {
    guard item.parts.count == 1, let part = item.parts.first,
      part[Tag.fileURL.rawValue] == nil, part[Tag.URL.rawValue] == nil else { return nil }
    return part[Tag.string.rawValue]
  }

  private func swatch(_ color: EditorColor, part: Clip.Part) -> some View {
    HStack(spacing: 16) {
      ClipColorSwatch(color: color).frame(width: 92, height: 82)
      VStack(alignment: .leading, spacing: 6) {
        Text(color.text(.hex)).font(.title2.bold())
        Text(color.text(.rgb)).monospacedDigit()
        if part[Clip.nativeColorTag] != nil {
          Text(ClipColorSwatch.nativeHint).font(.caption).fixedSize(
            horizontal: false, vertical: true
          )
        }
      }.textSelection(.enabled)
    }
  }

  @ViewBuilder private func preview(_ single: Clip) -> some View {
    let part = single.parts[0]
    if let file = ClipFiles(single).entries.first {
      Label(file.url?.lastPathComponent ?? "找不到文件", systemImage: "doc")
        .fixedSize(horizontal: false, vertical: true)
    } else if ClipImage.supports(single) {
      ClipThumbnail(item: single, pixels: 1000).frame(height: 100)
    } else if let color = ClipColor.detect(single) {
      swatch(color, part: part)
    } else if let url = part[Tag.URL.rawValue],
      String(decoding: url.prefix(5), as: UTF8.self).lowercased() == "file:"
    {
      let ref = Clip(parts: [[Tag.fileURL.rawValue: url]], title: "", source: "", size: url.count)
      Label(ClipFiles(ref).entries.first?.url?.lastPathComponent ?? "找不到文件", systemImage: "doc")
    } else if let data = part[Tag.URL.rawValue] ?? part[Tag.string.rawValue] {
      if data.isEmpty {
        Text("空文本").foregroundStyle(Color.clayCaption)
      } else {
        // Only decode visible spans. Clip bytes stay untouched for the copy and paste actions.
        ForEach(0..<ClipPreviewText.count(data), id: \.self) { index in
          Text(verbatim: ClipPreviewText.span(data, index))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
      }
    } else {
      Text("此格式没有纯文本预览，可复制原记录。").foregroundStyle(Color.clayCaption)
    }
  }
}

enum ClipPreviewText {
  static let stride = 4096
  static func count(_ data: Data) -> Int { (data.count + stride - 1) / stride }

  static func span(_ data: Data, _ index: Int) -> String {
    // Back up over at most three UTF-8 continuation bytes. Adjacent spans share a boundary.
    func boundary(_ n: Int) -> Int {
      var i = min(data.startIndex + n * stride, data.endIndex)
      guard i < data.endIndex else { return i }
      for _ in 0..<3 where i > data.startIndex && data[i] & 0xc0 == 0x80 { i -= 1 }
      return i
    }
    let range = boundary(index)..<boundary(index + 1)
    return String(decoding: data[range], as: UTF8.self)
  }
}

private struct ReadingText: View {
  enum Source { case bytes(Data), blocks(SheetBlocks) }
  let source: Source
  @State private var position = ScrollPosition()
  private func spans(_ data: Data) -> some View {
    ForEach(0..<ClipPreviewText.count(data), id: \.self) { index in
      Text(verbatim: ClipPreviewText.span(data, index))
        .font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  var body: some View {
    HStack(alignment: .top) {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          switch source {
          case .bytes(let data): spans(data)
          case .blocks(let blocks):
            ForEach(blocks.ranges.indices, id: \.self) { index in
              LazyVStack(alignment: .leading, spacing: 0) {
                if let bytes = blocks.block(index) { spans(bytes) }
                else { Text("此段文字无法预览") }
              }
            }
          }
        }.frame(maxWidth: 820).frame(maxWidth: .infinity)
      }.scrollPosition($position)
      VStack(spacing: 8) {
        Button { position.scrollTo(edge: .top) } label: { Image(systemName: "arrow.up.to.line") }
          .panelHint("回到开头").accessibilityLabel("回到开头")
        Button { position.scrollTo(edge: .bottom) } label: { Image(systemName: "arrow.down.to.line") }
          .panelHint("跳到末尾").accessibilityLabel("跳到末尾")
      }
    }
  }
}

private struct ReadingImage: View {
  let item: Clip
  @State private var image: CGImage?
  @State private var failed = false
  @State private var fit = true

  var body: some View {
    Group {
      if let image {
        GeometryReader { proxy in
          let width = max(1, min(proxy.size.width - 16, 1000))
          let height = width * CGFloat(image.height) / CGFloat(image.width)
          ZStack(alignment: .topTrailing) {
            if fit {
              Image(decorative: image, scale: 1).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
              ScrollView {
                Image(decorative: image, scale: 1).resizable().frame(width: width, height: height)
                  .frame(maxWidth: .infinity)
              }
            }
            Button(fit ? "按宽度阅读" : "查看全图") { fit.toggle() }
              .buttonStyle(.bordered).background(.regularMaterial, in: Capsule()).padding(6)
          }
        }
      } else if failed { Text("无法预览图片") }
      else { ProgressView().controlSize(.small) }
    }.task(id: ClipVersion(item).created) {
      let result = await ClipThumbnail.readingImage(item)
      guard !Task.isCancelled else { return }
      fit = result.map { $0.height < $0.width * 2 } ?? true
      failed = result == nil
      image = result
    }
  }
}

private struct SheetPage: View {
  let sheet: SheetBlocks
  let index: Int
  var body: some View {
    if let data = sheet.block(index) {
      ForEach(0..<ClipPreviewText.count(data), id: \.self) { i in
        Text(verbatim: ClipPreviewText.span(data, i)).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
