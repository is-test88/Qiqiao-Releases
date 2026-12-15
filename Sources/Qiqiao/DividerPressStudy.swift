#if PREVIEW_FIXTURES
  import AppKit

  @MainActor enum DividerPressStudy {
    static func verify() throws {
      let suite = "local.qiqiao.divider." + UUID().uuidString
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe",
        let prefs = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadNoPermission) }
      defer { prefs.removePersistentDomain(forName: suite) }
      // The app's real preferences and the live system status bar stay untouched.
      let divider = BarDivider(defaults: prefs)
      divider.blank = .hold
      divider.seconds = 5
      divider.hover = .slow
      let restored = BarDivider(defaults: prefs)
      guard restored.mode == .off, restored.blank == .hold, restored.seconds == 5,
        restored.hover == .slow else { throw CocoaError(.fileReadCorruptFile) }
      restored.resetTriggers()
      guard restored.mode == .off, restored.blank == .expand, restored.seconds == 0,
        restored.hover == .off, prefs.object(forKey: DividerPreferences.key) == nil
      else { throw CocoaError(.fileReadCorruptFile) }

      let panel = NSPanel(
        contentRect: CGRect(x: 0, y: 0, width: 1024, height: 24),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      let frame = panel.frame
      let screen = CGRect(x: frame.minX + 224, y: frame.maxY - 600, width: 896, height: 600)
      let anchor = CGRect(x: frame.maxX + 16, y: frame.minY, width: 24, height: 24)
      let layout = BarLayout(divider: frame, anchor: anchor, screen: screen)
      func hit(
        _ x: CGFloat, _ policy: DividerBlankAction, _ flags: NSEvent.ModifierFlags = [],
        _ type: NSEvent.EventType = .leftMouseUp, stale: Bool = false, hover: Bool = false
      ) throws -> DividerClick {
        guard let event = NSEvent.mouseEvent(
          with: type, location: CGPoint(x: x, y: 12), modifierFlags: flags, timestamp: 2,
          windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)
        else { throw CocoaError(.fileReadCorruptFile) }
        return DividerClick.resolve(
          event, window: stale ? nil : panel, mode: hover ? .expanded : .collapsed, blank: policy,
          layout: layout, left: nil, right: nil, lastHover: hover ? 1.95 : nil)
      }
      guard try hit(900, .expand) == .toggle, try hit(900, .ignore) == .ignore,
        try hit(900, .hold) == .hold, try hit(1000, .ignore) == .toggle,
        try hit(999, .ignore) == .ignore, try hit(900, .ignore, .option) == .hold,
        try hit(900, .ignore, .shift) == .nextSection, try hit(900, .hold, .command) == .ignore,
        try hit(900, .ignore, [], .rightMouseUp) == .menu,
        try hit(900, .expand, stale: true) == .ignore,
        try hit(900, .hold, .shift, stale: true) == .ignore,
        try hit(900, .expand, hover: true) == .ignore,
        !panel.isVisible else { throw CocoaError(.fileReadCorruptFile) }
      let ordinary = BarLayout(divider: anchor, anchor: anchor.offsetBy(dx: 40, dy: 0), screen: screen)
      let visible = PrivateDividerLayout(inner: CGRect(x: frame.maxX - 24, y: frame.minY, width: 24, height: 24),
        outer: ordinary, left: nil, right: nil)
      let concealed = PrivateDividerLayout(inner: frame, outer: ordinary, left: nil, right: nil)
      let state = PrivateDividerState()
      state.installed()
      guard state.hide(layout: visible),
        state.verify(outer: .collapsed, connected: true, layout: nil),
        state.verify(outer: .expanded, connected: true, layout: concealed),
        state.mode == .collapsed,
        !state.verify(outer: .expanded, connected: true, layout: visible), state.mode == .expanded,
        !state.verify(outer: .expanded, connected: false, layout: nil), state.mode == .off
      else { throw CocoaError(.fileReadCorruptFile) }
      var reveal = TemporaryReveal()
      guard !divider.optionShowsAll,
        !TemporaryReveal.enabled(false, flags: .option),
        TemporaryReveal.enabled(true, flags: .option),
        !TemporaryReveal.enabled(true, flags: [.option, .command]),
        let first = reveal.begin(outer: .collapsed, inner: .collapsed),
        let next = reveal.begin(outer: .expanded, inner: .expanded),
        reveal.decision(first, busy: false, valid: true) == .stale,
        reveal.decision(next, busy: true, valid: false) == .wait,
        reveal.decision(next, busy: false, valid: false) == .release,
        reveal.decision(next, busy: false, valid: true) == .restore(collapseOuter: true)
      else { throw CocoaError(.fileReadCorruptFile) }
      divider.previewPrivateDivider(temporaryPreview: true)
      guard divider.canCollapseBoth, divider.showingAllTemporarily, divider.privateMode == .expanded,
        divider.optionHint.contains("重新计时") else { throw CocoaError(.fileReadCorruptFile) }
      divider.keepOpen("test")
      guard !divider.showingAllTemporarily else { throw CocoaError(.fileReadCorruptFile) }
      divider.stop()
      guard !divider.optionShowsAll else { throw CocoaError(.fileReadCorruptFile) }
      print("temporary-divider sandbox=1 synthetic=1 optIn=required renewed=original busy=wait invalid=release stop=reset statusBar=untouched")
      divider.previewPrivateDivider()
      guard !divider.canCollapseBoth, divider.privateMode == .collapsed else { throw CocoaError(.fileReadCorruptFile) }
      divider.keepOpen("test")
      guard divider.privateMode == .expanded else { throw CocoaError(.fileReadCorruptFile) }
      divider.stop()
      guard divider.privateMode == .off, !divider.editingPrivate else { throw CocoaError(.fileReadCorruptFile) }
      print("lock-divider sandbox=1 synthetic=1 normal=protected invalid=released disconnected=removed recovery=expanded statusBar=untouched")
      let catalog = Catalog()
      let samples = ["demo.a", "demo.b"].map {
        Target(pid: getpid(), name: $0, detail: "", appOnly: true, bundle: $0)
      }
      catalog.refreshBar(apps: { samples }, authorization: { .sandbox }) { _ in [] }
      guard BarCollectPlan(catalog) == nil else { throw CocoaError(.fileReadCorruptFile) }
      catalog.access = .controls
      catalog.rows = samples.map {
        Target(pid: $0.pid, name: $0.name, detail: "测试图标", appOnly: false, bundle: $0.bundle)
      }
      guard let plan = BarCollectPlan(catalog), plan.rows.count == 2, plan.iconCount == 2,
        !plan.saved else { throw CocoaError(.fileReadCorruptFile) }
      catalog.collectionPlan = plan
      guard try plan.apply(to: catalog, running: { _ in true }),
        catalog.barLibrary.layouts.selected?.rules.normal == ["demo.a", "demo.b"],
        try !plan.apply(to: catalog, running: { _ in true })
      else { throw CocoaError(.fileReadCorruptFile) }
      catalog.barLibrary.undo()
      guard catalog.barLibrary.layouts.selected == nil else { throw CocoaError(.fileReadCorruptFile) }
      print("bar-collect sandbox=1 synthetic=1 apps=2 icons=2 replay=denied undo=original statusBar=untouched")
      print("divider-press sandbox=1 appkit=local modes=3 arrow=kept modifiers=kept stale=ignored hover=once restored=off reset=ok statusBar=untouched")
    }
  }
#endif
