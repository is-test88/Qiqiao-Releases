import SwiftUI

@MainActor enum WorkspaceWindow {
  // At this width the content well fits four 202 pt clipboard cards and their gutters.
  static let initial = CGSize(width: 1064, height: 632)
  static let regular = CGSize(width: 880, height: 560)
  // Existing editors need a 652 pt inner width.
  static let minimum = CGSize(width: 864, height: 520)
  static func launchSize(available: CGSize, preferred: CGSize?) -> CGSize? {
    guard available.width >= minimum.width, available.height >= minimum.height else { return nil }
    // Avoid taking the whole screen on smaller displays. An explicit resize takes priority.
    let natural = CGSize(
      width: available.width >= initial.width + 160 ? initial.width : regular.width,
      height: available.height >= initial.height + 80 ? initial.height : regular.height)
    let requested = preferred ?? natural
    return CGSize(
      width: min(available.width, max(minimum.width, requested.width)),
      height: min(available.height, max(minimum.height, requested.height)))
  }

  /// A second display can disappear with only the action area on it. Preserve a
  /// spanning window when its controls are still reachable across the displays.
  static func recoveredFrame(_ frame: CGRect, visibleFrames: [CGRect]) -> CGRect? {
    let controls = CGRect(x: frame.minX + 8, y: frame.maxY - 24, width: 60, height: 20)
    let screens = visibleFrames.filter { !$0.isEmpty }
    let titleVisible = screens.contains { $0.contains(controls) }
    let content = frame.insetBy(dx: 8, dy: 8)
    let corners = [
      CGPoint(x: content.maxX, y: content.maxY),
      CGPoint(x: content.maxX, y: content.minY),
      CGPoint(x: content.minX, y: content.minY),
    ]
    if titleVisible && corners.allSatisfy({ point in screens.contains { $0.contains(point) } }) {
      return nil
    }
    func area(_ screen: CGRect) -> CGFloat {
      let overlap = screen.intersection(frame)
      return overlap.isNull ? 0 : overlap.width * overlap.height
    }
    let fitting = screens.filter { $0.width >= minimum.width && $0.height >= minimum.height }
    guard let screen = (fitting.isEmpty ? screens : fitting).max(by: { area($0) < area($1) })
    else { return nil }
    let width = max(minimum.width, min(frame.width, screen.width))
    let height = max(minimum.height, min(frame.height, screen.height))
    let x = max(screen.minX, min(frame.minX, screen.maxX - width))
    let y = min(screen.maxY - height, max(frame.minY, screen.minY))
    let result = CGRect(x: x, y: y, width: width, height: height)
    return result == frame ? nil : result
  }

  static let sidebar: CGFloat = 180
  static let headerTop: CGFloat = 34
  static let headerHeight: CGFloat = 36
  static let style: NSWindow.StyleMask = [
    .titled, .closable, .miniaturizable, .resizable, .fullSizeContentView,
  ]
}

struct WorkspaceNavigation<Search: View>: View {
  let model: Model
  let select: (Module) -> Void
  let settings: () -> Void
  @ViewBuilder var search: () -> Search

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        SidebarBird(model: model)
        Text("七巧").font(StudioTitle.font("七巧", size: 25)).tracking(0.8)
        Spacer(minLength: 0)
      }.padding(.horizontal, 8).frame(height: WorkspaceWindow.headerHeight)
      search().padding(.vertical, 14)
      VStack(spacing: 3) {
        ForEach(Module.allCases, id: \.self) { tab in
          let active = model.tab == tab && !model.settings && model.query.isEmpty
          Button {
            select(tab)
          } label: {
            HStack(spacing: 9) {
              Image(systemName: tab.symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(active ? Color.studioAccent : Color.studioDetail)
                .frame(width: 22, height: 22).accessibilityHidden(true)
              Text(tab.rawValue).foregroundStyle(active ? Color.studioAccent : Color.studioInk)
                .font(.system(size: 13.5, weight: .medium))
                .lineLimit(1).fixedSize()
              Spacer(minLength: 0)
            }.padding(.horizontal, 10).frame(height: 38)
              .overlay(alignment: .trailing) {
                if tab == .paste && !active && model.clipEditor?.hasChanges == true {
                  Image(systemName: "pencil").font(.caption).padding(.trailing, 8)
                    .accessibilityLabel("有未完成的编辑").help("返回剪贴板继续编辑")
                }
              }
              .background {
                if active {
                  StudioGlass(surface: .selection).allowsHitTesting(false)
                }
              }
          }.buttonStyle(SoftPress(raised: false)).accessibilityAddTraits(active ? .isSelected : [])
        }
      }
      // Keep both ends anchored when the running session adds a stop button.
      VStack(spacing: 2) {
        Spacer(minLength: 0)
        if model.power.active && (model.tab != .awake || model.settings || !model.query.isEmpty) {
          Button {
            model.power.stop()
            model.say("已停止唤醒")
          } label: {
            HStack(spacing: 9) {
              Image(systemName: "stop.circle").font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(Color.studioAccent)
                .frame(width: 22, height: 22).accessibilityHidden(true)
              Text("停止唤醒").font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.studioAccent).lineLimit(1)
              Spacer(minLength: 0)
            }.padding(.horizontal, 10).frame(height: 32)
          }.buttonStyle(SoftPress(raised: false))
        }
        Color.studioLine.opacity(0.6).frame(height: 0.5).padding(.horizontal, 6).padding(.vertical, 5)
        Button(action: settings) {
          let active = model.settings && model.query.isEmpty
          HStack(spacing: 9) {
            Image(systemName: model.settings ? "arrow.left" : "gearshape")
              .font(.system(size: 14.5, weight: .medium))
              .foregroundStyle(active ? Color.studioAccent : Color.studioDetail)
              .frame(width: 22, height: 22).accessibilityHidden(true)
            Text(model.settings ? "返回工具" : "七巧设置")
              .font(.system(size: 13.5, weight: .medium))
              .foregroundStyle(active ? Color.studioAccent : Color.studioInk).lineLimit(1)
            Spacer(minLength: 0)
            if !model.settings && model.updater.hasAvailableUpdate {
              Circle().fill(Color.studioAccent).frame(width: 7, height: 7)
                .accessibilityLabel("有新版本可用")
            } else if !model.settings {
              Text("⌘,").font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.studioDetail.opacity(0.75))
                .accessibilityHidden(true)
            }
          }.padding(.horizontal, 10).frame(height: 36)
        }.buttonStyle(SoftPress(raised: false))
          .keyboardShortcut(",", modifiers: .command).panelHint(model.settings ? "返回工具 ⌘," : "七巧设置 ⌘,")
      }
    }.padding(.horizontal, 12).padding(.top, WorkspaceWindow.headerTop).padding(.bottom, 12)
      .frame(width: WorkspaceWindow.sidebar)
      .background { StudioGlass(surface: .rail).allowsHitTesting(false) }
      .overlay(alignment: .trailing) { Color.studioLine.frame(width: 0.5).allowsHitTesting(false) }
  }
}

