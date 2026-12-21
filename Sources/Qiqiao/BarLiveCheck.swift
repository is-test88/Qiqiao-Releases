#if PREVIEW_FIXTURES
  import AppKit

  /// Real menu bar check of a developer build:
  ///
  ///     七巧 --bar-live @3:groups:org.example.a,org.example.b @2:arrange @40:reveal @4:collapse @3:quit
  ///
  /// Each step runs that many seconds after the previous one, once the status
  /// item is attached. Run it in an isolated test account, or name only test
  /// applications: `groups` hides the listed bundles as the collapsed group.
  ///
  /// Only `arrange` moves icons: the test applications named in `groups`, and
  /// whatever sits between them and this icon. A repair that would drag icons
  /// on its own is switched off.
  @MainActor enum BarLiveCheck {
    private struct Step {
      let delay: Duration
      let name: String
      let value: String
    }

    static func start(model: Model) {
      guard let index = CommandLine.arguments.firstIndex(of: "--bar-live") else { return }
      // Only the `arrange` step may move icons, whatever steps a script contains.
      model.divider.repairOrder = nil
      let steps = CommandLine.arguments.dropFirst(index + 1).prefix { !$0.hasPrefix("--") }.compactMap { token -> Step? in
        let parts = token.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0].first == "@",
          let seconds = Double(parts[0].dropFirst()) else { return nil }
        return Step(
          delay: .milliseconds(Int(seconds * 1000)), name: String(parts[1]),
          value: parts.count > 2 ? String(parts[2]) : "")
      }
      Task { @MainActor in
        for step in steps {
          do { try await Task.sleep(for: step.delay) } catch { return }
          run(step, model: model)
        }
      }
    }

    private static func run(_ step: Step, model: Model) {
      let divider = model.divider
      let before = state(divider)
      let host = NSApp.delegate as? Host
      switch step.name {
      case "groups":
        let rules = BarRules([
          "arrOfNormalHidden": step.value.split(separator: ",").map { "样本 \($0) >>> \($0)" }
        ])
        model.catalog.barLibrary.change { _ = $0.add(name: "实机验收", rules: rules) }
        model.catalog.reloadLayout()
        divider.applicationMode = true
        divider.start()
        divider.collapseIfExpanded()
      case "arrange":
        // The edit path itself: shows the collapsed group, moves the icons, hides it again.
        model.arrangeStatusItems()
      case "reveal":
        divider.expand()
      case "collapse":
        divider.collapseIfExpanded()
      case "resign":
        host?.clearDesktopContent(Notification(name: NSWorkspace.sessionDidResignActiveNotification))
      case "active":
        // Unlocking reaches the app through two observers; neither is public.
        NSApp.sendAction(NSSelectorFromString("boundaryChanged:"), to: host,
          from: Notification(name: NSWorkspace.sessionDidBecomeActiveNotification))
        host?.restoreBar()
      case "pause":
        divider.suspend("实机验收：模拟系统展开")
      case "measure":
        // Read-only: where the icons of this display are right now, and whether
        // a hit test at each icon names its owner, which is what a drag needs.
        if let screen = divider.anchor?.button?.window?.screen, let display = ShotDisplay.read(screen),
          let rules = model.catalog.barLibrary.layouts.selected?.rules {
          Task { @MainActor in
            guard let icons = await model.revealedPlacements(rules: rules, screen: screen, display: display) else {
              print("bar-live measurement unavailable: menu bar is still transitioning or the display changed")
              fflush(stdout)
              return
            }
            let names = icons.map { "\($0.bundle)@\(Int($0.frame.minX))+\(Int($0.frame.width))" }
            let misses = icons.filter {
              BarBoundary.owner(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) != $0.pid
            }
            print("bar-live measured \(names.joined(separator: " "))")
            print("bar-live probe idle=\(BarBoundary.idle) icons=\(icons.count) misses=\(misses.count)")
            fflush(stdout)
          }
        }
      case "quit":
        print("bar-live quit \(state(divider))")
        fflush(stdout)
        exit(0)
      default:
        print("bar-live unknown step \(step.name)")
      }
      print("bar-live step=\(step.name) before[\(before)] after[\(state(divider))]")
      fflush(stdout)
    }

    private static func state(_ divider: BarDivider) -> String {
      "mode=\(divider.mode) resume=\(divider.resume.pending) attempts=\(divider.resume.attempts) private=\(divider.hidingPrivate)"
    }
  }
#endif
