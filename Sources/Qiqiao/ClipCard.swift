import SwiftUI

struct ClipNumberHint: View {
  let number: Int

  var body: some View {
    Text("⌘\(number)")
      .font(.system(size: 11, weight: .medium)).monospacedDigit()
      .foregroundStyle(Color.studioDetail).frame(width: 30, height: 18)
      .help("⌘\(number) 粘贴此项，没有目标时复制。⇧⌘\(number) 使用纯文本。")
      .accessibilityLabel("结果第 \(number) 项，Command \(number) 粘贴，没有目标时复制")
      .accessibilityHint("Shift Command \(number) 使用纯文本")
  }
}

struct ClipCard: View {
  let model: Model
  let item: Clip
  let active: Bool
  let select: () -> Void
  let use: () -> Void
  let preview: () -> Void
  let pin: () -> Void
  var shortcutNumber: Int? = nil
  var picker: PickerSession?
  var searchQuery: String = ""

  enum Kind {
    case image
    case color(EditorColor, native: Bool)
    case link, file, multiple, rich, text

    init(_ item: Clip) {
      if item.partCount > 1 {
        self = .multiple
      } else if ClipKind.file.includes(item) {
        self = .file
      } else if ClipImage.supports(item) {
        self = .image
      } else if let value = ClipColor.detect(item) {
        self = .color(value, native: item.parts[0][Clip.nativeColorTag] != nil)
      } else if ClipKind.url.includes(item) {
        self = .link
      } else if ClipKind.rich.includes(item) {
        self = .rich
      } else {
        self = .text
      }
    }

    var label: (title: String, icon: String) {
      switch self {
      case .image: ("图片", "photo.fill")
      case .color: ("颜色", "paintpalette.fill")
      case .link: ("网址", "link")
      case .file: ("文件", "folder.fill")
      case .multiple: ("多项", "square.stack.fill")
      case .rich: ("富文本", "doc.richtext.fill")
      case .text: ("文本", "text.alignleft")
      }
    }
  }

  private func details(source: String) -> String {
    [item.nickname, source, item.created.formatted()].compactMap { $0 }.joined(separator: "\n")
  }

