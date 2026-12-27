import SwiftUI

/// One transient shelf. The preview, drag handles and delivery bar all read the
/// same ordered snapshot; only explicit commands write to the pasteboard.
struct ShotBatchPanel: View {
  let batch: ShotBatch
  @State private var draggingFiles = false
  @State private var waiting: ShotFileDrag?
  @FocusState private var focused: Bool
  @GestureState private var sorting: (source: Int, target: Int)?

  private var order: [URL] { batch.files.map(\.url) }
  private var selected: [ShelfImageInput] { batch.panelSelection.targets(batch.files) }
  private var current: Int? { batch.panelSelection.preview.flatMap { order.firstIndex(of: $0) } }

  var body: some View {
    VStack(spacing: 10) {
      header.disabled(batch.delivering)
      if batch.files.isEmpty {
        empty
      } else {
        HStack(spacing: 14) {
          sequence
          preview
        }
        .disabled(batch.delivering)
        status
        ShotBatchDeliveryBar(files: selected, accesses: batch.accesses,
          onBusy: { batch.delivering = $0 }, report: { batch.message = $0 },
          receipts: batch.deliveryReceipts)
          .disabled(draggingFiles || selected.isEmpty)
      }
    }
    .padding(14)
    .frame(minWidth: 670, minHeight: 430)
    .background(Color.studioCanvas)
    .foregroundStyle(Color.studioInk)
    .buttonStyle(PanelAction())
    .tint(Color.studioAccent)
    .panelHintLayer()
    .background {
      Color.clear.focusable().focusEffectDisabled().focused($focused)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
    .onAppear { focused = true }
    .onChange(of: order, initial: true) { previous, urls in
      batch.panelSelection.reconcile(from: previous, to: urls)
    }
    .onKeyPress(keys: [.upArrow, .downArrow, .space, .delete, "a"]) { key in
      guard !batch.delivering, let current, !(NSApp.keyWindow?.firstResponder is NSTextView),
        NSApp.keyWindow?.attachedSheet == nil, NSApp.modalWindow == nil else { return .ignored }
      let modifiers = key.modifiers.intersection([.command, .option, .shift, .control])
      switch key.key {
      case .upArrow, .downArrow:
        guard modifiers.isEmpty else { return .ignored }
        let next = current + (key.key == .upArrow ? -1 : 1)
        if order.indices.contains(next) { batch.panelSelection.show(order[next]) }
      case .space where modifiers.isEmpty && key.phase == .down && focused:
        batch.panelSelection.toggle(order[current], in: order)
      case .delete where modifiers.isEmpty && key.phase == .down && focused:
        batch.remove(order[current])
      case "a" where modifiers == .command: batch.panelSelection.selectAll(true, in: order)
      default: return .ignored
      }
      return .handled
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Text("本批 \(batch.files.count) 张").font(.headline).accessibilityAddTraits(.isHeader)
      if !batch.files.isEmpty {
        Text("退出七巧前请保存").font(.callout).foregroundStyle(Color.studioDetail)
      }
      Spacer()
      PanelIcon(title: "撤销 ⌘Z", symbol: "arrow.uturn.backward", action: batch.undo)
        .keyboardShortcut("z").disabled(!batch.canUndo)
      PanelIcon(title: "重做 ⇧⌘Z", symbol: "arrow.uturn.forward", action: batch.redo)
        .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!batch.canRedo)
      Divider().frame(height: 16)
      Button("继续截图", systemImage: "plus.viewfinder", action: batch.more)
        .panelHint("截图并添加到本批")
      Button("收起", action: batch.dismiss).keyboardShortcut(.cancelAction)
        .panelHint("收起窗口并保留本批（Esc）")
      Menu {
        Button(batch.removedShots.isEmpty ? "新建一批并保留本批" : "新建一批…") { batch.startNew() }
          .disabled(batch.files.isEmpty)
        Divider()
        Button("清空并结束…", role: .destructive, action: batch.clear)
      } label: { Image(systemName: "ellipsis.circle").frame(width: 26, height: 26) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("管理本批").panelHint("新建一批或清空本批")
    }
    .lineLimit(1)
  }

  @ViewBuilder private var recoverShelf: some View {
    if batch.needsReviewRecovery && !batch.delivering {
      Button("恢复到新暂存架") {
        do { try batch.recoverPage() }
        catch { batch.message = error.localizedDescription }
      }
      .fixedSize()
      .panelHint("保留当前顺序、勾选和撤销记录，其他暂存架保持不变")
    }
  }

  private var empty: some View {
    VStack(spacing: 8) {
      if !batch.message.isEmpty {
        Text(batch.message).foregroundStyle(Color.studioDetail)
      } else if !batch.canUndo {
        Text("点“继续截图”添加图片").foregroundStyle(Color.studioDetail)
      }
      recoverShelf
      if batch.canUndo {
        Button("撤销移除", action: batch.undo).disabled(batch.delivering)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var sequence: some View {
    let all = selected.count == batch.files.count
    let accesses = batch.accesses
    return VStack(spacing: 6) {
      HStack(spacing: 6) {
        SelectAllButton(clear: all) {
          batch.panelSelection.selectAll(!all, in: order)
          focused = true
        }.panelHint(all ? "取消勾选全部截图" : "全选截图（⌘A）")
        Spacer()
        Button("倒序", systemImage: "arrow.up.arrow.down", action: batch.reverse)
          .disabled(batch.files.count < 2).panelHint("颠倒本批顺序，可按 ⌘Z 撤销")
      }.padding(.trailing, 14)
      ScrollViewReader { proxy in
        ClayScroll {
          LazyVStack(spacing: 0) {
            ForEach(Array(batch.files.enumerated()), id: \.element.url) { index, file in
              row(file, index: index, accesses: accesses).id(file.url)
            }
          }
          .coordinateSpace(name: "shot-batch-order")
        }
        .onChange(of: current, initial: true) { _, _ in
          if let url = batch.panelSelection.preview { proxy.scrollTo(url) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { old, height in
          // Shrinking the window can hide the active row below the new fold.
          if height < old, let url = batch.panelSelection.preview { proxy.scrollTo(url) }
        }
      }
    }.frame(width: ShotBatchPanelSelection.listWidth + 14)
  }

  private func row(_ file: ShelfImageInput, index: Int, accesses: [URL: ShelfAccess]) -> some View {
    let active = batch.panelSelection.preview == file.url
    let checked = batch.panelSelection.contains(file.url)
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    return HStack(spacing: 0) {
      Button {
        batch.panelSelection.toggle(file.url, in: order)
        focused = true
      } label: {
        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 16)).foregroundStyle(checked ? Color.studioAccent : Color.studioDetail)
          .frame(width: 36, height: ShotBatchPanelSelection.rowHeight - 4).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel("第 \(index + 1) 张")
        .accessibilityValue(checked ? "已勾选" : "未勾选")
        .panelHint(checked ? "取消勾选（空格）" : "勾选这张截图（空格）")
      HStack(spacing: 6) {
        Text("\(index + 1)").font(.callout.weight(.medium)).monospacedDigit()
          .foregroundStyle(active ? Color.studioAccent : Color.studioDetail).frame(minWidth: 20)
        ShotBatchPanelPreview(input: file, thumbnail: true).frame(height: 42)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .overlay { dragSource([file], accesses: accesses, preview: file.url) }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("预览第 \(index + 1) 张截图")
      .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction { batch.panelSelection.show(file.url) }
      .panelHint("点按或用上下键预览，拖动缩略图可单独拖出")
      Image(systemName: "line.3.horizontal")
        .foregroundStyle(Color.studioDetail).frame(width: 40, height: ShotBatchPanelSelection.rowHeight - 4)
        .contentShape(Rectangle())
        .gesture(reorder(file.url, from: index))
        .accessibilityLabel("调整第 \(index + 1) 张的顺序")
        .accessibilityAdjustableAction { direction in
          move(file.url, to: index + (direction == .increment ? 1 : -1))
        }
        .panelHint("拖动排序，也可按 ⌥↑ 上移或 ⌥↓ 下移")
    }
    .frame(width: ShotBatchPanelSelection.listWidth, height: ShotBatchPanelSelection.rowHeight - 4)
    .background(active ? Color.foldOrange.opacity(0.12) : Color.studioPanel, in: shape)
    .overlay { if active { shape.strokeBorder(Color.studioAccent, lineWidth: 1.5).allowsHitTesting(false) } }
    .opacity(sorting?.source == index ? 0.48 : 1)
    .overlay {
      if let sorting, sorting.target == index, sorting.source != index {
        Capsule().fill(Color.studioAccent).frame(height: 3)
          .frame(maxHeight: .infinity, alignment: sorting.source < index ? .bottom : .top)
      }
    }
    .padding(.vertical, 2)
  }

  private func reorder(_ url: URL, from index: Int) -> some Gesture {
    DragGesture(minimumDistance: 4, coordinateSpace: .named("shot-batch-order"))
      .updating($sorting) { value, state, _ in
        state = ShotBatchPanelSelection.destination(value.location, count: batch.files.count)
          .map { (index, $0) }
      }
      .onEnded { value in
        guard let target = ShotBatchPanelSelection.destination(value.location, count: batch.files.count),
          order.indices.contains(index), order[index] == url else { return }
        move(url, to: target)
      }
  }

  private func move(_ url: URL, to index: Int) {
    guard !batch.delivering, order.indices.contains(index), order[index] != url, order.contains(url)
    else { return }
    batch.panelSelection.show(url)
    batch.move(url, to: index)
    focused = true
  }

  @ViewBuilder private var preview: some View {
    if let index = current {
      let file = batch.files[index]
      VStack(spacing: 8) {
        HStack(spacing: 6) {
          Text("第 \(index + 1) 张").font(.headline).monospacedDigit()
          if !batch.panelSelection.contains(file.url) {
            Text("未勾选").font(.caption).foregroundStyle(Color.studioDetail)
              .panelHint("按空格勾选这张截图")
          }
          Spacer()
          Button("上移", systemImage: "arrow.up") { move(file.url, to: index - 1) }
            .keyboardShortcut(.upArrow, modifiers: .option)
            .disabled(index == 0).panelHint("上移这张截图（⌥↑）")
          Button("下移", systemImage: "arrow.down") { move(file.url, to: index + 1) }
            .keyboardShortcut(.downArrow, modifiers: .option)
            .disabled(index + 1 == order.count).panelHint("下移这张截图（⌥↓）")
          Button("移除", systemImage: "minus.circle") { batch.remove(file.url) }
            .panelHint("从本批移除（⌫），可按 ⌘Z 撤销")
        }
        ShotBatchPanelPreview(input: file).id(file.url)
          .padding(10)
          .background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 10))
      }.frame(maxWidth: .infinity)
    }
  }

  private var status: some View {
    let files = selected
    let prompt: String
    if batch.needsReviewRecovery { prompt = ShotBatch.Failure.changed.rawValue }
    else if files.isEmpty { prompt = "勾选要复制、拖出或保存的截图" }
    else { prompt = "" }
    return HStack(spacing: 10) {
      Text(batch.message.isEmpty ? prompt : batch.message).font(.callout)
        .foregroundStyle(batch.message.isEmpty ? Color.studioDetail : Color.studioAccent)
        .lineLimit(2, reservesSpace: true).truncationMode(.middle).help(batch.message)
      Spacer()
      recoverShelf
      if let waiting {
        Button("取消等待", action: waiting.cancelWaiting)
          .keyboardShortcut(.cancelAction)
          .panelHint("停止等待尚未接收的图片，已写入或正在写入的副本会保留")
      } else {
        Label(files.count == batch.files.count ? "全部拖出" : files.isEmpty ? "拖出所选" : "拖出所选 \(files.count) 张",
          systemImage: "arrow.up.right.square")
          .font(.callout.weight(.medium)).padding(.horizontal, 12).frame(height: 30)
          .modifier(ClayPlate()).fixedSize()
          .overlay { dragSource(files, accesses: batch.accesses) }
          .disabled(files.isEmpty || batch.delivering)
          .opacity(files.isEmpty || batch.delivering ? 0.45 : 1)
          .panelHint("按列表顺序拖到其他应用，截图留在本批")
      }
    }
  }

  private func dragSource(_ files: [ShelfImageInput], accesses: [URL: ShelfAccess], preview: URL? = nil) -> some View {
    ShelfDrag(urls: files.map(\.url), accesses: accesses, validateDrag: {
      guard !batch.delivering, !files.isEmpty else { return false }
      let urls = files.map(\.url)
      guard preview.map(order.contains) ?? (urls == selected.map(\.url)) else {
        batch.message = "所选截图已变化，请重新拖出。"
        return false
      }
      for file in files {
        do { try file.verify() }
        catch {
          let title = order.firstIndex(of: file.url).map { "第 \($0 + 1) 张截图" } ?? "截图"
          batch.message = "\(title)已变化或无法读取。请重新截图或取消勾选后重试。"
          return false
        }
      }
      return true
    }, onDragFailure: { batch.message = $0 }, onWaiting: { waiting = $0 }, onClick: {
      guard !batch.delivering else { return }
      if let preview { batch.panelSelection.show(preview); focused = true }
      else { batch.message = "按住此处拖到其他应用，再松开鼠标" }
    }, onDrag: { began, operation in
      draggingFiles = began
      if began {
        batch.delivering = true
        batch.message = "等待目标应用接收 \(files.count) 张截图"
      } else { batch.finishDrag(operation) }
    })
    .allowsHitTesting(!batch.delivering && !files.isEmpty)
  }
}
