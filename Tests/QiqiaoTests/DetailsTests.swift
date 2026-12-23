import AppKit
import Testing

@testable import Qiqiao

@Test func sevenPaperPatternsPreserveTheCutsAndFitWithoutOverlap() {
  // Two convex cuts may share an edge or a vertex, never an interior.
  func separate(_ a: [CGPoint], _ b: [CGPoint]) -> Bool {
    for (p, q) in zip(a, a.dropFirst() + [a[0]]) {
      let dx = q.x - p.x, dy = q.y - p.y
      func project(_ value: CGPoint) -> CGFloat { dx * value.y - dy * value.x }
      if a.map(project).max()! <= b.map(project).min()! + 0.00001
           || b.map(project).max()! <= a.map(project).min()! + 0.00001 { return true }
    }
    return false
  }

  #expect(Set(Module.allCases.map(PaperScene.init(tool:))) == Set(PaperScene.allCases))
  #expect(PaperScene.bird.stepped(-1) == .square)
  #expect(PaperScene.square.stepped(1) == .bird)
  for scene in PaperScene.allCases {
    let cuts = zip(PaperScene.cuts, scene.layout).map { cut, pose in
      let transform = CGAffineTransform(translationX: pose.x, y: pose.y)
        .rotated(by: pose.degrees * .pi / 180)
      return cut.map { $0.applying(transform) }
    }
    #expect(cuts.count == 7)
    var area: CGFloat = 0
    for (i, polygon) in cuts.enumerated() {
      #expect(polygon.allSatisfy { abs($0.x) <= 6.00001 && abs($0.y) <= 3.50001 }, "\(scene)")
      var twice: CGFloat = 0
      for (a,b) in zip(polygon, polygon.dropFirst() + [polygon[0]]) {
        twice += a.x * b.y - a.y * b.x
      }
      area += abs(twice) / 2
      for j in cuts.indices where i < j {
        #expect(separate(polygon, cuts[j]) || separate(cuts[j], polygon), "\(scene) · \(i), \(j)")
      }
    }
    #expect(abs(area - 16) < 0.00001)
  }
}

@MainActor @Test func stickersAreTransparentAndNeverReplaceNewerClipboardContents() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for scene in PaperScene.allCases {
    let result = await scene.copySticker(to: ShotClipboard(board))
    try #require(result == .copied)
    let bytes = try #require(board.data(forType: .png))
    let sticker = try #require(NSBitmapImageRep(data: bytes))
    let w = sticker.pixelsWide, h = sticker.pixelsHigh
    #expect(sticker.hasAlpha)
    #expect(w >= 256 && h >= 256 && w <= 820 && h <= 520)
    // A margin on all sides, and nonempty paint inside. Sample alpha rather
    // than compare host-specific color profiles, gradients or antialiasing.
    var paint = 0
    for y in stride(from: 0, to: h, by: 8) {
      for x in stride(from: 0, to: w, by: 8) {
        if sticker.colorAt(x: x, y: y)?.alphaComponent ?? 0 > 0.1 {
          paint += 1
          #expect(min(x, w - x, y, h - y) >= 8)
        }
      }
    }
    #expect((880...1350).contains(paint), "\(scene) / \(paint)")
  }
  let older = ShotClipboard(board)
  let stamp = try #require(Clip.writePlain("新复制的内容", to: board))
  let result = await PaperScene.cat.copySticker(to: older)
  #expect(result == .changed && board.changeCount == stamp)
  #expect(board.string(forType: .string) == "新复制的内容")
}

@MainActor @Test func lookupExplainsTheCurrentShortcutWithoutRunningIt() throws {
  let keys = Shortcut(reserved: { [] }, registerQuickKey: { _,_,_ in {} })
  defer { keys.stop() }
  var invoked = false
  keys.invoke = { _ in invoked = true }
  let unassigned = Feature.search("⇧⌘V", shortcuts: keys)
  #expect(unassigned.first?.binding == nil && unassigned.first?.route == .shortcuts)
  #expect(unassigned.first?.detail.contains("没有为 ⇧⌘V 设置") == true)
  try #require(keys.bind(.area, .pasteMigration, persist: false) == nil)
  for query in ["⇧⌘V", "CMD Shift v", "shift+command+V", "Ｃｍｄ＋Ｓｈｉｆｔ＋Ｖ", "⌘⇧v"] {
    let matches = Feature.search(query, shortcuts: keys)
    #expect(matches.count == 1)
    #expect(matches.first?.route == .shortcuts)
    #expect(matches.first?.binding == .action(.area))
    #expect(matches.first?.title == QuickAction.area.title)
    #expect(matches.first?.module == .capture)
    #expect(matches.first?.detail.contains(QuickAction.area.purpose) == true)
  }
  try #require(keys.bind(.area, .init(modifier: "⌥", letter: "J"), persist: false) == nil)
  #expect(Feature.search("⇧⌘V", shortcuts: keys).first?.binding == nil)
  #expect(Feature.search("alt + j", shortcuts: keys).first?.binding == .action(.area))
  #expect(Feature.search("opt+Tab", shortcuts: keys).first?.id == "windows.cycle")
  for query in ["J", "⌘J", "Cmd + alt + J", "option option J", "control", "⌥JK", "请帮我⌥J"] {
    #expect(!Feature.search(query, shortcuts: keys).contains { $0.binding != nil })
  }
  #expect(!invoked)
}

