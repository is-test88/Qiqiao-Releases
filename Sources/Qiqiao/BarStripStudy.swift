#if PREVIEW_FIXTURES
  import Foundation

  @MainActor enum BarStripStudy {
    private enum Failure: Error {
      case initial, compact, relaxed, reflow, privacy, restore, refresh
    }

    // Exercise the store fallback separately from the synthetic icon comparison.
    private static func verifyRecovery() async throws {
      let catalog = Catalog()
      let rules = try BarRules(["arrOfAlwaysDisplay": ["甲 >>> a", "离线 >>> c", "乙 >>> b"]])
        .reordered(bundle: "b", by: -2)
      catalog.applyRules(rules)
      func row(_ bundle: String, _ time: TimeInterval, icon: Bool = false) -> Target {
        Target(pid: bundle == "a" ? 1 : 2, name: bundle, detail: icon ? "标记" : "",
          appOnly: !icon, bundle: bundle, launched: Date(timeIntervalSince1970: time))
      }
      let old = row("a", 10, icon: true)
      let running = [row("a", 20), row("b", 10)]
      var scanned = false
      catalog.refreshBar(apps: { running }, authorization: {
        DesktopAccess.resolve(sandboxed: AppEnvironment.sandboxed, authorized: true)
      }) { _ in
        scanned = true
        return [old]
      }
      await catalog.waitForRefresh()
      guard !scanned, catalog.access == .sandbox, catalog.rows.allSatisfy({ $0.appOnly }),
        catalog.rows.map(\.bundle) == ["b", "a", "c"],
        catalog.rows.map(\.launched) == [running[1].launched, running[0].launched, nil]
      else { throw Failure.refresh }

      var cache = BarRecovery()
      let a = row("a", 20, icon: true)
      let b = row("b", 10, icon: true)
      _ = cache.finish(rules: rules, live: [a, row("a", 20, icon: true), b], running: running)
      let rows = cache.finish(rules: rules, live: [old, a, b], running: running)
      guard rows.prefix(2).map(\.id) == [b.id, a.id], cache.missing.isEmpty,
        cache.reserveRetry(at: .seconds(1)), !cache.reserveRetry(at: .seconds(2))
      else { throw Failure.refresh }
      print("bar-recheck sandbox=1 synthetic=1 ax=unused order=kept offline=1 stale=blocked partial=retry cooldown=1")
    }

    static func verify() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      try await verifyRecovery()
      let suite = "local.qiqiao.sandboxprobe.strip." + UUID().uuidString
      let other = suite + ".other"
      let key = "bar.strip.spacing.v1"
      guard let defaults = UserDefaults(suiteName: suite),
        let isolated = UserDefaults(suiteName: other)
      else { throw CocoaError(.fileReadUnknown) }
      defer {
        defaults.removePersistentDomain(forName: suite)
        isolated.removePersistentDomain(forName: other)
      }
      let source = Catalog()
      var profiles = BarProfiles()
      profiles.add(name: "测试", rules: BarRules([
        "arrOfForEverHidden": ["保密 >>> demo.secret"],
        "arrOfAlwaysDisplay": (0...8).map { "测试 >>> demo.\($0)" },
      ]))
      source.installLayouts(profiles)
      let rows = (0...9).map { i in
        Target(
          pid: pid_t(i + 1), name: "测试", detail: "", appOnly: true,
          bundle: i == 9 ? "demo.secret" : "demo.\(i)")
      }
      var activated = [UUID]()
      var forbidden = false
      var enumerations = 0
      let services = BarStrip.Services(
        apps: {
          enumerations += 1
          return rows
        },
        access: { DesktopAccess.resolve(sandboxed: AppEnvironment.sandboxed, authorized: true) },
        scan: { _ in
          forbidden = true
          return []
        }, valid: { _ in true },
        activate: {
          activated.append($0.id)
          return true
        },
        press: { _ in
          forbidden = true
          return false
        })
      let strip = BarStrip(source: source, services: services, defaults: defaults)
      let wide = CGRect(x: 0, y: 0, width: 1280, height: 800)
      strip.reflow(in: wide)
      guard strip.spacing == .standard, strip.width == 472, enumerations == 0 else {
        throw Failure.initial
      }
      strip.refresh()
      await strip.wait()
      guard strip.page.items.map(\.id) == rows.prefix(8).map(\.id), strip.page.pages == 2,
        enumerations == 1
      else { throw Failure.initial }
      strip.turn(1)
      guard strip.page.items.map(\.id) == [rows[8].id] else { throw Failure.initial }
      strip.togglePin()
      strip.setSpacing(.compact)
      guard strip.spacing == .compact, strip.width == 444, strip.pinned,
        strip.page.page == 1, strip.page.items.map(\.id) == [rows[8].id]
      else { throw Failure.compact }
      strip.setSpacing(.relaxed)
      guard strip.spacing == .relaxed, strip.width == 514, strip.pinned,
        strip.page.page == 1, strip.page.items.map(\.id) == [rows[8].id]
      else { throw Failure.relaxed }
      strip.open(rows[8], application: true)
      await strip.wait()
      guard strip.pinned, !forbidden, activated == [rows[8].id], strip.page.items.count == 1
      else { throw CocoaError(.fileReadCorruptFile) }

      // Reflow must retain the current item and keep both pages free of private rows.
      let narrow = CGRect(x: -420, y: 0, width: 420, height: 640)
      strip.reflow(in: narrow)
      guard strip.pinned, strip.width <= narrow.width, strip.capacity < 8,
        strip.page.page == 1, strip.page.pages == 2,
        strip.page.items.contains(where: { $0.id == rows[8].id })
      else { throw Failure.reflow }
      let tail = strip.page.items
      strip.open(rows[9], application: true)
      await strip.wait()
      strip.turn(-1)
      guard (strip.page.items + tail).map(\.id) == rows.prefix(9).map(\.id),
        activated == [rows[8].id], !forbidden
      else { throw Failure.privacy }
      strip.close()
      guard !strip.pinned, strip.page.items.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
      print(
        "bar-strip sandbox=1 synthetic=10 private=excluded pages=2 ax=unused pin=kept close=cleared"
      )

      guard let reopened = UserDefaults(suiteName: suite),
        let stored = reopened.persistentDomain(forName: suite),
        Set(stored.keys) == [key], isolated.object(forKey: key) == nil
      else { throw Failure.restore }
      let restored = BarStrip(source: source, services: services, defaults: reopened)
      let separate = BarStrip(source: source, services: services, defaults: isolated)
      restored.reflow(in: wide)
      separate.reflow(in: wide)
      guard restored.spacing == .relaxed, restored.width == 514,
        separate.spacing == .standard, separate.width == 472,
        !restored.pinned, restored.page.items.isEmpty
      else { throw Failure.restore }
      guard enumerations == 1, !forbidden else { throw Failure.refresh }
      print(
        "bar-spacing sandbox=1 synthetic=10 defaults=isolated restored=relaxed widths=472,444,514 narrow=fit page=kept private=excluded enumerations=1 ax=unused"
      )
    }
  }
#endif
