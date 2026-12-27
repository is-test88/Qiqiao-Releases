import SwiftUI

extension PickerSession {
  func enqueue(_ item: Clip) {
    guard canSearch, !executing, !model.historyStorage.restoring, !model.clipMigration.busy,
      !item.expired(at: Date()), rows.contains(where: ClipVersion(item).matches) else { return }
    model.queue.enqueue(item.id)
    didEnqueue()
  }

  func didEnqueue() {
    setQueueMode(true)
    target = nil
    model.collectingCopies = false
  }

  func advanceQueue() {
    guard executing, canSearch, PasteTarget.sessionActive else { return }
    if progress.pauseReason != nil { resumeQueue() }
    else {
      yieldQueueFocus()
      progress.advanceManually(model)
    }
  }

  func queueTitles(_ ids: [UUID]) -> [UUID: String] {
    var remaining = Set(ids)
    var result: [UUID: String] = [:]
    for item in model.history.entries where remaining.remove(item.id) != nil {
      let text = String(item.title.prefix(120)).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
      result[item.id] = text.isEmpty ? item.cardName : text
      if remaining.isEmpty { break }
    }
    return result
  }
}

struct QueueNumber: View {
  static let columnWidth: CGFloat = 28
  let position: Int
  var body: some View {
    Text(String(position + 1)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
      .foregroundStyle(Color.studioAccent).lineLimit(1).minimumScaleFactor(0.75).frame(width: Self.columnWidth)
      .accessibilityLabel("队列第 \(position + 1) 条")
  }
}

struct QueueStartButton: View {
  let session: PickerSession
  var body: some View {
    let queue = session.model.queue
    Button {
      if queue.revision == session.model.queue.revision { session.startQueue() }
    } label: {
      HStack(spacing: 5) {
        Text("开始连续粘贴")
        if !queue.ids.isEmpty { Text("\(queue.ids.count) 条").monospacedDigit() }
        Image(systemName: "return").font(.caption)
      }.frame(minWidth: 144)
    }.buttonStyle(PanelAction(primary: true)).disabled(queue.ids.isEmpty).fixedSize()
  }
}

struct PickerQueue: View {
  static let extraHeight: CGFloat = 90
  let session: PickerSession
  private var model: Model { session.model }
  @State private var chipFrames: [Int: CGRect] = [:]
  @State private var dragging: (index: Int, revision: UUID, point: CGPoint)?
  @Namespace private var strip

  private func destination(_ point: CGPoint) -> Int? {
    chipFrames.first { $0.value.insetBy(dx: -3, dy: -4).contains(point) }?.key
  }

  var body: some View {
    let queue = model.queue
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        Button { session.setQueueMode(false) } label: {
          Label("返回历史", systemImage: "chevron.left")
        }.buttonStyle(.plain)
        Spacer(minLength: 0)
        if !queue.ids.isEmpty { PasteQueueMenu(session: session) }
        Button {
          if !model.recording { model.setRecording(true) }
          model.collectingCopies = model.recording && !model.collectingCopies
        } label: {
          Label(model.collectingCopies ? "收集中" : model.recording ? "收集复制" : "开启记录并收集",
            systemImage: model.collectingCopies ? "pause.circle.fill" : "plus.circle")
        }.buttonStyle(.plain).labelStyle(.iconOnly).frame(width: 24, height: 24)
          .panelHint(model.collectingCopies ? "暂停收集新复制的内容" : "新复制的内容会自动加入队列")
        Menu {
          Button("按原格式开始粘贴") { session.startQueue(format: .original) }
            .disabled(queue.ids.isEmpty)
          Button("将上一条放回队列") { model.queue.undo() }.disabled(queue.completed.isEmpty)
          Button("清空队列，保留历史", role: .destructive) {
            model.queue = PasteQueue()
          }.disabled(queue.ids.isEmpty && queue.completed.isEmpty)
        } label: { Image(systemName: "ellipsis.circle") }
          .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("更多队列操作")
      }.frame(height: 30)
        .overlay { QueueStartButton(session: session) }
      HStack(spacing: 8) {
        if queue.ids.isEmpty {
          Text("点选下方记录，拖动已选记录调整顺序").foregroundStyle(.secondary)
          Spacer()
        } else {
          pending(queue)
        }
      }.frame(height: 38)
    }.font(.callout).buttonStyle(PanelAction()).padding(.horizontal, 8)
      .frame(height: Self.extraHeight - 8)
      .background(Color.studioAccent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
  }

