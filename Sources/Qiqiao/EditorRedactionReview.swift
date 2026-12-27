import SwiftUI

// One review owns one flat revision of the editor canvas. A dismissed
// request can finish inside Vision but can no longer publish suggestions.
@MainActor @Observable final class EditorRedactions {
  private(set) var task: Task<Void, Never>?
  private(set) var image: CGImage?
  var suggestions: [RedactionSuggestion] = []
  var active: Bool { task != nil || image != nil }

  func begin(_ source: CGImage, marks: [Mark], notice: @escaping (String) -> Void) {
    cancel()
    task = Task {
      do {
        let found = try await EditorRedactionFinder.find(in: source, marks: marks)
        guard !Task.isCancelled else { return }
        guard !found.isEmpty else {
          task = nil
          notice("未找到可遮挡内容，请检查图片，必要时手动添加实色遮挡")
          return
        }
        // Only the review UI needs a full image. Keep it out of the
        // recognition peak and do not render it on empty or cancelled reads.
        guard let visible = try await Capture.readable(source, marks: marks) else {
          throw CocoaError(.fileReadTooLarge)
        }
        try Task.checkCancellation()
        task = nil
        suggestions = found
        image = visible
      } catch {
        guard !Task.isCancelled else { return }
        task = nil
        notice(error is ReadingWorker.Failure ? "查找超时，可重试或手动添加实色遮挡" : "查找失败，可手动添加实色遮挡")
      }
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
    image = nil
    suggestions = []
  }

  func takeSelection() -> [Mark] {
    defer { cancel() }
    return suggestions.filter(\.selected).map { $0.asMark() }
  }

  func select(_ value: Bool, at index: Int, id: UUID) {
    guard suggestions.indices.contains(index), suggestions[index].id == id else { return }
    suggestions[index].selected = value
  }
}

struct EditorRedactionReview: View {
  let session: EditorRedactions
  let apply: () -> Void
  @State private var highlighted: UUID?

