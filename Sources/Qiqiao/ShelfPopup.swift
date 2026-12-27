import SwiftUI

// Both sizes share the same AppKit drop receiver.
struct ShelfPopup: View {
  static func size(for count: Int) -> CGSize {
    CGSize(width: 410, height: 124 + 42 * CGFloat(min(6, max(1, count))))
  }

  let model: Model
  let id: UUID
  let manage: () -> Void
  let close: () -> Void
  var hover: ShelfHover? = nil
  var onDrag: ShelfDrag.Callback = { _, _ in }
  @State private var localHover = ShelfHover()
  private var status: ShelfHover { hover ?? localHover }
  @State private var selection = Set<URL>()

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    if let page = model.deck.pages.first(where: { $0.id == id }) {
      let available = page.shelf.chosen([])
      let chosen = page.shelf.chosen(selection)
      // Missing items must not silently widen an existing selection to the entire shelf.
      let files = selection.isEmpty || chosen.count == selection.count ? chosen : []
      let revision = model.deck.fileRevision
      VStack(spacing: 7) {
        HStack {
          Text(page.name).font(.headline).lineLimit(1).truncationMode(.middle).help(page.name)
          Spacer()
          if !selection.isEmpty {
            Button("取消选择") { selection.removeAll() }
          } else if available.count > 1 {
            Button("全选") { selection = Set(available) }.keyboardShortcut("a")
          }
          Button("管理…", action: manage).disabled(!model.acceptsShelfFiles)
          Button(action: close) { Image(systemName: "arrow.down.right.and.arrow.up.left").frame(width: 20, height: 20) }
            .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("收起列表").panelHint("收起列表 Esc")
        }.buttonStyle(PanelAction())
        Divider()
        if page.shelf.urls.isEmpty {
          Text("拖到这里暂存").frame(maxHeight: .infinity)
        } else {
          let origins = page.shelf.fileOrigins()
          let names = ShelfFileNames(page.shelf.urls, accesses: page.shelf.accesses)
          ScrollView {
            LazyVStack(spacing: 4) {
              ForEach(page.shelf.urls, id: \.self) { url in
                let missing = page.shelf.missing.contains(url)
                let title = names.rowTitle(url, content: page.shelf.accesses[url]?.content)
                let name = origins[url].map { title + "，" + $0 } ?? title
                let selected = selection.contains(url)
                let targets = selected ? files : [url]
                HStack {
                  Button {
                    if !selection.insert(url).inserted { selection.remove(url) }
                  } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle").frame(width: 22, height: 28)
                  }.buttonStyle(.plain).disabled(missing && !selected)
                    .accessibilityLabel((selected ? "取消选择 " : "选择 ") + name).panelHint((selected ? "取消选择 " : "选择 ") + name)
                  HStack(spacing: 8) {
                    if missing {
                      Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if let content = page.shelf.accesses[url]?.content {
                      ShelfContentIcon(content: content, list: true)
                    } else {
                      Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable().frame(width: 22, height: 22)
                    }
                    ShelfFileLabel(title: title, folder: origins[url])
                  }
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .overlay {
                      if !missing && !targets.isEmpty {
                        ShelfDrag(model: model, origin: id, urls: targets, accesses: page.shelf.accesses,
                          // A double click starts with a single click. Keep an existing
                          // group intact so preview and drag act on the same files.
                          onClick: { if !selected { selection = [url] } },
                          onDoubleClick: { run(.preview, targets, revision: revision) }, onDrag: onDrag)
                      }
                    }.panelHint(missing ? "请在管理中重新定位" : targets.count > 1
                      ? "双击预览或拖出所选项目" : "点按选择，双击预览，拖动送出 " + name)
                  if missing {
                    Text("需定位").font(.caption)
                  } else {
                    quickAction("eye", targets.count > 1 ? "预览所选" : "预览", .preview, targets, revision)
                    quickAction("doc.on.doc", targets.count > 1 ? "复制所选" : "复制", .copy, targets, revision)
                    actions(targets, label: "更多", compact: true)
                  }
                  if page.shelf.accesses[url]?.owns(url) != true {
                    Button {
                      guard model.acceptsShelfFiles, !model.shelfArchiveBlocked else { return }
                      model.deck.removeReference(url, from: id, revision: revision)
                    } label: {
                      Image(systemName: "xmark.circle").frame(width: 24, height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("移出暂存架 " + name)
                      .panelHint("移出暂存架，保留原文件")
                      .disabled(!model.acceptsShelfFiles || model.shelfArchiveBlocked || model.shelfActionRunner.busy)
                  }
                }.padding(.horizontal, 8).frame(minHeight: 38)
                  .background(Color.studioAccent.opacity(selected ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 8))
              }
            }
          }
        }
        if !selection.isEmpty && files.isEmpty {
          Text("所选项目已变化，请取消选择后重选").font(.caption)
        } else if let sharing = model.shelfSharing {
          Text(sharing.progress).font(.caption).lineLimit(1)
        } else if !status.feedback.isEmpty {
          Text(status.feedback).font(.callout).lineLimit(2).help(status.feedback)
        }
        HStack {
          if !files.isEmpty {
            Label {
              Text("拖出 \(files.count) 项").fontWeight(.medium)
            } icon: {
              Image(systemName: "arrow.up.right.square").foregroundStyle(Color.studioAccent)
            }
              .padding(8)
              .background(Color.studioAccent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8)).overlay { ShelfDrag(model: model, origin: id, urls: files, accesses: page.shelf.accesses, onDrag: onDrag) }
          }
          Spacer()
          if ShelfBrowser.imageBatch(files) {
            if files.count > 1 {
              imageButton("拼图…", files, revision, .collage)
            } else {
              imageButton("转换格式…", files, revision, .convert)
            }
            imageButton("导出 PDF…", files, revision, .pdf)
          }
          if !files.isEmpty { actions(files, label: "操作") }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(12).foregroundStyle(Color.studioInk)
        .onChange(of: page.shelf.urls) { _, urls in selection.formIntersection(urls) }
        .onChange(of: model.shareReceipts.first?.id) { _, _ in
          if let receipt = model.shareReceipts.first, receipt.page == id { status.report(receipt.message) }
        }
        // The action glyphs and folder labels can straddle very different
        // desktop colors. Keep a single reading surface behind the list.
        .background {
          RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color.studioPanel.opacity(0.93)).menuBarGlass(radius: 18)
            .allowsHitTesting(false)
        }
        .overlay {
          if hover?.active == true {
            RoundedRectangle(cornerRadius: 18).strokeBorder(Color.studioAccent, lineWidth: 2)
              .allowsHitTesting(false)
          }
        }
    }
  }

  private func imageButton(_ label: String, _ files: [URL], _ revision: UUID,
                           _ route: Feature.Route) -> some View {
    Button(label) {
      guard model.deck.fileRevision == revision, model.acceptsShelfFiles,
        !model.shelfActionRunner.busy, !model.shelfTrash.busy,
        let page = model.deck.pages.first(where: { $0.id == id }),
        page.shelf.chosen(selection) == files else {
        status.report("文件已变化或正在处理，请重新选择"); return
      }
      manage()
      guard model.deck.selected == id, model.tab == .shelf, !model.configuring,
        model.shelf.chosen(Set(files)) == files, model.acceptsShelfFiles else { return }
      model.imageJob.begin(files, shelf: model.shelf, output: route.composition)
    }.buttonStyle(PanelAction()).disabled(!model.acceptsShelfFiles)
  }

  private func quickAction(_ symbol: String, _ title: String, _ action: ShelfAction,
    _ files: [URL], _ revision: UUID) -> some View {
    Button { run(action, files, revision: revision) } label: {
      Image(systemName: symbol).frame(width: 24, height: 28).contentShape(Rectangle())
    }.buttonStyle(.plain).panelHint(title).accessibilityLabel(title)
      .disabled(files.isEmpty || model.shelfActionRunner.busy)
  }

  private func actions(_ files: [URL], label: String, compact: Bool = false) -> some View {
    let revision = model.deck.fileRevision
    return Menu {
      ForEach(model.shelfActions.ordered) { action in
        Button { run(action, files, revision: revision) } label: {
          Label(action.title, systemImage: model.shelfActions.symbol(action))
        }
      }
      if let shortcut = model.shelfActionRunner.shortcut {
        Divider()
        Button("复制到「" + shortcut.name + "」") {
          run(.duplicate, files, revision: revision, outputID: shortcut.id)
        }.help(shortcut.path)
        Button("忘记快速复制位置") { model.shelfActionRunner.forgetOutput(shortcut.id) }
      }
      Divider()
    #if !QIQIAO_STORE
      Button("云分享单个文件…") {
        model.cloudSharing.show(model, files: files, page: id, revision: revision)
      }.disabled(files.count != 1)
    #endif
      Button("系统分享…") {
        model.chooseSharingService(files, pageID: id, revision: revision) { status.report($0) }
      }.disabled(model.shelfSharing != nil)
      if !model.shareReceipts.isEmpty { ShelfReceiptMenu(model: model) }
    } label: {
      if compact { Image(systemName: "ellipsis.circle").frame(width: 24, height: 28) }
      else { Label(label, systemImage: "chevron.down").labelStyle(.titleAndIcon) }
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel(compact ? label : "操作 \(files.count) 项")
      .panelHint(compact ? "更多操作" : "操作 \(files.count) 项")
      .disabled(files.isEmpty || model.shelfActionRunner.busy)
  }

  private func run(_ action: ShelfAction, _ files: [URL], revision: UUID, outputID: UUID? = nil) {
    guard model.deck.fileRevision == revision else {
      status.report(ShelfDeck.Failure.selection.rawValue)
      return
    }
    model.runShelfAction(action, urls: files, outputID: outputID, pageID: id) { status.report($0) }
  }
}
