import AppKit
import Testing

@testable import Qiqiao

@MainActor struct StatusRouteTests {
  private typealias Action = Qiqiao.Host.StatusAction
  private typealias Flags = NSEvent.ModifierFlags

  private func route(
    _ click: StatusClick, divider: Bool, flags: Flags = [],
    type: NSEvent.EventType? = .leftMouseUp
  ) -> Action {
    Qiqiao.Host.statusAction(type: type, flags: flags, divider: divider, click: click)
  }

  @Test func ordinaryClickUsesPreferenceAndRespectsDividerAvailability() {
    for divider in [false, true] {
      for click in StatusClick.allCases {
        let expected: Action =
          switch click {
          case .panel: .panel
          case .menu: .menu
          case .divider: divider ? .divider : .setup
          case .wake: .wake
          case .area: .area
          case .windows: .windows
          case .mouse: .mouse
          case .paste: .paste
          case .shelf: .shelf
          }
        // Device flags and Caps Lock do not indicate a deliberate chord.
        let plain: [Flags] = [
          [], .capsLock, Flags(rawValue: 0x100), [.capsLock, Flags(rawValue: 1)],
        ]
        for flags in plain {
          #expect(route(click, divider: divider, flags: flags) == expected)
        }
      }
    }
  }

  @Test func existingGesturesOverrideEveryPreference() {
    for divider in [false, true] {
      for click in StatusClick.allCases {
        let control: Flags = [.control, .shift, .option, .command]
        #expect(route(click, divider: divider, flags: .control) == .menu)
        #expect(route(click, divider: divider, flags: control) == .menu)
        #expect(route(click, divider: divider, flags: .shift) == .nextGroup)
        #expect(route(click, divider: divider, flags: [.shift, .command]) == .nextGroup)
        let combined = route(click, divider: divider, flags: [.option, .shift])
        #expect(combined == (divider ? .expand : .nextGroup))
        #expect(route(click, divider: divider, type: .rightMouseUp) == .menu)
        #expect(
          route(click, divider: divider, flags: [.option, .shift], type: .rightMouseUp) == .menu)
        let other: [NSEvent.EventType?] = [
          nil, .leftMouseDown, .rightMouseDown, .otherMouseUp, .keyDown,
        ]
        for type in other {
          #expect(route(click, divider: divider, type: type) == .panel)
          #expect(route(click, divider: divider, flags: control, type: type) == .panel)
        }
        if divider {
          #expect(route(click, divider: true, flags: .option) == .expand)
          #expect(route(click, divider: true, flags: [.option, .command]) == .expand)
        }
      }
    }
  }

  @Test func legacyPowerAndDividerKeepTheirModifierBehavior() {
    for divider in [false, true] {
      #expect(route(.wake, divider: divider, flags: .command) == .wake)
      #expect(route(.divider, divider: divider, flags: .command) == (divider ? .divider : .panel))
      #expect(route(.wake, divider: divider, flags: .option) == (divider ? .expand : .wake))
      #expect(route(.divider, divider: divider, flags: .option) == (divider ? .expand : .panel))
    }
  }

  @Test func unsupportedChordsCannotStartNewActions() {
    let actions: [StatusClick] = [.area, .windows, .mouse, .paste, .shelf, .menu]
    let modifiers: [Flags] = [
      .command, .function, .numericPad, .help, [.command, .capsLock], [.function, .command],
    ]
    for action in actions {
      for divider in [false, true] {
        for flags in modifiers {
          #expect(route(action, divider: divider, flags: flags) == .panel)
        }
      }
      #expect(route(action, divider: false, flags: .option) == .panel)
      #expect(route(action, divider: false, flags: [.option, .command]) == .panel)
    }
  }

  @Test func shortcutMenuKeepsOnlyWakeControlsSettingsAndQuit() throws {
    _ = NSApplication.shared
    let suite = "test.qiqiao.status.route." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = Model(clipDefaults: defaults, menuDefaults: defaults)
    let host = Qiqiao.Host(model: model)
    // Inspect wiring without invoking any menu action or opening the panel.
    let menu = host.statusMenu()
    #expect(menu.items.first?.title == "保持电脑唤醒")
    #expect(menu.items.first?.isSectionHeader == true)
    let commands = menu.items.filter { !$0.isSeparatorItem && !$0.isSectionHeader && $0.view == nil }
    let expected = ["自定义时长…", "七巧设置…", "退出七巧"]
    #expect(commands.map(\.title) == expected)
    #expect(menu.items.allSatisfy { $0.submenu == nil })
    for title in expected {
      let matches = commands.filter { $0.title == title }
      try #require(matches.count == 1)
      let item = matches[0]
      #expect(item.isEnabled && item.target === host)
      #expect(item.action == #selector(Qiqiao.Host.performMenu(_:)))
    }
  }
}

@MainActor @Test func statusSettingsReturnsToFirstModuleAfterMenuTracking() async throws {
  _ = NSApplication.shared
  let model = Model()
  let host = Qiqiao.Host(model: model)
  host.panel.isReleasedWhenClosed = false
  defer { host.panel.close() }
  let item = try #require(host.statusMenu().item(withTitle: "七巧设置…"))
  model.configure(.mouse)
  model.busy = true
  host.openStatusSettings()
  #expect(model.tab == .mouse && !host.panel.isVisible)
  model.busy = false
  for module in [Module.mouse, .paste, .windows] {
    model.configure(module)
    if module == .windows { model.openUpdate() }
    host.performMenu(item)
    #expect(model.tab == module)
    for _ in 0..<50 where model.tab != .bar {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(model.configuring && model.tab == .bar)
    #expect(!model.editingUpdate && host.panel.isVisible)
  }
}
