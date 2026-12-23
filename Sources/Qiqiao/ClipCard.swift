import SwiftUI

struct ClipNumberHint: View {
  let number: Int

  var body: some View {
    Text("⌘\(number)")
      .font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
      .foregroundStyle(Color.ink).frame(width: 30, height: 18)
      .background {
        let cap = RoundedRectangle(cornerRadius: 6, style: .continuous)
        cap.fill(Color.primary.opacity(0.055))
          .overlay(cap.strokeBorder(Color.studioLine, lineWidth: 0.5))
      }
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
      if item.parts.count > 1 {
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

    var badge: (title: String, icon: String, tint: Color) {
      switch self {
      case .image: ("图片", "photo.fill", .purple)
      case .color(_, let native): (native ? "原生颜色" : "颜色", "paintpalette.fill", .pink)
      case .link: ("网址", "link", .blue)
      case .file: ("文件", "folder.fill", .teal)
      case .multiple: ("多项", "square.stack.fill", .indigo)
      case .rich: ("富文本", "doc.richtext.fill", .green)
      case .text: ("文本", "text.alignleft", .honey)
      }
    }
  }

  var body: some View {
    let kind = Kind(item)
    let badge = kind.badge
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
          HStack(spacing: 3) {
            if shortcutNumber == nil || badge.title.count <= 3 { Image(systemName: badge.icon) }
            Text(badge.title)
          }.fixedSize().padding(.horizontal, 6).frame(height: 19)
            .background(badge.tint.opacity(0.18), in: Capsule())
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
          .help([item.nickname, source, item.created.formatted()].compactMap { $0 }.joined(separator: " · "))
        Button(action: select) {
          summary(kind).multilineTextAlignment(.leading)
            .frame(width: 170, alignment: .leading).frame(minHeight: 102, maxHeight: 184, alignment: .topLeading)
            .padding(7).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.simultaneousGesture(TapGesture(count: 2).onEnded { use() })
          .accessibilityLabel(badge.title + "，" + source + "，" + item.title)
          .accessibilityAddTraits(active ? .isSelected : []).accessibilityHint(hint).help(hint)
        HStack {
          Text(item.created.formatted(date: .omitted, time: .shortened)).help(item.created.formatted())
            .font(.caption).foregroundStyle(Color.clayCaption).lineLimit(1)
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
          .overlay(shape.strokeBorder(active ? Color.studioAccent : Color.studioLine, lineWidth: active ? 2 : 0.5))
      }
      .accessibilityElement(children: .contain)
    }
  }

  private func pickerCard(_ session: PickerSession, kind: Kind, source: String, hint: String) -> some View {
    let board = model.history.boards.first { $0.id == item.boardID }
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    let position = session.queueMode ? model.queue.ids.firstIndex(of: item.id) : nil
    let contentWidth: CGFloat = position == nil ? 176 : 149
    let rename = session.renaming
    return VStack(spacing: 6) {
      if let rename, rename.source.id == item.id {
        InlineCardName(session: session, draft: rename)
      }
      Button(action: select) {
        VStack(alignment: .leading, spacing: 8) {
          if let name = item.nickname, rename?.source.id != item.id {
            Text(verbatim: name)
              .font(.system(size: 14, weight: .semibold)).lineLimit(2).truncationMode(.middle)
              .frame(width: contentWidth, alignment: .leading)
          }
          summary(kind)
            .foregroundStyle(Color(nsColor: .labelColor))
            .font(.system(size: item.nickname == nil ? 14 : 13))
            .lineSpacing(3)
            .padding(.top, item.nickname == nil && board != nil ? 6 : 0)
            .frame(width: contentWidth, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .multilineTextAlignment(.leading).contentShape(Rectangle())
      }
      .disabled(rename != nil).allowsHitTesting(rename == nil)
      .simultaneousGesture(TapGesture(count: 2).onEnded { if !session.queueMode { use() } })
      .accessibilityAddTraits(active ? .isSelected : [])
      .accessibilityLabel((item.nickname ?? String(item.title.prefix(80))) + "，" + kind.badge.title + "，" + source)
      .help(item.cardName + " · " + (board?.name ?? "未归类") + " · " + hint)
      Divider()
      HStack(spacing: 5) {
        Image(systemName: kind.badge.icon).foregroundStyle(kind.badge.tint)
          .frame(width: 22, height: 24)
          .overlay(ClipDragHandle(model: model, item: item, picker: session))
          .accessibilityLabel("按原格式拖出").panelHint("拖到下方收藏板，或按原格式拖出")
        Text(verbatim: source).lineLimit(1).truncationMode(.middle)
          .help(source + " · " + item.created.formatted())
        Spacer(minLength: 0)
        if let shortcutNumber { Text("⌘" + String(shortcutNumber)).monospacedDigit() }
        Button(action: pin) {
          Image(systemName: item.starred ? "star.fill" : "star")
            .frame(width: 24, height: 24)
        }.accessibilityLabel(item.starred ? "取消星标" : "加星标").panelHint(item.starred ? "取消星标" : "加星标")
      }.font(.system(size: 12)).foregroundStyle(.secondary)
        .disabled(rename != nil).allowsHitTesting(rename == nil)
    }
    .buttonStyle(.plain).foregroundStyle(Color(nsColor: .labelColor))
    .padding(10).frame(width: 198).frame(maxHeight: .infinity)
    .background(Color.studioPanel.opacity(0.86), in: shape)
    .overlay(alignment: .topTrailing) {
      if let position {
        QueueNumber(position: position).padding(5).allowsHitTesting(false)
      } else if let board {
        Path { path in
          path.move(to: .zero)
          path.addLine(to: CGPoint(x: 19, y: 0))
          path.addLine(to: CGPoint(x: 19, y: 19))
          path.closeSubpath()
        }.fill(board.tint.color).frame(width: 19, height: 19)
          .accessibilityLabel("收藏板，" + board.name).help(board.name)
      } else if active {
        FoldMark(size: 16)
      }
    }
    .overlay {
      if session.queueMode && rename == nil {
        // Keep the drag handle and star accessible at the two ends of the footer.
        VStack(spacing: 0) {
          Color.clear.contentShape(Rectangle()).onTapGesture(perform: select)
          Color.clear.frame(height: 36).contentShape(Rectangle()).onTapGesture(perform: select)
            .padding(.horizontal, 36)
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
    case .color(let value, let native):
      if picker == nil {
        VStack(alignment: .leading, spacing: 6) {
          ClipColorSwatch(color: value).frame(width: picker == nil ? 170 : 176, height: picker == nil ? 68 : 92)
          Text(value.text(.hex)).font(.system(size: 13, weight: .semibold, design: .monospaced))
          if native { Text("8 位 sRGB").font(.caption).foregroundStyle(.secondary) }
        }
      } else {
        HStack(spacing: 7) {
          ClipColorSwatch(color: value).frame(width: 44, height: 44)
          VStack(alignment: .leading, spacing: 3) {
            Text(value.text(.hex)).font(.system(size: 12, weight: .semibold, design: .monospaced))
            if native { Text("8 位 sRGB").font(.caption).foregroundStyle(Color.clayCaption) }
          }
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