  var body: some View {
    if let image = session.image {
      let count = session.suggestions.filter(\.selected).count
      let all = count == session.suggestions.count
      VStack(spacing: 14) {
        HStack(spacing: 12) {
          Label("遮挡预览", systemImage: "eye.slash").font(.headline)
          Text("点击图中区域或勾选右侧项目").foregroundStyle(Color.studioDetail)
          Spacer()
        }
        HStack(spacing: 14) {
          Image(decorative: image, scale: 1).resizable().scaledToFit()
            .overlay { regions }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.studioRail, in: RoundedRectangle(cornerRadius: 10))
          VStack(spacing: 10) {
            HStack {
              Text("识别到 \(session.suggestions.count) 处").font(.headline)
              Spacer()
              SelectAllButton(clear: all) {
                for i in session.suggestions.indices { session.suggestions[i].selected = !all }
              }
            }
            Divider()
            ScrollView {
              LazyVStack(spacing: 4) {
                ForEach(Array(session.suggestions.enumerated()), id: \.element.id) { n, item in
                  Toggle(isOn: Binding(get: { item.selected }, set: { session.select($0, at: n, id: item.id) })) {
                    HStack(spacing: 8) {
                      number(n, selected: item.selected)
                      Text(item.category.rawValue)
                      Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                  }
                  .toggleStyle(.checkbox)
                  .accessibilityLabel("第 \(n + 1) 处，\(item.category.rawValue)")
                  .padding(7)
                  .background(highlighted == item.id ? Color.studioRail : .clear, in: RoundedRectangle(cornerRadius: 7))
                  .onHover { focus(item.id, inside: $0) }
                }
              }
            }
          }.padding(12).frame(width: 198).bed(12)
        }
        HStack {
          Text("请检查有无遗漏。应用后可按 ⌘Z 撤销。").foregroundStyle(Color.studioDetail)
          Spacer()
          Button("取消", action: session.cancel).keyboardShortcut(.cancelAction)
          Button("遮挡 \(count) 处", action: apply).keyboardShortcut(.defaultAction)
            .buttonStyle(ClayButton(primary: true)).disabled(count == 0)
        }
      }
      .padding(18).background(Color.cream)
    } else {
      VStack(spacing: 14) {
        ProgressView("正在本机查找可遮挡内容…")
        Button("取消查找", action: session.cancel).keyboardShortcut(.cancelAction)
      }
      .padding(22).background(Color.cream, in: RoundedRectangle(cornerRadius: 14))
      .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.20))
    }
  }

  private func focus(_ id: UUID, inside: Bool) {
    if inside { highlighted = id }
    else if highlighted == id { highlighted = nil }
  }

  private func number(_ index: Int, selected: Bool) -> some View {
    Text(String(index + 1)).font(.caption.bold().monospacedDigit()).foregroundStyle(.white)
      .padding(.horizontal, 4).frame(minWidth: 20, minHeight: 20)
      .background(selected ? Color.studioAction : .black, in: Capsule())
      .overlay(Capsule().stroke(.white, lineWidth: 1))
  }

  // Hit testing and the black fill use the same normalized top-left
  // coordinates as the exported marks. Badges are only part of this view.
  private var regions: some View {
    GeometryReader { geo in
      ForEach(Array(session.suggestions.enumerated()), id: \.element.id) { i, item in
        let box = item.unitRect.applying(CGAffineTransform(scaleX: geo.size.width, y: geo.size.height))
        let stroke = StrokeStyle(lineWidth: highlighted == item.id ? 3 : 1.5, dash: item.selected ? [] : [4, 3])
        let toggle = { session.select(!item.selected, at: i, id: item.id) }
        Button(action: toggle) {
          Rectangle().fill(item.selected ? Color.black : Color.clear)
            .overlay(Rectangle().stroke(.white, lineWidth: stroke.lineWidth + 1))
            .overlay(Rectangle().stroke(Color.studioAction, style: stroke))
            .frame(width: box.width, height: box.height)
            .frame(minWidth: 18, minHeight: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { focus(item.id, inside: $0) }
        .position(x: box.midX, y: box.midY)
        Button(action: toggle) { number(i, selected: item.selected) }
          .buttonStyle(.plain).focusable(false)
          .onHover { focus(item.id, inside: $0) }
          .position(x: box.minX >= 26 ? box.minX - 13 : min(geo.size.width - 11, box.maxX + 13),
                    y: min(geo.size.height - 11, max(11, box.midY)))
      }
    }.accessibilityHidden(true)
  }
}

#if PREVIEW_FIXTURES
  @MainActor enum EditorRedactionStudy {
    static func image() -> CGImage? {
      let render = ImageRenderer(content:
        VStack(alignment: .leading, spacing: 24) {
          Text("交付清单").font(.system(size: 30, weight: .semibold))
          Divider()
          Text("工作邮箱     studio@example.com")
          Text("联系邮箱     help@example.org")
          Text("交付时间     星期五 14:30")
        }.font(.system(size: 22, design: .monospaced))
          .padding(46).frame(width: 600, height: 360).foregroundStyle(.black).background(.white))
      render.scale = 2
      return render.cgImage
    }

    static func check(_ activity: EditorActivity, in panel: NSWindow) async {
      let session = activity.redactions
      await session.task?.value
      try? await Task.sleep(for: .milliseconds(180))
      guard session.suggestions.map(\.category) == [.email, .email], session.image != nil
      else { print("review expected=2 found=\(session.suggestions.count)"); exit(36) }
      let apply = CommandLine.arguments.contains("--editor-redactions-apply")
      let cancel = CommandLine.arguments.contains("--editor-redactions-cancel")
      print("review areas=2")
      guard apply || cancel else { return }
      func key(_ character: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) async {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
          characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code),
          panel.performKeyEquivalent(with: event)
        else { print("review key not handled \(code)"); exit(37) }
        try? await Task.sleep(for: .milliseconds(250))
      }
      // Exercise the canvas hit area and the matching checkbox through AppKit.
      // Coordinates are points from the top left of the 900 x 620 fixture.
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let point = apply ? CGPoint(x: 350, y: 620 - 366) : CGPoint(x: 751, y: 620 - 192)
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1) else { exit(41) }
        NSApp.postEvent(event, atStart: true)
        try? await Task.sleep(for: .milliseconds(110))
      }
      guard session.suggestions.map(\.selected) == [true, false] else {
        print("review unexpected selection", session.suggestions.map(\.selected), panel.frame.size)
        exit(42)
      }
      if apply { await key("\r", 36) } else { await key("\u{1b}", 53) }
      guard !session.active, activity.appliedMasks == (apply ? 1 : 0) else { exit(38) }
      if apply {
        await key("z", 6, .command)
        guard activity.appliedMasks == 0 else { exit(39) }
        await key("z", 6, [.command, .shift])
        guard activity.appliedMasks == 1 else { exit(40) }
      }
      print(apply ? "review selected=1 apply=1 undo=0 redo=1" : "review cancel=ok applied=0")
    }
  }
#endif
