import Foundation
import Testing
@testable import Qiqiao

@MainActor @Test func studioRestoresOnlyExplicitModuleChoices() throws {
  let name = "test.studio." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let model = Model(menuDefaults: defaults)
  #expect(model.launch.lastModule == .paste)
  model.launch.lastModule = .windows
  for tab in Module.allCases {
    model.query = "测试"
    model.settings = true
    model.configure(tab)
    #expect(model.configuring && model.tab == tab && model.query.isEmpty)
    #expect(!model.browsingCatalog && model.catalog.rows.isEmpty)
    #expect(!ShelfPasteView.enabled(model))
  }
  model.select(.paste)
  #expect(!model.configuring && !model.settings && model.tab == .paste)
  #expect(LaunchOptions(defaults: defaults).lastModule == .windows)
  defaults.set("unknown", forKey: "workspace.module.v1")
  #expect(model.launch.lastModule == .paste)
}

@MainActor @Test func studioToolInvocationDoesNotChangeGlobalShortcutContext() {
  let model = Model()
  model.configure(.paste)
  var invocations: [Bool] = []
  model.shortcut.invoke = { [weak model] action in
    #expect(action == .pasteList)
    invocations.append(model?.invokingFromPreferences ?? false)
  }
  model.runFromPreferences(.pasteList)
  model.shortcut.invoke?(.pasteList)
  #expect(invocations == [true, false])
  #expect(model.configuring)
}

@MainActor @Test func studioSwitchGroupExplainsOccupiedKeys() {
  let manager = Shortcut(reserved: { [] }, registerQuickKey: { _, _, _ in {} })
  defer { manager.stop() }
  #expect(manager.bind(.area, QuickAction.area.suggestion, persist: false) == nil)
  #expect(manager.occupiedCycleKey("A") == "已用于" + QuickAction.area.title)
  #expect(manager.occupiedCycleKey("B") == nil)
  manager.mouseConflict = { $0.letter == "B" }
  #expect(manager.occupiedCycleKey("B") == "已用于鼠标按键")
}

@Test func studioShortcutGroupsCoverEveryCommandOnce() {
  let groups = ShortcutGroup.allCases
  let all = groups.flatMap(\.actions)
  #expect(all.count == QuickAction.allCases.count)
  #expect(Set(all) == Set(QuickAction.allCases))
  #expect(Set(all.map(\.purpose)).count == all.count)
  for module in Module.allCases {
    let group = groups.first { $0.title == module.rawValue }
    #expect(group?.actions.contains(module.primaryAction) == true)
  }
}

@Test func wheelTapeKeepsItsLabelsAndTicksAcrossBothSeams() {
  #expect(WheelTapePattern.index(25, count: 99) + 1 == 26)
  #expect(WheelTapePattern.index(-1, count: 99) + 1 == 99)
  for spacing: CGFloat in [128, 200] {
    for distance: CGFloat in [-102400.75, -7128.5, 7128.5, 102400.75] {
      let point = WheelTapePattern.wrapped(CGPoint(x: distance, y: distance), spacing: spacing)
      #expect((distance - point.x).truncatingRemainder(dividingBy: 7 * spacing) == 0)
      #expect((distance - point.x).truncatingRemainder(dividingBy: 200) == 0)
      #expect((distance - point.y).truncatingRemainder(dividingBy: 36 * 99) == 0)
      #expect((distance - point.y).truncatingRemainder(dividingBy: 36 * 6) == 0)
    }
  }
}

@Test func hoverHintsStayInsidePanelAndClearTheButton() {
  for size in [CGSize(width: 480, height: 270), CGSize(width: 500, height: 56), CGSize(width: 156, height: 36)] {
    for x in [CGFloat(4), size.width - 30] {
      for y in [CGFloat(4), size.height - 30] {
        let button = CGRect(x: x, y: y, width: 26, height: 26)
        let center = PanelHintLayout.center(button: button, width: 86, in: size)
        let hint = CGRect(x: center.x - 43, y: center.y - 13, width: 86, height: 26)
        #expect(CGRect(origin: .zero, size: size).contains(hint))
        #expect(!button.intersects(hint))
      }
    }
  }
}
