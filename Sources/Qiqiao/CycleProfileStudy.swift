#if PREVIEW_FIXTURES
  import AppKit
  import Carbon

  @MainActor enum CycleProfileStudy {
    private enum Failure: Error {
      case initial, select, file, malformed, stage, cancel, apply, reset, undo, damaged, order, bindings
      case desktop, panel, cycle
    }

    private static func checkBindings(_ prefs: UserDefaults) throws {
      let original = try CycleProfile.read(prefs).encoded()
      let first = CycleBinding(letter: "D", appsOnly: true, order: .name)
      let second = CycleBinding(letter: "E", appsOnly: false, order: .newest)
      let both = [first, second]
      var keys = [ReservedShortcut: UInt32]()
      var events = [(CycleBinding, Int)]()
      var mainSteps = [Int]()
      func manager() -> Shortcut {
        let shortcut = Shortcut(
          defaults: prefs, reserved: { [] }, foreground: { "local.qiqiao.synthetic" },
          registerCycleKey: { code, flags, id in
            let key = ReservedShortcut(code: code, flags: flags)
            guard keys[key] == nil, !keys.values.contains(id) else { return nil }
            keys[key] = id
            return { keys[key] = nil }
          })
        shortcut.bindingCycle = { events.append(($0, $1)) }
        shortcut.cycle = { mainSteps.append($0) }
        return shortcut
      }
      func check(_ shortcut: Shortcut, _ expected: [CycleBinding], tab: Bool = true) throws {
        guard shortcut.cycleBindings == expected, shortcut.bindingConflicts.isEmpty,
          shortcut.cycling == tab, try CycleBinding.load(prefs) == expected,
          keys.count == (tab ? 2 : 0) + expected.count * 2
        else { throw Failure.bindings }
        events.removeAll()
        mainSteps.removeAll()
        for step in [1, -1] {
          for binding in expected {
            let flags = UInt32(step == 1 ? optionKey : optionKey | shiftKey)
            guard let code = Chord(modifier: "⌥", letter: binding.letter).code,
              let id = keys[ReservedShortcut(code: code, flags: flags)]
            else { throw Failure.bindings }
            shortcut.dispatchCycle(id)
            guard events.count == 1, events.first?.0 == binding, events.first?.1 == step,
              mainSteps.isEmpty else { throw Failure.bindings }
            events.removeAll()
          }
        }
        if tab {
          shortcut.dispatchCycle(shortcut.cycleBaseID)
          shortcut.dispatchCycle(shortcut.cycleBaseID + 1)
          guard mainSteps == [1, -1], events.isEmpty else { throw Failure.bindings }
        } else if keys.keys.contains(where: { $0.code == UInt32(kVK_Tab) }) {
          throw Failure.bindings
        }
        mainSteps.removeAll()
      }

      let shortcut = manager()
      defer { shortcut.stop() }
      shortcut.setCycling(true)
      guard shortcut.updateCycleBindings(both) == nil,
        try CycleProfile.read(prefs).encoded() == original
      else { throw Failure.bindings }
      try check(shortcut, both)
      shortcut.setCycling(false)
      try check(shortcut, both, tab: false)
      shortcut.stop()
      // restore() also handles ordinary shortcuts. Never enter that real registration path.
      guard keys.isEmpty, prefs.object(forKey: "quickActions.v1") == nil else { throw Failure.bindings }
      let restored = manager()
      defer { restored.stop() }
      restored.restore()
      try check(restored, both, tab: false)
      restored.setCycling(true)
      try check(restored, both)
      let removed = keys.filter { $0.key.code == UInt32(kVK_ANSI_D) }.map { $0.value }
      guard removed.count == 2, restored.updateCycleBindings([second]) == nil
      else { throw Failure.bindings }
      for id in removed { restored.dispatchCycle(id) }
      guard events.isEmpty, mainSteps.isEmpty else { throw Failure.bindings }
      try check(restored, [second])
      guard restored.updateCycleBindings([]) == nil else { throw Failure.bindings }
      try check(restored, [])
      restored.setCycling(false)
      guard keys.isEmpty else { throw Failure.bindings }
    }

    private static func checkLaunchOrder() throws {
      // Keep only dates in memory. Even the target IDs below are synthetic.
      func rows(_ dates: [Date?]) -> [Target] {
        dates.enumerated().map { index, date in
          Target(pid: pid_t(index + 1), name: "", detail: "", appOnly: true, launched: date)
        }
      }
      let early = Date(timeIntervalSinceReferenceDate: 100)
      let late = early.addingTimeInterval(60)
      let samples = rows([nil, early, late, nil])
      guard CycleOrder.newest.sorted(samples, priority: []).map(\.pid) == [3, 2, 1, 4],
        CycleOrder.oldest.sorted(samples, priority: []).map(\.pid) == [2, 3, 1, 4]
      else { throw Failure.order }

      let current = NSRunningApplication.current
      let dates = NSWorkspace.shared.runningApplications.filter { $0 != current }.compactMap(\.launchDate)
      // A process launched outside Launch Services may have no reported date.
      let live = [current.launchDate] + dates.map { Optional($0) }
      let targets = rows(live)
      let known = live.compactMap { $0 }.sorted()
      let missing = [Date?](repeating: nil, count: live.count - known.count)
      guard CycleOrder.newest.sorted(targets, priority: []).map(\.launched)
          == known.reversed().map({ Optional($0) }) + missing,
        CycleOrder.oldest.sorted(targets, priority: []).map(\.launched)
          == known.map({ Optional($0) }) + missing
      else { throw Failure.order }
    }

    private static func checkPortableProfiles(_ prefs: UserDefaults, folder: URL) throws {
      let original = try CycleProfile.read(prefs)
      let editor = CycleProfileSession(defaults: prefs, changed: {})
      editor.open()
      guard original.appearance.pointer == .off else { throw Failure.initial }
      func roundTrip(_ next: CycleProfile, name: String, version: Int) throws {
        let file = folder.appendingPathComponent(name + ".json")
        try CycleProfileFile.write(next, to: CycleProfileFile.destination(file))
        let data = try Data(contentsOf: file)
        let imported = try CycleProfileFile.read(file)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          json["version"] as? Int == version, imported == next,
          json["pointer"] as? String == (version == 5 ? next.appearance.pointer.rawValue : nil),
          json["desktopScope"] as? String == (version == 6 ? next.appearance.desktopScope.rawValue : nil)
        else { throw Failure.file }
        editor.stage(imported)
        guard editor.pending == next, try CycleProfile.read(prefs) == original
        else { throw Failure.stage }
        editor.confirm()
        guard editor.undoAvailable, editor.value == next, try CycleProfile.read(prefs) == next
        else { throw Failure.apply }
        editor.undo()
        guard !editor.undoAvailable, editor.value == original, try CycleProfile.read(prefs) == original
        else { throw Failure.undo }
      }
      for order in [CycleOrder.newest, .oldest] {
        var next = original
        next.order = order
        try roundTrip(next, name: order.rawValue, version: 4)
      }
      for mode in [CyclePointerMode.acrossDisplays, .always] {
        var next = original
        next.appearance.pointer = mode
        try roundTrip(next, name: mode.rawValue, version: 5)
      }
      for scope in DesktopScope.allCases where scope != .all {
        var next = original
        next.appearance.desktopScope = scope
        try roundTrip(next, name: "desktop-" + scope.rawValue, version: 6)
      }
    }

    private static func checkDesktopRows(_ restored: CycleAppearance) throws {
      // Two owners have windows at identical coordinates. Never classify a
      // window from another process by its bounds alone.
      func surface(_ number: CGWindowID, _ pid: pid_t, _ x: CGFloat) -> WindowSurface {
        WindowSurface(number: number, pid: pid, bounds: CGRect(x: x, y: 60, width: 400, height: 240))
      }
      let snapshot = DesktopSnapshot(entries: [
        .init(surface: surface(11, 101, 20), onScreen: true),
        .init(surface: surface(12, 102, 40), onScreen: true),
        .init(surface: surface(13, 101, 60), onScreen: true),
        .init(surface: surface(14, 101, 40), onScreen: false),
        .init(surface: surface(15, 103, 20), onScreen: nil),
      ])
      let originals = snapshot.entries.map { entry in
        let item = entry.surface
        return Target(pid: item.pid, name: "示例", detail: "模拟窗口 \(item.number)",
          appOnly: false, bundle: "local.fixture.\(item.pid)", bounds: item.bounds)
      }
      let rows = snapshot.annotate(originals)
      guard rows.map(\.id) == originals.map(\.id),
        rows.map(\.placement) == [.onScreen, .onScreen, .onScreen, .offScreen, .unknown]
      else { throw Failure.desktop }

      let appSnapshot = DesktopSnapshot(entries: snapshot.entries + [
        .init(surface: surface(16, 104, 20), onScreen: false)
      ])
      let owners: [pid_t] = [101, 103, 104, 105]
      let apps = appSnapshot.annotate(owners.map {
        Target(pid: $0, name: "示例", detail: "", appOnly: true, bundle: "local.fixture.\($0)")
      })
      guard apps.map(\.placement) == [.onScreen, .unknown, .offScreen, .unknown],
        apps.map({ $0.surfaces.map(\.number) }) == [[11, 13], [], [], []]
      else { throw Failure.desktop }
      var restoredList = CycleList()
      restoredList.freeze(apps, order: [], grouped: restored.grouped, desktopScope: restored.desktopScope)
      guard restoredList.rows.map(\.pid) == [104] else { throw Failure.cycle }

      let checks: [(DesktopScope, [Int], [Int])] = [
        (.all, [0, 1, 2, 3, 4], [0, 2, 3, 1, 4]),
        (.onScreen, [0, 1, 2], [0, 2, 1]),
        (.offScreen, [3], [3]),
        (.unknown, [4], [4]),
      ]
      for (scope, panel, grouped) in checks {
        var filter = WindowFilter()
        filter.desktopScope = scope
        guard filter.apply(rows, screen: nil).map(\.id) == panel.map({ originals[$0].id })
        else { throw Failure.panel }
        var list = CycleList()
        list.freeze(rows, order: [], grouped: true, desktopScope: scope)
        guard list.rows.map(\.id) == grouped.map({ originals[$0].id }) else { throw Failure.cycle }
        if scope == .onScreen {
          guard list.groupPosition(for: originals[2].id)?.count == 2 else { throw Failure.cycle }
          list.edit(.type("模拟窗口 14"))
          guard list.rows.isEmpty else { throw Failure.cycle }
        }
      }
    }

    static func desktopRoundTrip() throws {
      let args = CommandLine.arguments
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe",
        args.count == 4, args[1] == "--cycle-desktop-study", let id = UUID(uuidString: args[2])
      else { throw CocoaError(.fileReadNoPermission) }
      let suite = "local.qiqiao.sandboxprobe.desktop." + id.uuidString
      guard let prefs = UserDefaults(suiteName: suite) else { throw Failure.initial }
      var profile = CycleProfile()
      profile.appearance.grouped = true
      profile.appearance.desktopScope = .offScreen
      switch args[3] {
      case "write":
        guard try CycleProfile.read(prefs) == CycleProfile() else { throw Failure.initial }
        try profile.apply(replacing: CycleProfile(), to: prefs)
      case "read":
        defer { prefs.removePersistentDomain(forName: suite) }
        let stored = try CycleProfile.read(prefs)
        let data = try stored.encoded()
        guard stored == profile, try CycleProfile.decode(data) == profile,
          let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          json["version"] as? Int == 6,
          json["desktopScope"] as? String == DesktopScope.offScreen.rawValue
        else { throw Failure.file }
        try checkDesktopRows(stored.appearance)
      default: throw Failure.stage
      }
      print("cycle-desktop sandbox=1 synthetic=1 stage=\(args[3]) profile=v6 scope=offScreen")
      if args[3] == "read" {
        print("cycle-desktop sandbox=1 synthetic=1 scopes=4 panel=verified grouped=verified search=filtered")
      }
    }

    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let suite = "local.qiqiao.sandboxprobe.cycle." + UUID().uuidString
      guard let prefs = UserDefaults(suiteName: suite) else { throw Failure.initial }
      defer { prefs.removePersistentDomain(forName: suite) }
      let fm = FileManager.default
      let folder = fm.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: folder) }
      let file = folder.appendingPathComponent("切换配置.json")
      let malformed = folder.appendingPathComponent("损坏配置.json")

      var rules = CycleRules()
      try rules.add(CycleRule(bundle: "local.qiqiao.synthetic", name: "示例", title: "草稿"))
      try rules.save(prefs)
      prefs.set(CycleOrder.title.rawValue, forKey: CycleOrder.key)
      var changes = 0
      let session = CycleProfileSession(defaults: prefs, changed: { changes += 1 })
      session.open()
      guard session.error.isEmpty, session.value == (try CycleProfile.read(prefs)),
        session.pending == nil
      else { throw Failure.initial }

      var appearance = CycleAppearance()
      appearance.grouped = true
      appearance.theme = .night
      appearance.delay = .normal
      appearance.animated = false
      appearance.style = .icon
      appearance.windowScope = .excludeMinimized
      session.select(appearance)
      let custom = session.value
      guard changes == 1, session.error.isEmpty, custom.order == .title,
        try CycleProfile.read(prefs) == custom,
        try CycleAppearance.checked(prefs) == appearance, try CycleRules.load(prefs) == rules
      else { throw Failure.select }

      try checkBindings(prefs)
      print(
        "cycle-bindings sandbox=1 registrar=simulated groups=2 forward=verified reverse=verified removed=ignored restored=verified export=unchanged"
      )
      try checkLaunchOrder()
      try checkPortableProfiles(prefs, folder: folder)
      print("cycle-pointer sandbox=1 synthetic=1 profile=v5 modes=2 legacy=off import=verified undo=restored")
      print(
        "cycle-launch sandbox=1 workspace=readOnly synthetic=1 newest=1 oldest=1 missing=last profile=v4 import=verified undo=restored"
      )

      let destination = try CycleProfileFile.destination(file)
      try CycleProfileFile.write(custom, to: destination)
      let data = try Data(contentsOf: file)
      let imported = try CycleProfileFile.read(file)
      guard imported.appearance.grouped else { throw Failure.file }
      print("cycle-group sandbox=1 synthetic=1 preference=roundtrip")
      guard imported == custom, try CycleProfile.decode(data) == custom,
        try CycleProfile.decode(custom.encoded()) == custom
      else { throw Failure.file }
      let broken = Data(data.prefix(data.count / 2))
      try broken.write(to: malformed)
      guard (try? CycleProfileFile.read(malformed)) == nil,
        try Data(contentsOf: malformed) == broken, try CycleProfile.read(prefs) == custom
      else { throw Failure.malformed }

      let baseline = CycleProfile()
      session.requestReset()
      guard session.pending == baseline, changes == 1, try CycleProfile.read(prefs) == custom
      else { throw Failure.reset }
      session.confirm()
      guard changes == 2, session.value == baseline, try CycleProfile.read(prefs) == baseline
      else { throw Failure.reset }
      session.stage(imported)
      guard session.pending == imported, session.value == baseline, changes == 2,
        try CycleProfile.read(prefs) == baseline
      else { throw Failure.stage }
      session.cancel()
      guard session.pending == nil, changes == 2, try CycleProfile.read(prefs) == baseline
      else { throw Failure.cancel }
      session.stage(imported)
      session.confirm()
      guard changes == 3, session.pending == nil, session.undoAvailable, session.value == custom,
        try CycleProfile.read(prefs) == imported, try CycleRules.load(prefs) == rules
      else { throw Failure.apply }
      session.undo()
      guard changes == 4, !session.undoAvailable, session.value == baseline,
        try CycleProfile.read(prefs) == baseline
      else { throw Failure.undo }

      // A second editor may change the order during the confirmation prompt.
      session.stage(imported)
      prefs.set(CycleOrder.name.rawValue, forKey: CycleOrder.key)
      session.confirm()
      let external = try CycleProfile.read(prefs)
      guard changes == 4, !session.error.isEmpty, external.order == .name,
        external.appearance == baseline.appearance, external.rules == baseline.rules
      else { throw Failure.apply }

      // A broken local record must not be silently replaced by a style edit.
      prefs.set(broken, forKey: CycleRules.key)
      session.open()
      session.select(appearance)
      guard !session.error.isEmpty, changes == 4, prefs.data(forKey: CycleRules.key) == broken,
        try Data(contentsOf: file) == data
      else { throw Failure.damaged }
      print(
        "cycle-profile sandbox=1 defaults=isolated file=roundtrip malformed=blocked select=1 cancel=1 confirm=1 reset=1 undo=1"
      )
    }
  }
#endif