struct WorkspaceCapture: View {
  let model: Model

  private func tool(_ title: String, _ symbol: String, _ action: QuickAction? = nil, hint: String? = nil,
                    run: @escaping () -> Void) -> some View {
    Button(action: run) {
      VStack(spacing: 7) {
        Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(Color.studioAccent)
        Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
      }.frame(maxWidth: .infinity).frame(height: 66).contentShape(Rectangle())
    }.buttonStyle(SoftPress(radius: 9))
      .panelHint((hint ?? title) + (action.flatMap { model.shortcut.activeLabel(for: $0) }.map { "（" + $0 + "）" } ?? ""))
  }

  var body: some View {
    WorkspacePage {
      WorkspaceGroup("截取屏幕") {
        HStack(spacing: 8) {
          tool("选取区域", "viewfinder", .area, hint: "自由选择时按住 Shift 点选多个窗口，回车合成") { model.capture(.area) }
          tool(model.shotBatch.map { "本批 \($0.count) 张" } ?? "连续截图", "rectangle.stack",
               hint: "截取多张图片后可排序、拖出或导出", run: model.openShotBatch)
          tool("单个窗口", "macwindow", .shotWindow) { model.capture(.window) }
          tool("多窗口合成", "macwindow.on.rectangle", .shotWindows, hint: "逐个点选窗口，回车合成。可能显示被遮挡的内容") { model.capture(.windows) }
            .accessibilityHint("逐个选择，回车合成。可能显示被遮挡的内容")
          tool("主屏幕", "display", .shotScreen) { model.capture(.screen) }
          tool("滚动长截图", "rectangle.portrait", .shotLong) { model.longCapture() }
        }
      }
      HStack(alignment: .top, spacing: 12) {
        WorkspaceGroup("识别与取色") {
          HStack(spacing: 8) {
            tool("提取文字", "text.viewfinder", .ocr) { model.capture(.text) }
            tool("识别二维码", "qrcode.viewfinder", .shotQR, hint: "只展示二维码内容，不自动打开链接") { model.capture(.qr) }
            tool("取色", "eyedropper", .color, hint: "复制十六进制颜色值") { model.sample() }
          }
        }
        WorkspaceGroup("打开并标注") {
          HStack(spacing: 8) {
            tool("打开图片", "photo") { model.importImage(clipboard: false) }
            tool("剪贴板图片", "clipboard") { model.importImage(clipboard: true) }
          }
        }
      }
      HStack(spacing: 12) {
        Button("截图选项…") { model.configure(.capture) }
        Text(model.shotOptions.summary).lineLimit(2).help(model.shotOptions.summary)
        Spacer(minLength: 6)
        Button {
          model.editingFeedback = true
        } label: {
          Label("完成反馈", systemImage: "bell")
        }
        .panelHint("提示音、触控板触感和系统通知")
      }
    }.disabled(model.busy)
  }
}

#if DEBUG || PREVIEW_FIXTURES
  struct WorkspaceFocusSample {
    var session: Bool
    var onConsole: Bool?
    var locked: Bool?
    var displayActive: Bool
    var asleep: Bool
    var loginWindow: Bool
    var everActive: Bool
    var active: Bool
    var key: Bool
    var history: Bool

    // Classify a failed prerequisite only. Never count a missing foreground as a pass.
    var reason: String {
      if active && key && history { return "ready" }
      if !session || onConsole == false || locked == true || loginWindow || asleep || !displayActive {
        return "desktop-unavailable"
      }
      if !active { return everActive ? "activation-lost" : "activation-not-observed" }
      return key ? "history-missing" : "panel-not-key"
    }
  }
#endif

