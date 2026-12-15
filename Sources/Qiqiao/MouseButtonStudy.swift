#if PREVIEW_FIXTURES
  import AppKit

  @MainActor enum MouseButtonStudy {
    private final class Synthetic: MouseButtonInput {
      var current: MouseButtons.Target?
      var sent = 0
      var correct = true
      var session: MouseButtonPairing?
      func start(
        perform: @escaping @MainActor (Int) -> Bool,
        interrupted: @escaping @MainActor () -> Void
      ) -> Bool {
        session = MouseButtonPairing(perform: perform, interrupted: interrupted)
        return true
      }
      func stop() {
        session?.stop()
        session = nil
      }
      func emit(_ type: CGEventType, _ button: Int64 = 3) -> Bool {
        session?.consume(type, button: button, flags: [], pid: 0, tag: 0) == true
      }
    }

    static func run(_ defaults: UserDefaults, stage: String) throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let driver = Synthetic()
      let excluded = "local.synthetic.Excluded"
      let first = MouseButtons.Target(pid: getpid() + 1, id: "local.synthetic.First")
      let other = MouseButtons.Target(pid: getpid() + 2, id: excluded)
      driver.current = first
      let buttons = MouseButtons(
        input: driver,
        environment: .init(
          target: { driver.current }, permitted: { true }, available: { true }, hasConflict: { false },
          send: { pid, down, up in
            driver.sent += 1
            driver.correct =
              driver.correct && pid == first.pid && down.type == .keyDown && up.type == .keyUp
              && [down, up].allSatisfy {
                $0.flags == .maskCommand && $0.getIntegerValueField(.keyboardEventKeycode) == 8
              }
          }))
      buttons.load(defaults)
      func check(_ condition: Bool) throws {
        if !condition { throw CocoaError(.fileReadCorruptFile) }
      }
      try check(!buttons.enabled && driver.session == nil)
      switch stage {
      case "write":
        try check(!buttons.damaged && buttons.rules.isEmpty)
        buttons.set(.shortcut(.copy), button: 3, app: nil)
        buttons.set(.system, button: 3, app: excluded)
        try check(buttons.rules.count == 2)
      case "read":
        try check(buttons.rules.count == 2 && !buttons.damaged)
        buttons.start()
        try check(buttons.enabled && !driver.emit(.otherMouseDown, 1))
        try check(driver.emit(.otherMouseDown) && driver.emit(.otherMouseDown))
        driver.current = other
        try check(driver.emit(.otherMouseDragged) && driver.emit(.otherMouseUp))
        try check(!driver.emit(.otherMouseDown) && !driver.emit(.otherMouseUp))
        try check(driver.sent == 1 && driver.correct)
        try check(!driver.emit(.tapDisabledByTimeout) && !buttons.enabled && driver.session == nil)
        defaults.set(Data("future-format".utf8), forKey: MouseButtonStore.key)
      case "damaged":
        buttons.start()
        try check(buttons.damaged && !buttons.enabled && driver.session == nil)
        try check(defaults.data(forKey: MouseButtonStore.key) == Data("future-format".utf8))
        buttons.reset()
        try check(!buttons.damaged && buttons.rules.isEmpty)
      case "clean":
        try check(
          !buttons.damaged && buttons.rules.isEmpty
            && defaults.object(forKey: MouseButtonStore.key) == nil)
      default: throw CocoaError(.fileReadUnsupportedScheme)
      }
      print("mouse-buttons sandbox=1 stage=\(stage) synthetic=1 tap=off posted=0 pairs=\(driver.sent)")
    }
  }
#endif
