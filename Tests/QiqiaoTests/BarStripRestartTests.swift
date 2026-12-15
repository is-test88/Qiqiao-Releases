import Foundation
import Testing

@testable import Qiqiao

@MainActor @Test(arguments: [false, true])
func barStripRefreshReplacesRestartedOwnerWithoutReusingIcons(reusedPID: Bool) async throws {
  let suite = "BarStripRestartTests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }

  let source = Catalog()
  var layouts = BarProfiles()
  layouts.add(name: "工作", rules: BarRules([
    "arrOfNormalHidden": ["文稿 >>> sample.doc"],
    "arrOfForEverHidden": ["私密 >>> SAMPLE.SECRET"],
  ]))
  source.installLayouts(layouts)

  let old = Target(pid: 4101, name: "文稿", detail: "", appOnly: true,
    bundle: "sample.doc", launched: Date(timeIntervalSince1970: 100))
  let replacement = Target(pid: reusedPID ? old.pid : 4103, name: old.name, detail: "",
    appOnly: true, bundle: old.bundle, launched: Date(timeIntervalSince1970: 200))
  let secret = Target(pid: 4102, name: "私密", detail: "", appOnly: true,
    bundle: "sample.secret", launched: Date(timeIntervalSince1970: 101))
  let oldIcon = Target(pid: old.pid, name: old.name, detail: "旧图标", appOnly: false,
    bundle: old.bundle, launched: old.launched)
  var current = old
  var scans = [[UUID]]()
  let services = BarStrip.Services(
    apps: { [secret, current] },
    access: { .controls },
    scan: { owners in
      scans.append(owners.map(\.id))
      // The old process exits after supplying its icon but before the scan is consumed.
      current = replacement
      return [oldIcon]
    },
    valid: { row in
      [secret, current].contains {
        $0.pid == row.pid && $0.bundle == row.bundle && $0.launched == row.launched
      }
    },
    activate: { _ in Issue.record("刷新不应激活应用"); return false },
    press: { _ in Issue.record("刷新不应点按图标"); return false })
  let strip = BarStrip(source: source, services: services, defaults: defaults)
  defer { strip.close() }

  strip.refresh()
  #expect(strip.page.items.map(\.id) == [old.id])
  await strip.wait()

  #expect(scans == [[old.id]])
  let page = strip.page
  #expect(page.sections == [.ordinary])
  #expect(page.items.map(\.bundle) == [replacement.bundle])
  let entry = try #require(page.items.first)
  #expect(entry.appOnly && entry.id != oldIcon.id)
  #expect(entry.pid == replacement.pid)
  #expect(entry.launched == replacement.launched)
}