  private func pending(_ queue: PasteQueue) -> some View {
    let titles = session.queueTitles(queue.ids)
    let dropIndex = dragging.flatMap { $0.revision == queue.revision ? destination($0.point) : nil }
    return ScrollViewReader { reader in
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(spacing: 6) {
          ForEach(queue.ids.indices, id: \.self) { index in
            HStack(spacing: 5) {
              Text(String(index + 1)).bold().foregroundStyle(Color.studioAccent)
              Text(verbatim: titles[queue.ids[index]] ?? "").lineLimit(1).truncationMode(.middle).frame(maxWidth: 126)
              Button {
                if queue.revision == model.queue.revision { model.queue.remove(at: index) }
              } label: { Image(systemName: "xmark.circle.fill") }
                .accessibilityLabel("移出第 \(index + 1) 条")
            }.padding(.horizontal, 8).frame(height: 29)
              .background(dropIndex == index ? Color.studioAccent.opacity(0.22) : Color.studioPanel,
                in: RoundedRectangle(cornerRadius: 7))
              .contentShape(Rectangle())
              .onGeometryChange(for: CGRect.self) { [strip] in $0.frame(in: .named(strip)) } action: { frame in
                chipFrames[index] = frame
              }
              .onDisappear { chipFrames[index] = nil }
              .opacity(dragging?.index == index ? 0.55 : 1)
              .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(strip))
                .onChanged { value in
                  dragging = (index, dragging?.revision ?? queue.revision, value.location)
                }
                .onEnded { value in
                  defer { dragging = nil }
                  guard let dragging, !session.executing, let target = destination(value.location) else { return }
                  model.queue.move(from: dragging.index, to: target, expected: dragging.revision)
                })
              .id(index)
          }
        }.buttonStyle(.plain)
      }.coordinateSpace(name: strip)
      .onChange(of: queue.revision) { dragging = nil }
      .onChange(of: queue.ids.count) { old, count in
        if count > old { reader.scrollTo(queue.newestFirst ? 0 : count - 1) }
      }
    }.frame(maxWidth: .infinity)
  }
}

private struct QueueDragArea: NSViewRepresentable {
  final class Handle: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }
  func makeNSView(context: Context) -> Handle { Handle() }
  func updateNSView(_ view: Handle, context: Context) {}
}

struct RunningQueue: View {
  let session: PickerSession
  private var model: Model { session.model }

  var body: some View {
    let queue = model.queue
    let ids = queue.completed + queue.ids
    let titles = session.queueTitles(ids)
    let cursor = queue.completed.count
    let done = queue.ids.isEmpty
    let progress = session.progress
    let ready = queue.prepared != nil && progress.pauseReason == nil
    VStack(spacing: 7) {
      HStack(spacing: 8) {
        HStack {
          Image(systemName: "list.number").foregroundStyle(Color.studioAccent)
          Text(done ? "连续粘贴" : progress.pauseReason ?? (progress.active ? "连续粘贴" : "手动确认"))
            .bold().lineLimit(1).minimumScaleFactor(0.85)
          Spacer()
          if !done { Text("剩余 \(queue.ids.count) 条").foregroundStyle(.secondary).monospacedDigit() }
        }.overlay(QueueDragArea()).help("拖动移动队列")
        Button(action: session.close) { Image(systemName: "xmark").frame(width: 24, height: 24) }
          .accessibilityLabel("关闭连续粘贴")
      }.frame(height: 26)
      ScrollViewReader { reader in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(ids.indices, id: \.self) { i in
              row(titles[ids[i]] ?? "", index: i, pasted: i < cursor, current: i == cursor && ready)
                .id(i)
            }
          }
        }.onChange(of: cursor, initial: true) { _, current in
          if !ids.isEmpty { reader.scrollTo(min(current, ids.count - 1), anchor: .center) }
        }
      }.frame(height: CGFloat(min(5, max(1, ids.count))) * 38)
      HStack {
        if done {
          Label("已全部完成", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
        } else if session.progress.active {
          Button("暂停") { progress.pause() }
        } else if ready {
          Button("确认已粘贴") { session.advanceQueue() }
        } else {
          Button("继续粘贴") { session.resumeQueue() }
            .help("重新复制当前条目，再按 ⌘V 粘贴")
        }
        Spacer()
        if cursor > 0 {
          Button("上一条") { session.resumeQueue(previous: true) }.help("回到上一条，不撤销已粘贴的内容")
        }
        if !done { Button("调整顺序") { session.editQueue() } }
      }.frame(height: 26).font(.callout).foregroundStyle(Color.studioAccent)
    }.buttonStyle(.plain).focusable(false)
      .task {
        // The history recorder may be off. Watch only the change counter while the HUD is visible.
        while !Task.isCancelled && session.executing && !model.queue.ids.isEmpty {
          progress.reconcile(model)
          do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
      }
      .task(id: done) {
        guard done else { return }
        do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
        if session.executing && model.queue.ids.isEmpty { session.close() }
      }
  }

  private func row(_ text: String, index: Int, pasted: Bool, current: Bool) -> some View {
    HStack(spacing: 9) {
      if pasted {
        Text("✓").bold().frame(width: 24)
      } else {
        Text(String(index + 1)).monospacedDigit().frame(width: 24)
      }
      Text(verbatim: text).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 0)
      Text("⌘V").font(.callout.bold()).opacity(current ? 1 : 0).accessibilityHidden(!current)
    }.padding(.horizontal, 7).frame(height: 34)
      .foregroundStyle(current ? Color.studioAccent : pasted ? Color(nsColor: .secondaryLabelColor) : Color.primary)
      .background(current ? Color.studioAccent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
      .frame(height: 38)
      .accessibilityElement(children: .combine)
      .accessibilityLabel("第 \(index + 1) 条，" + (current ? "下次粘贴" : pasted ? "已粘贴" : "待粘贴") + "，" + text)
  }
}