@MainActor @Test func lookupFindsCycleGroupsInEitherDirectionAndKeepsConflictsVisible() throws {
  let suite = "Details.Shortcuts." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let keys = Shortcut(defaults: defaults, reserved: { [] }, foreground: { "test" },
                      registerQuickKey: { _,_,_ in {} }, registerCycleKey: { _,_,_ in nil })
  defer { keys.stop() }
  try #require(keys.bind(.area, .init(modifier: "⌥", letter: "J"), persist: false) == nil)
  let group = CycleBinding(letter: "J", appsOnly: true, order: .recent)
  try #require(keys.updateCycleBindings([group]) == nil)
  try #require(keys.bindingConflicts.contains("J"))
  let hits = Feature.search("Option+j", shortcuts: keys)
  #expect(hits.map(\.binding) == [.action(.area), .cycleGroups])
  #expect(hits.last?.detail.contains("冲突") == true)
  for query in ["alt shift j", "⇧⌥J", "⌥⇧J", "Ｏｐｔ＋Ｓｈｉｆｔ＋Ｊ"] {
    let reverse = Feature.search(query, shortcuts: keys)
    #expect(reverse.count == 1 && reverse.first?.binding == .cycleGroups)
    #expect(reverse.first?.title.contains("反向") == true)
  }
  #expect(Feature.search("Shift Alt Tab", shortcuts: keys).first?.binding == .cycleTab)
  #expect(Feature.search("⌥Tab", shortcuts: keys).first?.detail.contains("尚未开启") == true)
  try #require(keys.updateCycleBindings([]) == nil)
  #expect(Feature.search("⇧⌥J", shortcuts: keys).first?.binding == nil)
}

@MainActor @Test func searchUnderstandsTheTaskWithoutItsFeatureName() {
  for (phrase, id) in [
    ("菜单栏图标不见了", "bar.find"), ("刚才复制的", "clip.history"), ("截下拉菜单", "shot.timing"),
    ("下载时不睡眠", "awake.screen"), ("复制名称清单", "shelf.files"),
    ("滚轮反了", "mouse.axis"), ("找不到窗口", "windows.find"),
  ] {
    #expect(Feature.search(phrase).first?.id == id)
  }
}

@MainActor @Test func wakePreviewUsesRealElapsedTimeAtMidnightAndSeasonalClockChanges() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
  let late = try #require(calendar.date(from:
    DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 45)))
  #expect(WakePreview.label(minutes: 30, active: true, now: late, calendar: calendar) == "重新计时至 1月1日 00:15")
  let spring = try #require(calendar.date(from:
    DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 45)))
  #expect(WakePreview.label(minutes: 30, active: false, now: spring, calendar: calendar) == "预计至 03:15")
  #expect(WakePreview.label(minutes: 0, active: false, now: late).contains("持续唤醒"))
}

@MainActor @Test func firstUseCanExploreWithoutConfirmingPermissions() throws {
  _ = NSApplication.shared
  let defaults = UserDefaults.standard
  let prior = defaults.object(forKey: FirstUse.seenKey)
  defer { defaults.set(prior, forKey: FirstUse.seenKey) }
  let page = FirstUse()
  var shelves = 0
  page.onStart = { Issue.record("不应进入已授权的引导完成路径") }
  page.onExplore = {
    #expect(page.window == nil)
    shelves += 1
  }
  defer { page.onExplore = {} }
  _ = page.prepareWindow()
  page.explore()
  page.explore()
  #expect(shelves == 1)
  #expect(defaults.bool(forKey: FirstUse.seenKey))
}

@MainActor @Test func staleGroupingUndoCannotReplaceTheNextArrangement() throws {
  let model = Model()
  model.configure(.bar)
  let catalog = model.catalog
  let rows = ["calendar", "music", "mail"].map {
    Target(pid: getpid(), name: $0, detail: "", appOnly: true, bundle: $0)
  }
  let first = BarRules(["arrOfAlwaysDisplay": ["日历 >>> calendar", "音乐 >>> music", "邮件 >>> mail"]])
  catalog.barLibrary.change { _ = $0.add(name: "日常", rules: first) }
  catalog.applyRules(first)
  catalog.refreshBar(apps: { rows }, authorization: { .sandbox }) { _ in [] }
  let scanned = catalog.listedBarRows.map(\.id)
  try #require(scanned.count == 3)
  let prior = catalog.barLibrary.revision
  let next = try first.moving(bundle: "music", name: "音乐", to: .ordinary)
  let committed = catalog.barLibrary.commit(next, replacing: first, revision: prior)
  try #require(committed)
  catalog.applyArrangement(next)
  let latest = catalog.barLibrary.revision
  model.undoBarEdit(prior)
  #expect(catalog.barLibrary.revision == latest)
  #expect(catalog.rules == next)
  model.undoBarEdit(latest)
  #expect(catalog.rules == first)
  #expect(!catalog.loading)
  #expect(catalog.listedBarRows.map(\.id) == scanned)
  #expect(catalog.barLibrary.layouts.selected?.rules == first)
}