#if PREVIEW_FIXTURES
  // Track the real button through layout changes without invoking its action directly.
  struct ManagementTarget: NSViewRepresentable {
    enum Kind {
      case management, shortcuts, editor, search, clearSearch, wakeTiming, wakeStart, appearanceOpen, appearanceBack
      case barMatch, barSections, barRecovery
    }
    var kind: Kind = .management
    final class Marker: NSView {
      var kind = Kind.management
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.kind = kind }
  }

  struct HistoryBackupTarget: NSViewRepresentable {
    final class Marker: NSView {
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
  }

  extension Host {
    /// Exercise the hosted text editor, including destruction and re-creation of its NSView.
    func verifyDraftRoundTrip() async {
      func editor(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView, !text.isFieldEditor,
          text.enclosingScrollView?.verticalScroller is DraftScroller { return text }
        for subview in view.subviews {
          if let text = editor(in: subview) { return text }
        }
        return nil
      }
      func settle() async { try? await Task.sleep(for: .milliseconds(280)) }
      guard let text = editor(in: panel.contentView), model.tab == .paste else { exit(119) }
      let original = text.string
      let addition = " · 未复制的修改"
      text.insertText(addition, replacementRange: NSRange(location: original.utf16.count, length: 0))
      await settle()
      let expected = original + addition
      guard text.string == expected else { exit(120) }
      capturePasteTarget = { _ in nil }
      let selection = NSRange(location: 1, length: 2)
      text.setSelectedRange(selection)
      for path in ["search", "settings", "module", "sleep", "close"] {
        switch path {
        case "search": model.query = "取色"
        case "settings": model.settings = true
        case "module": model.select(.awake)
        case "sleep": clearDesktopContent(Notification(name: NSWorkspace.willSleepNotification))
        default: panel.performClose(nil)
        }
        await settle()
        if path == "close" || path == "sleep" {
          guard !panel.isVisible else { exit(123) }
          show()
          guard panel.isVisible else { exit(124) }
        }
        model.select(.paste)
        // SwiftUI may mount the replacement editor after the navigation event.
        await settle()
        let deadline = ContinuousClock.now + .seconds(1)
        var restored = editor(in: panel.contentView)
        while (restored?.string != expected || restored?.selectedRange() != selection),
          ContinuousClock.now < deadline {
          try? await Task.sleep(for: .milliseconds(40))
          restored = editor(in: panel.contentView)
        }
        let matched = restored?.string == expected && restored?.selectedRange() == selection
        print("draft restored", path, matched)
        if !matched {
          print("editor present", restored != nil, "text matches", restored?.string == expected,
            "selection matches", restored?.selectedRange() == selection)
        }
        guard matched else { exit(121) }
      }
      model.history = History()
      await settle()
      guard editor(in: panel.contentView) == nil else { exit(122) }
      print("draft source removed")
    }

    /// Post inside this app so the transparent drag destination sees the actual mouse event.
    private func click(_ x: CGFloat, _ y: CGFloat, count: Int = 1) async {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        guard let event = NSEvent.mouseEvent(
          with: type, location: CGPoint(x: x, y: panel.frame.height - y), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, eventNumber: 1, clickCount: count, pressure: 1)
        else { exit(91) }
        NSApp.postEvent(event, atStart: true)
        try? await Task.sleep(for: .milliseconds(110))
      }
    }

    func verifyHistoryBackup() async {
      let flow = model.clipMigration
      let before = model.history.entries.map(\.id)
      guard model.settings, before.count == 1, !flow.active else { exit(182) }
      panel.makeKeyAndOrderFront(nil)
      try? await Task.sleep(for: .milliseconds(250))
      func target(in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if view is HistoryBackupTarget.Marker { return view }
        for child in view.subviews {
          if let found = target(in: child) { return found }
        }
        return nil
      }
      for _ in 0..<20 {
        guard let button = target(in: panel.contentView), !button.bounds.isEmpty,
          !button.isHiddenOrHasHiddenAncestor else {
          try? await Task.sleep(for: .milliseconds(50))
          continue
        }
        if button.visibleRect.contains(button.bounds) {
          let rect = button.convert(button.bounds, to: nil)
          await click(rect.midX, panel.frame.height - rect.midY)
          break
        }
        button.scrollToVisible(button.bounds)
        try? await Task.sleep(for: .milliseconds(80))
      }
      guard model.tab == .paste, !model.settings, flow.active, flow.exporting,
        flow.boardID == nil, flow.password.isEmpty, !flow.busy, !flow.applied,
        model.historyStorage.locked, model.historyStorage.conflict, model.needsSaveWarning,
        model.history.entries.map(\.id) == before, panel.attachedSheet == nil else { exit(183) }
      print("workspace history=export scope=all locked=1 no-picker")
    }

    func verifyBarAlternatives() async {
      let c = model.catalog
      guard panel.frame.size == WorkspaceWindow.minimum, model.tab == .bar,
        c.barRecents.isEmpty else { exit(164) }
      if CommandLine.arguments.contains("--bar-search-check") {
        func tapSection(_ section: BarSection) async {
          let sections = BarSection.allCases
          guard let i = sections.firstIndex(of: section) else { exit(164) }
          await tap(.barSections, fraction: (CGFloat(i) + 0.5) / CGFloat(sections.count))
        }
        guard c.section == .ordinary, c.filtered("sjgj").isEmpty else { exit(165) }
        await tap(.barMatch)
        guard c.section == .always, c.barQuery == "sjgj", c.barRecents.isEmpty else { exit(166) }
        await tapSection(.always)
        guard c.section == .always, c.barQuery == "sjgj" else { exit(169) }
        var misses = 0
        c.rows.removeAll { c.rules.section($0.bundle) == .ordinary }
        c.navigateBar(to: nil) { misses += 1 }
        try? await Task.sleep(for: .milliseconds(150))
        guard misses == 1, c.section == .always, c.barQuery == "sjgj" else { exit(170) }
        await tapSection(.privateItems)
        guard c.section == .privateItems, c.barQuery.isEmpty else { exit(171) }
        print("workspace bar=miss-retained same=retained private=cleared")
      } else {
        let original = model.divider.recovery
        guard original != nil, model.divider.mode == .expanded else { exit(167) }
        var requests = 0
        model.toggleBarStrip = { requests += 1 }
        await tap(.barRecovery)
        guard requests == 1, model.divider.recovery == original, model.divider.mode == .expanded,
          !model.barStrip.visible else { exit(168) }
        print("workspace bar=strip-request divider=retained isolated")
      }
    }

    func verifyShelfReadingSelection() async {
      guard model.shelf.urls.count == 3, model.tab == .shelf else { exit(177) }
      let board = NSPasteboard.withUniqueName()
      let services = model.shelfActionRunner.services
      model.shelfActionRunner.services.board = { board }
      defer {
        model.shelfActionRunner.services = services
        board.releaseGlobally()
      }
      await click(250, 285)
      await click(385, 285)
      try? await Task.sleep(for: .milliseconds(650))
      let urls = Array(model.shelf.urls.prefix(2))
      let request = ShelfMenuRequest(model: model, origin: model.deck.selected, selection: Set(urls))
      request.startReading(in: model, pending: false)
      await model.reading.task?.value
      guard model.reading.rows.map(\.name) == ["周四下午三点 · 设计评审", "example.com"] else { exit(178) }
      try? await Task.sleep(for: .milliseconds(250))
      await click(804, 123)
      guard !model.reading.active else { exit(179) }
      // An empty selection would copy all three, including the picture.
      await click(637, 478)
      guard let items = board.pasteboardItems, items.count == 2,
        items[0].string(forType: .string) == "周四下午三点 · 设计评审",
        items[1].string(forType: .URL) == "https://example.com/design"
      else {
        print("workspace reading=selection-failed", board.pasteboardItems?.count ?? 0)
        exit(180)
      }
      print("workspace reading=selection2 return copy2-of-3 isolated")
    }

    func verifyReadingControls() async {
      let session = model.reading
      guard panel.frame.size == WorkspaceWindow.minimum, session.rows.count == 3,
        session.textBatch.items.count == 2 else { exit(161) }
      let board = NSPasteboard.withUniqueName()
      model.fixtureCopyBoard = board
      defer {
        model.fixtureCopyBoard = nil
        board.releaseGlobally()
      }
      func check(_ x: CGFloat, _ y: CGFloat, _ text: String, _ receipt: String) async {
        let before = board.changeCount
        await click(x, y)
        guard session.active, board.changeCount != before, board.pasteboardItems?.count == 1,
          board.string(forType: .string) == text, board.data(forType: .URL) == nil,
          model.note == receipt else {
          print("workspace reading=failed", x, y)
          exit(162)
        }
      }
      await check(752, 182, "设计评审", "已复制文字")
      await check(742, 217, "样例甲", "已复制二维码内容")
      await check(742, 251, "样例乙", "已复制二维码内容")
      await check(752, 385, "周四下午三点", "已复制文字")
      await check(718, 109, "设计评审\n\n周四下午三点", "已合并复制 2 项文字")
      let last = board.changeCount
      await click(804, 109)
      guard !session.active, session.rows.isEmpty, board.changeCount == last else { exit(163) }
      print("workspace reading=text2 code2 combined2 return isolated")
    }

    func verifyImageControls() async {
      let job = model.imageJob
      guard panel.frame.size == WorkspaceWindow.minimum, job.count == 3,
        !job.running, job.result == nil else { exit(152) }
      if job.composing {
        let files = job.inputs
        if job.composition.output == .pdf {
          await click(695, 108)
          guard job.composition.paper == .a4 else { exit(153) }
        } else {
          await click(633, 108)
          guard job.composition.layout == .horizontal else { exit(154) }
        }
        // The last row must be reachable without scrolling, even at minimum size.
        await click(745, 247)
        guard job.inputs == [files[0], files[2], files[1]] else { exit(155) }
        await click(787, 202)
        guard job.inputs == files else { exit(156) }
      } else {
        await click(320, 158)
        guard job.options.format == .png else { exit(157) }
        await click(507, 158)
        await click(526, 198)
        guard job.options.format == .heic, job.options.quality == 100, job.limit == "1920"
        else { exit(158) }
      }
      await click(671, 463)
      guard !job.active, !job.running, job.result == nil else { exit(159) }
      print("workspace export=options third-row-if-composing return no-picker")
    }

    func verifySidebarStop() async {
      guard panel.frame.size == WorkspaceWindow.minimum, model.power.active,
        model.tab == .windows, !model.settings else { exit(148) }
      await click(73, 490)
      guard model.settings, model.power.active else { exit(149) }
      await click(73, 490)
      guard !model.settings, model.power.active else { exit(150) }
      await click(73, 454)
      guard !model.settings, !model.power.active, model.tab == .windows else { exit(151) }
      print("sidebar running=settings-return stop=released tab=windows")
    }

    func verifyAwakeTiming() async {
      let args = CommandLine.arguments
      let power = model.power
      guard model.tab == .awake, panel.frame.size == WorkspaceWindow.minimum,
        args.contains("--awake-custom"), let index = args.firstIndex(of: "--awake-minutes"),
        args.indices.contains(index + 1), let n = Int(args[index + 1]), [0, 45, 1440, 1441].contains(n),
        !power.active, !power.keepDisplay
      else { exit(142) }
      // Change modes and return before starting. Invalid minutes must never become unlimited.
      await tap(.wakeTiming, fraction: 0.75)
      await tap(.wakeTiming, fraction: 0.25)
      guard !power.active else { exit(143) }
      await tap(.wakeStart)
      let expected = (1...1440).contains(n)
      guard power.active == expected,
        !expected || abs((power.end?.timeIntervalSinceNow ?? 0) - Double(n * 60)) < 3
      else { power.stop(); exit(144) }
      power.stop()
      await tap(.wakeTiming, fraction: 0.75)
      guard !power.active else { exit(145) }
      await tap(.wakeStart)
      guard power.active, let remaining = power.end?.timeIntervalSinceNow,
        (3520...3600).contains(remaining), !power.display
      else { power.stop(); exit(146) }
      power.stop()
      guard !power.active, power.end == nil else { exit(147) }
      print("workspace timing=minutes", n, "started", expected, "deadline=ok released")
    }

    // Independent card actions must not accidentally use the footer selection.
    func verifyPickerDrag() async {
      func cards(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.contentSize.height > 80,
           let doc = scroll.documentView, doc.frame.width > scroll.contentSize.width { return scroll }
        for child in view.subviews {
          if let found = cards(child) { return found }
        }
        return nil
      }
      guard AppEnvironment.sandboxed, let content = panel.contentView,
            let scroll = cards(content), let document = scroll.documentView else { exit(206) }
      panel.makeKeyAndOrderFront(nil)
      let clip = scroll.contentView
      try? await Task.sleep(for: .milliseconds(300))
      NSApp.activate()
      try? await Task.sleep(for: .milliseconds(200))
      let y = scroll.convert(scroll.bounds, to: nil).minY + 7
      let limit = document.frame.width - clip.bounds.width
      guard limit > 100, abs(clip.bounds.minX) < 1 else { exit(207) }
      for (start, end) in [(250, 650), (450, 18)] {
        for step in 0...9 {
          let kind: NSEvent.EventType = step == 0 ? .leftMouseDown : step == 9 ? .leftMouseUp : .leftMouseDragged
          let x = start + (end - start) * min(step, 8) / 8
          guard let event = NSEvent.mouseEvent(with: kind, location: CGPoint(x: CGFloat(x), y: y),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { exit(208) }
          panel.sendEvent(event)
          try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(150))
        print("picker drag", clip.bounds.minX, "limit", limit)
        guard abs(clip.bounds.minX - (end > start ? limit : 0)) < 1 else { exit(209) }
      }
    }

    func verifyClipCards() async {
      let rows = model.history.entries
      guard model.tab == .paste, model.pasteTarget == nil,
        panel.frame.size == WorkspaceWindow.initial, rows.count == 4,
        rows[1].title == "https://example.com", rows[2].title == "七巧使用说明"
      else { exit(134) }
      let board = NSPasteboard.withUniqueName()
      model.fixtureCopyBoard = board
      defer {
        model.fixtureCopyBoard = nil
        board.releaseGlobally()
      }
      panel.makeKeyAndOrderFront(nil)
      try? await Task.sleep(for: .milliseconds(300))
      let initial = board.changeCount
      if CommandLine.arguments.contains("--clip-list") {
        await click(530, 253)
        guard board.string(forType: .string) == rows[2].title else { exit(140) }
        let version = board.changeCount
        await click(915, 585)
        guard model.clipPreview?.matches(rows[2]) == true, board.changeCount == version
        else { exit(141) }
        print("workspace cards=list-copy selected-preview isolated")
        return
      }
      if CommandLine.arguments.contains("--paste-queue") {
        let queued = model.queue.ids
        guard queued.count == 5 else { exit(142) }
        await click(583, 497)
        guard board.string(forType: .string) == rows[1].title else { exit(143) }
        let version = board.changeCount
        await click(757, 497)
        guard model.clipPreview?.matches(rows[2]) == true, board.changeCount == version,
          model.queue.ids == queued, model.queue.completed.isEmpty else { exit(144) }
        print("workspace cards=queue-copy queue-preview retained=5 isolated")
        return
      }
      // Double-click and copy promote the item. Resolve each subsequent
      // click by identity in this four-card fixture's current order.
      func slot(_ item: Clip) -> CGFloat? {
        guard let index = model.history.entries.firstIndex(where: ClipVersion(item).matches) else { return nil }
        return CGFloat(index) * 212
      }
      func copied(_ item: Clip) -> Bool {
        board.string(forType: .string) == item.title && slot(item) == 0
          && model.history.entries.count == rows.count
          && Set(model.history.entries.map(\.id)) == Set(rows.map(\.id))
      }
      await click(710, 321)
      guard board.changeCount == initial, model.clipPreview == nil else { exit(135) }
      await click(710, 321, count: 2)
      guard copied(rows[2]), model.clipPreview == nil, let copySlot = slot(rows[1]) else { exit(146) }
      await click(copySlot + 371, 471)
      guard copied(rows[1]) else { exit(136) }
      await click(995, 585)
      guard copied(rows[2]), let previewSlot = slot(rows[1]) else { exit(137) }
      let change = board.changeCount
      await click(previewSlot + 333, 471)
      guard model.clipPreview?.matches(rows[1]) == true, board.changeCount == change else { exit(138) }
      panel.cancelOperation(nil)
      try? await Task.sleep(for: .milliseconds(400))
      guard model.clipPreview == nil, panel.isVisible else { exit(145) }
      await click(915, 585)
      guard model.clipPreview?.matches(rows[1]) == true, board.changeCount == change else { exit(139) }
      print("workspace cards=select double-copy card-copy footer-copy card-preview footer-preview isolated")
      print("workspace cards=recency text link text retained=4")
    }

    // Send only in-process clicks to the fixture's own panel. The archive
    // must remain locked: checking its settings never confirms a reload.
    func verifyShelfRecovery() async {
      guard model.tab == .shelf, !model.settings, model.shelf.urls.isEmpty,
        panel.frame.size == WorkspaceWindow.minimum
      else { exit(130) }
      panel.makeKeyAndOrderFront(nil)
      try? await Task.sleep(for: .milliseconds(250))
      if model.shelfArchiveBlocked {
        await click(494, 343)
        guard model.settings, model.shelfStorage.locked, !model.shelfStorage.restoring else { exit(131) }
        print("shelf recovery=settings storage=locked")
      } else {
        guard model.shelfIntakeIssue != nil else { exit(132) }
        await click(836, 490)
        guard model.shelfIntakeIssue == nil, !model.settings else { exit(133) }
        print("shelf recovery=dismissed")
      }
    }

    private func locate(_ kind: ManagementTarget.Kind, in view: NSView?) -> NSView? {
      guard let view else { return nil }
      if let marker = view as? ManagementTarget.Marker, marker.kind == kind { return marker }
      for child in view.subviews { if let match = locate(kind, in: child) { return match } }
      return nil
    }
    private func tap(_ kind: ManagementTarget.Kind, fraction: CGFloat = 0.5) async {
      guard let button = locate(kind, in: panel.contentView) else { exit(99) }
      button.scrollToVisible(button.bounds)
      try? await Task.sleep(for: .milliseconds(100))
      let frame = button.convert(button.bounds, to: nil)
      await click(frame.minX + frame.width * fraction, panel.frame.height - frame.midY)
    }

    func openShortcutFixture() async {
      panel.makeKeyAndOrderFront(nil)
      await tap(.shortcuts)
      try? await Task.sleep(for: .milliseconds(360))
      guard model.settings, locate(.editor, in: panel.contentView) != nil else { exit(94) }
    }

    private func verifyWorkspaceNavigation() async {
      panel.makeKeyAndOrderFront(nil)
      try? await Task.sleep(for: .milliseconds(300))
      for x: CGFloat in [39, 90, 154] {
        for page: Module in [.bar, .paste, .awake, .mouse, .shelf, .windows, .capture] {
          guard let index = Module.allCases.firstIndex(of: page) else { exit(92) }
          await click(x, 149 + CGFloat(index * 41))
          guard model.configuring, model.tab == page else {
            print("module miss", page, x, model.tab, model.configuring, panel.frame.size)
            exit(93)
          }
          if page.managementLink != nil && (x == 90 || page == .windows || page == .bar) {
            await tap(.management)
            guard !model.configuring, model.tab == page, !model.busy else { exit(99) }
            if page == .windows || page == .bar {
              guard model.catalog.rows.count == 1, model.catalog.rows.first?.detail == "导航样本",
                model.catalog.isBar == (page == .bar) else { exit(99) }
            }
            if x == 90 { print("workspace management=\(page.rawValue) opened") }
          }
          guard model.tab == page, !model.settings, panel.isVisible else {
            print("missed sidebar", panel.frame.size, page, x, model.tab, model.settings)
            exit(93)
          }
        }
      }
      await tap(.shortcuts)
      guard model.settings, locate(.editor, in: panel.contentView) != nil else { exit(94) }
      guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
        isARepeat: false, keyCode: 53) else { exit(94) }
      NSApp.postEvent(escape, atStart: true)
      try? await Task.sleep(for: .milliseconds(260))
      guard panel.isVisible, model.configuring, model.tab == .capture else {
        print("shortcut return failed", model.tab, model.settings, panel.isVisible)
        exit(94)
      }
      print("shortcut editor=opened escape=module")
      for open in [true, false] {
        await click(72, panel.frame.height - 30)
        guard model.settings == open && model.tab == .capture else { exit(94) }
      }
      await tap(.search)
      guard let editor = panel.firstResponder as? NSTextView, editor.isFieldEditor else { exit(116) }
      editor.insertText("取色", replacementRange: editor.selectedRange())
      try? await Task.sleep(for: .milliseconds(180))
      guard model.query == "取色" else { exit(117) }
      await tap(.clearSearch)
      guard model.query.isEmpty, model.tab == .capture else { exit(118) }
      func focusSearch() async {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false,
          keyCode: 40), panel.performKeyEquivalent(with: event) else {
          print("workspace search cmd-k=unhandled")
          exit(119)
        }
        try? await Task.sleep(for: .milliseconds(200))
      }
      await focusSearch()
      guard let field = panel.firstResponder as? NSTextView, field.isFieldEditor else {
        print("workspace search cmd-k=no-field-editor")
        exit(119)
      }
      field.insertText("暂存架", replacementRange: field.selectedRange())
      try? await Task.sleep(for: .milliseconds(160))
      guard model.query == "暂存架" else { print("workspace search cmd-k=wrong-field"); exit(119) }
      await focusSearch()
      guard field.selectedRange() == NSRange(location: 0, length: 3) else {
        print("workspace search cmd-k=did-not-select", field.selectedRange())
        exit(119)
      }
      field.insertText("ＰＭＱＳ", replacementRange: field.selectedRange())
      try? await Task.sleep(for: .milliseconds(160))
      guard model.query == "ＰＭＱＳ", Feature.search(model.query).contains(where: { $0.id == "shot.color" })
        else { print("workspace search cmd-k=wrong-result"); exit(119) }
      await tap(.clearSearch)
      guard model.query.isEmpty, model.tab == .capture else { exit(118) }
      print("workspace search cmd-k=focused reselect=all fullwidth=matched")
      print("sidebar navigation=21 settings=2 search=typed-cleared size=\(panel.frame.size)")
    }

    private func verifySearchKeys() async {
      func press(_ key: String, code: UInt16, flags: NSEvent.ModifierFlags = []) async {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
          keyCode: code) else { exit(119) }
        NSApp.postEvent(event, atStart: true)
        try? await Task.sleep(for: .milliseconds(200))
      }
      let term = "偏好设置"
      guard let field = panel.firstResponder as? NSTextView, field.isFieldEditor,
        Feature.search(term).prefix(2).map(\.route) == [.settings(.bar), .settings(.paste)]
      else { print("workspace keys=fixture-mismatch"); exit(119) }
      field.insertText(term, replacementRange: field.selectedRange())
      try? await Task.sleep(for: .milliseconds(160))
      await press("\r", code: 36)
      guard model.query == term, model.tab == .capture else { print("workspace keys=early-open"); exit(119) }
      await press("\u{f701}", code: 125, flags: [.function, .numericPad])
      await press("\r", code: 36)
      guard model.query.isEmpty, model.configuring, model.tab == .paste else {
        print("workspace keys=down-failed", model.tab, model.query); exit(119)
      }
      await press("\u{1b}", code: 53)
      guard model.query == term, (panel.firstResponder as? NSTextView)?.isFieldEditor == true
      else {
        print("workspace keys=return-focus-failed", model.query == term, panel.isVisible, panel.isKeyWindow,
              panel.firstResponder is NSTextView)
        exit(119)
      }
      await press("\u{f700}", code: 126, flags: [.function, .numericPad])
      await press("\r", code: 36)
      guard model.query.isEmpty, model.configuring, model.tab == .bar else {
        print("workspace keys=up-failed", model.tab, model.query); exit(119)
      }
      await press("\u{1b}", code: 53)
      await press("\u{1b}", code: 53)
      guard panel.isVisible, model.query.isEmpty, model.tab == .bar else {
        print("workspace keys=escape-failed"); exit(119)
      }
      print("workspace keys=first-return-select down-open=paste escape=restore up-open=bar escape=back")
    }

    private func verifyWorkspaceShortcuts() async {
      func command(_ key: String, _ code: UInt16) {
        guard let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
          keyCode: code), panel.performKeyEquivalent(with: event) else { exit(95) }
      }
      let host = panel.contentView
      model.query = "取色"
      command("m", 46)
      try? await Task.sleep(for: .seconds(1))
      guard panel.isMiniaturized, panel.contentView === host, model.query == "取色" else { exit(96) }
      panel.deminiaturize(nil)
      try? await Task.sleep(for: .seconds(1))
      guard !panel.isMiniaturized, panel.isVisible, model.query == "取色" else { exit(97) }
      command("w", 13)
      guard !panel.isVisible, model.query.isEmpty, panel.contentView == nil else { exit(98) }
      print("workspace shortcuts cmd-m=retained cmd-w=cleared")
    }

    /// Two windows in this fixture process only. No global shortcut registration or live MCP client.
    func verifyWorkspaceFocus() async {
      let other = NSWindow(
        contentRect: CGRect(x: 40, y: 40, width: 120, height: 80), styleMask: [.titled],
        backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      defer { other.close() }
      func settle() async { try? await Task.sleep(for: .milliseconds(320)) }
      func background(_ stage: String) async {
        other.makeKeyAndOrderFront(nil)
        await settle()
        guard NSApp.isActive, panel.isVisible, !panel.isKeyWindow, other.isKeyWindow else {
          print("workspace focus=background-failed", stage, "visible", panel.isVisible,
            "key", panel.isKeyWindow, "otherKey", other.isKeyWindow, "active", NSApp.isActive)
          exit(100)
        }
      }
      var samples = 0
      var sampledInWorkspace = false
      capturePasteTarget = { [weak self] _ in
        samples += 1
        sampledInWorkspace = self?.panel.styleMask.isSuperset(of: WorkspaceWindow.style) == true
        return nil
      }
      model.select(.paste)
      panel.makeKeyAndOrderFront(nil)
      // This foreground-only preview starts as a menu app from a shell.
      // Request foreground once, then abort on any subsequent loss of focus.
      NSApp.activate(ignoringOtherApps: true)
      // App activation is asynchronous. Require actual foreground ownership before testing.
      var everActive = false
      for _ in 0..<30 {
        if NSApp.isActive { everActive = true }
        if NSApp.isActive && panel.isKeyWindow && panel.clipCommands?.window === panel { break }
        try? await Task.sleep(for: .milliseconds(100))
      }
      let active = NSApp.isActive, key = panel.isKeyWindow, history = panel.clipCommands?.window === panel
      guard active, key, history else {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let display = CGMainDisplayID()
        let sample = WorkspaceFocusSample(session: session != nil,
          onConsole: session?[kCGSessionOnConsoleKey as String] as? Bool,
          locked: session?["CGSSessionScreenIsLocked"] as? Bool,
          displayActive: CGDisplayIsActive(display) != 0, asleep: CGDisplayIsAsleep(display) != 0,
          loginWindow: NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow",
          everActive: everActive || active, active: active, key: key, history: history)
        print("workspace focus=initial-failed", "appActive", active,
          "key", key, "history", history,
          "visible", panel.isVisible, "space", panel.isOnActiveSpace)
        print("workspace focus=system", "policy", NSApp.activationPolicy().rawValue,
          "hidden", NSApp.isHidden, "front", NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(),
          "current", NSRunningApplication.current.isActive, "mouse", !panel.ignoresMouseEvents,
          "occluded", !panel.occlusionState.contains(.visible))
        print("workspace focus=desktop", "reason", sample.reason, "session", sample.session,
          "onConsole", sample.onConsole.map(String.init) ?? "unknown",
          "locked", sample.locked.map(String.init) ?? "unknown", "displayActive", sample.displayActive,
          "displayAsleep", sample.asleep, "loginWindow", sample.loginWindow, "everActive", sample.everActive)
        exit(101)
      }
      // Once foreground ownership is lost, a later show() could interrupt the
      // user and the two-window assertions would no longer be meaningful.
      let interruption = NotificationCenter.default.addObserver(
        forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
      ) { _ in
        print("workspace focus=activation-lost")
        exit(181)
      }
      defer { NotificationCenter.default.removeObserver(interruption) }
      model.configure(.capture)
      await settle()
      await tap(.search)
      await verifySearchKeys()
      model.select(.paste)
      await settle()
      model.editingClipPrivacy = true
      await settle()
      guard panel.clipCommands?.window !== panel || panel.clipCommands?.perform == nil else { exit(102) }
      await background("editor")
      model.shortcut.invoke?(.paste)
      await settle()
      let raised = panel.isKeyWindow && model.editingClipPrivacy && model.tab == .paste && samples == 1
      print("workspace focus=editor", raised)
      panel.makeKeyAndOrderFront(nil)
      await settle()
      model.shortcut.invoke?(.paste)
      guard model.editingClipPrivacy, panel.isVisible else { exit(103) }
      await background("review")
      let flow = model.clipMCP
      func request() {
        flow.sample(model, reviewing: true)
        flow.active = false
        flow.onRequest()
      }
      request()
      guard !flow.active, flow.request == nil, model.editingClipPrivacy else { exit(104) }
      model.editingClipPrivacy = false
      await settle()
      guard panel.clipCommands?.window === panel, !panel.isKeyWindow else { exit(105) }
      request()
      await settle()
      let reviewing = flow.active && flow.request != nil && panel.isKeyWindow
      print("workspace focus=review", reviewing)
      flow.leave()
      flow.stop()
      guard raised, reviewing else { exit(106) }
      await settle()
      model.query = "取色"
      guard panel.isVisible && panel.isKeyWindow && model.query == "取色" else { exit(107) }
      await background("layout")
      guard panel.isVisible && model.query == "取色" else { exit(107) }
      let before = samples
      sampledInWorkspace = false
      show()
      await settle()
      guard samples == before + 1, sampledInWorkspace, panel.isKeyWindow,
        panel.isVisible, model.query == "取色" else { exit(109) }
      clearDesktopContent(Notification(name: NSWorkspace.activeSpaceDidChangeNotification))
      guard panel.isVisible else { exit(110) }
      clearDesktopContent(Notification(name: NSWorkspace.willSleepNotification))
      await settle()
      guard !panel.isVisible, model.query == "取色", model.pasteTarget == nil else { exit(111) }
      print("workspace focus=background-retained capture-before-show=1 key-roundtrip=ok sleep=concealed")
    }

    private func verifyWorkspaceAppearance() async {
      guard let host = panel.contentView else { exit(112) }
      let frame = panel.frame
      // Sample the blank area below the navigation, away from text and controls.
      let sample = CGRect(x: 92, y: 74, width: 6, height: 6)
      for style in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
        panel.appearance = NSAppearance(named: style)
        try? await Task.sleep(for: .milliseconds(300))
        guard panel.contentView === host, panel.frame == frame, model.tab == .capture,
          let pixels = host.bitmapImageRepForCachingDisplay(in: sample) else { exit(113) }
        host.cacheDisplay(in: sample, to: pixels)
        guard let color = pixels.colorAt(x: pixels.pixelsWide / 2, y: pixels.pixelsHigh / 2)?
          .usingColorSpace(.sRGB) else { exit(114) }
        let value = color.greenComponent
        print("workspace appearance", style.rawValue, value)
        guard color.alphaComponent > 0.95, style == .aqua ? value > 0.7 : value < 0.4 else { exit(115) }
      }
    }

    func verifyEditorReturns() async {
      panel.makeKeyAndOrderFront(nil)
      model.configure(.mouse)
      for editor in ["rules", "devices", "buttons"] {
        switch editor {
        case "rules": model.wheel.showRules()
        case "devices": model.wheel.editingDevices = true
        default: model.wheel.buttons.editing = true
        }
        try? await Task.sleep(for: .milliseconds(330))
        guard model.wheel.showingEditor,
          let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53) else { exit(196) }
        NSApp.postEvent(event, atStart: true)
        try? await Task.sleep(for: .milliseconds(260))
        guard !model.wheel.showingEditor, panel.isVisible, model.tab == .mouse else {
          print("escape failed", editor, model.wheel.showingEditor, panel.isVisible)
          exit(197)
        }
      }
      model.configure(.windows)
      try? await Task.sleep(for: .milliseconds(300))
      await tap(.appearanceOpen)
      guard model.cycleProfile.editing else { exit(198) }
      await tap(.appearanceBack)
      guard !model.cycleProfile.editing, model.configuring, model.tab == .windows else { exit(199) }
      print("workspace escape=rules,devices,buttons appearance=returned")
    }

    func verifyWorkspaceWindow() async {
      guard panel.contentView is NSHostingView<Panel> else { exit(81) }
      let host = panel.contentView
      for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        guard let button = panel.standardWindowButton(type), button.isEnabled,
          !button.isHidden, button.window === panel
        else {
          print("missing", type)
          exit(82)
        }
      }
      await verifyWorkspaceNavigation()
      await verifyWorkspaceAppearance()
      panel.performMiniaturize(nil)
      try? await Task.sleep(for: .seconds(1))
      guard panel.isMiniaturized else {
        print("mini failed")
        exit(83)
      }
      panel.deminiaturize(nil)
      try? await Task.sleep(for: .seconds(1))
      guard !panel.isMiniaturized, panel.isVisible else { exit(84) }
      let original = panel.frame.size
      panel.performZoom(nil)
      try? await Task.sleep(for: .milliseconds(650))
      guard panel.frame.size != original else {
        print("zoom failed")
        exit(85)
      }
      panel.performZoom(nil)
      try? await Task.sleep(for: .milliseconds(650))
      guard panel.frame.size == original else { exit(86) }
      panel.performClose(nil)
      guard !panel.isVisible, panel.contentView == nil else { exit(87) }
      let previousHost = host
      show()
      guard panel.isVisible, let host = panel.contentView as? NSHostingView<Panel>,
        host !== previousHost else { exit(87) }
      panel.setContentSize(WorkspaceWindow.regular)
      try? await Task.sleep(for: .milliseconds(250))
      await verifyWorkspaceNavigation()
      panel.setContentSize(WorkspaceWindow.minimum)
      try? await Task.sleep(for: .milliseconds(250))
      guard panel.contentView === host, panel.frame.size == WorkspaceWindow.minimum,
        panel.level == .normal, panel.styleMask.isSuperset(of: WorkspaceWindow.style) else { exit(89) }
      await verifyWorkspaceNavigation()
      await verifyWorkspaceShortcuts()
      print("workspace controls=3 minimize=ok zoom=ok close=detached reopen=rebuilt sidebar=only host=retained")
    }
  }
#endif