  var body: some View {
    let kind = Kind(item)
    let actionHint = picker?.queueMode == true ? "点按加入，再次点按移出队列" : (picker != nil ? picker?.target : model.pasteTarget) == nil ? "单击选中，双击复制" : "单击选中，双击粘贴到原应用"
    let hint =
      switch kind {
      case .color(_, true): actionHint + "。" + ClipColorSwatch.nativeHint
      default: actionHint
      }
    let source = item.source.isEmpty ? "未知来源" : item.source
    if let picker {
      pickerCard(picker, kind: kind, source: source, hint: hint)
    } else {
      let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
      VStack(spacing: 4) {
        HStack(spacing: shortcutNumber == nil ? 5 : 3) {
          Image(systemName: "line.3.horizontal").foregroundStyle(Color.clayDetail)
            .frame(width: 21, height: 24)
            .overlay(ClipDragHandle(model: model, item: item, picker: picker))
            .accessibilityLabel("按原格式拖出")
          Text(kind.label.title).fixedSize().frame(height: 19)
            .foregroundStyle(Color.studioDetail)
            .accessibilityHidden(true)
          Spacer(minLength: 0)
          if let shortcutNumber { ClipNumberHint(number: shortcutNumber) }
          Button(action: pin) {
            Image(systemName: item.starred ? "star.fill" : "star")
              .foregroundStyle(item.starred ? Color.studioAccent : Color.clayDetail)
              .font(.system(size: 14, weight: .medium))
              .frame(width: 26, height: 24)
          }.help(item.starred ? "取消星标" : "加星标")
            .accessibilityLabel(item.starred ? "取消星标" : "加星标")
        }.font(.system(size: 11, weight: .semibold, design: .rounded)).frame(width: 184)
        Text(verbatim: item.cardName)
          .font(.system(size: 13, weight: .semibold))
          .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.leading)
          .frame(width: 182, height: 34, alignment: .leading)
          .help(details(source: source))
          .accessibilityValue(item.created.formatted())
        Button(action: select) {
          summary(kind).multilineTextAlignment(.leading)
            .frame(width: 170, alignment: .leading).frame(minHeight: 102, maxHeight: 184, alignment: .topLeading)
            .padding(7)
            .contentShape(Rectangle())
        }.simultaneousGesture(TapGesture(count: 2).onEnded { use() })
          .accessibilityLabel(kind.label.title + "，" + source + "，" + item.title)
          .accessibilityAddTraits(active ? .isSelected : []).accessibilityHint(hint).help(hint)
        HStack {
          Spacer()
          action("eye", "预览", preview)
          if case .image = kind, model.imageText(for: item) != nil {
            action("text.viewfinder", "复制图中文字") {
              model.copyImageText(item)
            }
          }
          action("doc.on.doc", "复制到剪贴板") {
            model.copy(item)
          }
        }.frame(width: 184)
      }
      .buttonStyle(SoftPress(radius: 9, raised: false))
      .foregroundStyle(Color.ink)
      .padding(.vertical, 10)
      .frame(width: 202)
      .frame(minHeight: 244, maxHeight: 310)
      .background {
        shape.fill(Color.studioPanel)
          .overlay {
            if active { shape.strokeBorder(Color.studioAccent, lineWidth: 2) }
          }
      }
      .accessibilityElement(children: .contain)
    }
  }

  private func pickerHeader(_ session: PickerSession, kind: Kind, board: ClipBoard?, source: String, hint: String) -> some View {
    let editing = session.renaming != nil
    let dragHint = (board.map { "已加入「\($0.name)」。" } ?? "") + "拖到下方收藏板，或按原格式拖出"
    return HStack(spacing: 5) {
      Image(systemName: kind.label.icon).foregroundStyle(board?.tint.color ?? Color.studioDetail)
        .frame(width: 22, height: 24)
        .overlay(ClipDragHandle(model: model, item: item, picker: session))
        .accessibilityLabel("按原格式拖出").accessibilityValue(board?.name ?? "未归类")
        .panelHint(dragHint)
      Button(action: select) {
        Text(verbatim: item.cardName).lineLimit(1).truncationMode(.middle)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(item.nickname == nil ? Color.secondary : Color.primary)
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }.simultaneousGesture(TapGesture(count: 2).onEnded { if !session.queueMode { use() } })
        .accessibilityHint(hint)
        .help(details(source: source))
      if let shortcutNumber { Text("⌘" + String(shortcutNumber)).monospacedDigit().fixedSize() }
      Button(action: pin) {
        Image(systemName: item.starred ? "star.fill" : "star")
          .frame(width: 24, height: 24)
      }.accessibilityLabel(item.starred ? "取消星标" : "加星标").panelHint(item.starred ? "取消星标" : "加星标")
    }.font(.system(size: 12)).foregroundStyle(.secondary)
      .allowsHitTesting(!editing).accessibilityHidden(editing)
  }

  private func pickerSummary(_ session: PickerSession, kind: Kind, board: ClipBoard?, source: String, hint: String) -> some View {
    let editing = session.renaming != nil
    let name = item.nickname ?? String(item.title.prefix(80))
    let label = "\(name)，\(kind.label.title)，\(source)"
    let group = board?.name ?? "未归类"
    let tooltip = "\(item.cardName)\n\(group)\n\(hint)"
    return Button(action: select) {
      summary(kind)
        .foregroundStyle(Color(nsColor: .labelColor))
        .font(.system(size: 14)).lineSpacing(3)
        .frame(width: 176, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped().multilineTextAlignment(.leading).contentShape(Rectangle())
    }
    .allowsHitTesting(!editing).accessibilityHidden(editing)
    .simultaneousGesture(TapGesture(count: 2).onEnded { if !session.queueMode { use() } })
    .accessibilityAddTraits(active ? .isSelected : [])
    .accessibilityLabel(label).accessibilityHint(hint).help(tooltip)
  }

  private func pickerCard(_ session: PickerSession, kind: Kind, source: String, hint: String) -> some View {
    let board = model.history.boards.first { $0.id == item.boardID }
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    let position = session.queueMode ? model.queue.ids.firstIndex(of: item.id) : nil
    // Keep the star and its hit area fixed as records enter or leave the queue.
    let numberWidth = session.queueMode ? QueueNumber.columnWidth : 0
    let rename = session.renaming
    return VStack(spacing: 6) {
      // Name, input field and actions share one row. Neither the text nor the
      // editor's intrinsic width can change the proposal for the preview below.
      Group {
        if let rename, rename.source.id == item.id {
          InlineCardName(session: session, draft: rename)
        } else {
          pickerHeader(session, kind: kind, board: board, source: source, hint: hint)
        }
      }.frame(width: 178 - numberWidth, height: 26)
        .frame(maxWidth: .infinity, alignment: .leading)
      Divider()
      pickerSummary(session, kind: kind, board: board, source: source, hint: hint)
    }
    .buttonStyle(.plain).foregroundStyle(Color(nsColor: .labelColor))
    .padding(10).frame(width: 198).frame(maxHeight: .infinity)
    .background(Color.studioPanel.opacity(0.86), in: shape)
    .overlay(alignment: .topTrailing) {
      if let position {
        QueueNumber(position: position).frame(height: 26)
          .padding(10).allowsHitTesting(false)
      }
    }
    .overlay {
      if session.queueMode && rename == nil {
        // Keep the drag handle and star reachable on both sides of the title.
        VStack(spacing: 0) {
          Color.clear.frame(height: 36).contentShape(Rectangle()).onTapGesture(perform: select)
            .padding(.leading, 36).padding(.trailing, 36 + numberWidth)
          Color.clear.contentShape(Rectangle()).onTapGesture(perform: select)
        }.accessibilityHidden(true).panelHint(hint)
      }
    }
    .clipShape(shape)
    .overlay(shape.strokeBorder(active ? Color.studioAccent : Color.studioLine,
      lineWidth: active ? 2 : 1).allowsHitTesting(false))
    .accessibilityElement(children: .contain)
  }

  private func action(_ icon: String, _ title: String, _ run: @escaping () -> Void) -> some View {
    Button(action: run) { Image(systemName: icon) }
      .buttonStyle(ClayIconButton(inline: true))
      .help(title).accessibilityLabel(title + "，" + String(item.title.prefix(24)))
  }

  @ViewBuilder private var imageSummary: some View {
    let activeQuery = searchQuery.isEmpty ? (picker?.query ?? "") : searchQuery
    let matchedExcerpt = model.imageTextSnippet(for: item, query: activeQuery)
    let minH: CGFloat = picker != nil ? 36 : (matchedExcerpt == nil ? 102 : 76)
    let maxH: CGFloat = matchedExcerpt == nil ? 184 : 144
    VStack(alignment: .leading, spacing: 5) {
      ClipThumbnail(item: item, pixels: picker == nil ? 400 : 320)
        .frame(width: 170)
        .frame(minHeight: minH, maxHeight: maxH)
        .clipShape(RoundedRectangle(cornerRadius: 7))
      if let matchedExcerpt {
        HStack(spacing: 4) {
          Image(systemName: "text.viewfinder")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.studioAccent)
          Text(verbatim: matchedExcerpt)
            .font(.system(size: 11))
            .foregroundStyle(Color.studioInk)
            .lineLimit(2)
            .truncationMode(.tail)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.studioAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
      }
    }
  }

  @ViewBuilder private func summary(_ kind: Kind) -> some View {
    switch kind {
    case .image:
      imageSummary
    case .color(let value, _):
      if picker == nil {
        VStack(alignment: .leading, spacing: 6) {
          ClipColorSwatch(color: value).frame(width: 170, height: 68)
          Text(value.text(.hex)).font(.system(size: 13, weight: .semibold, design: .monospaced))
        }
      } else {
        HStack(spacing: 7) {
          ClipColorSwatch(color: value).frame(width: 44, height: 44)
          Text(value.text(.hex)).font(.system(size: 12, weight: .semibold, design: .monospaced))
        }
      }
    case .link:
      let link = URL(string: item.title.trimmingCharacters(in: .whitespacesAndNewlines))
      VStack(alignment: .leading, spacing: 2) {
        if let host = link?.host, !host.isEmpty {
          Text(host).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
          Text(item.title).font(.system(size: 11)).lineLimit(2).truncationMode(.middle)
        } else {
          Text(item.title).lineLimit(12).truncationMode(.middle)
        }
      }.foregroundStyle(Color.clayLink)
    case .file:
      Text(ClipFiles(item).entries.first?.url?.lastPathComponent ?? item.title)
        .lineLimit(3).truncationMode(.middle)
    case .text, .rich, .multiple:
      Text(item.title).lineLimit(12)
    }
  }
}
