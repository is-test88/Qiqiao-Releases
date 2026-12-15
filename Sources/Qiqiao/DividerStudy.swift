#if PREVIEW_FIXTURES
  import AppKit

  @MainActor enum DividerStudy {
    static func verify() throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      try DividerPressStudy.verify()
      for i in 0..<1000 {
        let screen = CGRect(
          x: -3600 + CGFloat(i % 29) * 17, y: -1800 + CGFloat(i) * 3,
          width: 1280 + CGFloat(i % 101) * 16, height: 800 + CGFloat(i % 41) * 8)
        let height = CGFloat(24 + i % 9)
        let inset = CGFloat(70 + i % 36)
        let left = CGRect(
          x: screen.minX, y: screen.maxY - height, width: screen.width / 2 - inset,
          height: height)
        let right = left.offsetBy(dx: screen.width / 2 + inset, dy: 0)
        let anchor = CGRect(
          x: right.maxX - 100, y: right.minY, width: 24, height: height)
        func layout(_ edge: CGFloat, _ icon: CGRect, width: CGFloat = 24) -> BarLayout {
          BarLayout(
            divider: CGRect(x: edge - width, y: right.minY, width: width, height: height),
            anchor: icon, screen: screen)
        }
        let edge = anchor.minX - CGFloat(20 + i % 65)
        let bar = layout(edge, anchor)
        let collapsed = layout(edge, anchor, width: screen.width + 128)
        let drift = layout(anchor.maxX + 20, anchor, width: screen.width + 128)
        let blocked = layout(left.maxX - 60, anchor.offsetBy(dx: screen.midX - anchor.midX, dy: 0))
        let covered = layout(screen.midX, anchor)
        guard bar.reachable(left: left, right: right),
          collapsed.reachable(left: left, right: right),
          bar.reachable(left: nil, right: nil),
          layout(left.maxX, anchor).reachable(left: left, right: right),
          !layout(left.maxX + 0.5, anchor).reachable(left: left, right: right),
          layout(right.minX + 20, anchor).reachable(left: left, right: right),
          !layout(right.minX + 19.5, anchor).reachable(left: left, right: right),
          !bar.reachable(left: left, right: right.offsetBy(dx: 1, dy: 0)),
          !blocked.reachable(left: left, right: right),
          !covered.reachable(left: left, right: right),
          !drift.reachable(left: left, right: right),
          DividerSchedule.check(collapsed, width: screen.width) == .keep,
          DividerSchedule.check(drift, width: screen.width) == .expand(automatic: false)
        else { throw CocoaError(.fileReadCorruptFile) }

        // The collapsed status item extends offscreen. Its visible blank area
        // is the only trigger, even when other controls share the same strip.
        let blank = CGPoint(x: edge - 64, y: right.midY)
        let notch = CGPoint(x: screen.midX, y: right.midY)
        let arrow = CGPoint(x: edge - 10, y: right.midY)
        let neighbor = CGPoint(x: edge + 10, y: right.midY)
        func eligible(
          _ mode: DividerHover, at point: CGPoint, pressed: Bool = false,
          modified: Bool = false, menu: Bool = false
        ) -> Bool {
          mode.eligible(
            layout: collapsed, left: left, right: right, pointer: point, pressed: pressed,
            modified: modified, menu: menu)
        }
        guard !eligible(.off, at: blank), eligible(.normal, at: blank),
          DividerHover.allCases.allSatisfy({ mode in
            eligible(mode, at: blank) == (mode != .off)
              && !eligible(mode, at: notch) && !eligible(mode, at: arrow)
              && !eligible(mode, at: neighbor)
              && !eligible(mode, at: blank, modified: true)
              && !eligible(mode, at: blank, pressed: true)
              && !eligible(mode, at: blank, menu: true)
          })
        else { throw CocoaError(.fileReadCorruptFile) }

        var schedule = DividerSchedule()
        schedule.expanded(automatic: true)
        let away = CGPoint(x: anchor.midX, y: screen.midY)
        let top = CGPoint(x: edge - 12, y: screen.maxY)
        func expiry(_ point: CGPoint, pressed: Bool = false, waited: Int = 0)
          -> DividerSchedule.Expiry
        {
          schedule.expiry(layout: bar, pointer: point, dragging: pressed, waited: waited)
        }
        guard expiry(away) == .collapse, expiry(top) == .wait,
          expiry(top, waited: 29) == .wait, expiry(away, waited: 1) == .restart,
          expiry(away, pressed: true) == .wait,
          expiry(away, pressed: true, waited: 29) == .wait,
          expiry(away, pressed: true, waited: 30) == .cancel
        else { throw CocoaError(.fileReadCorruptFile) }
        schedule.menu(tracking: true)
        schedule.menu(tracking: true)
        schedule.menu(tracking: false)
        guard expiry(away) == .cancel else { throw CocoaError(.fileReadCorruptFile) }
        schedule.menu(tracking: false)
        guard expiry(away) == .collapse,
          schedule.expiry(layout: nil, pointer: away, dragging: false) == .cancel,
          case .expand(let automatic) = DividerSchedule.check(nil, width: screen.width)
        else { throw CocoaError(.fileReadCorruptFile) }
        schedule.expanded(automatic: automatic)
        schedule.menu(tracking: true)
        schedule.menu(tracking: false)
        guard !schedule.ready, expiry(top) == .cancel, expiry(away) == .cancel
        else { throw CocoaError(.fileReadCorruptFile) }
      }
      print(
        "divider-hover sandbox=1 synthetic=1000 modes=all off=blocked blank=allowed notch=blocked arrow=blocked neighbor=blocked modified=blocked pressed=blocked menu=blocked"
      )
      print(
        "divider sandbox=1 synthetic=1000 notch=guarded drift=blocked hold=kept hover=restart drag=wait nested=paused missing=expanded"
      )
    }
  }
#endif
