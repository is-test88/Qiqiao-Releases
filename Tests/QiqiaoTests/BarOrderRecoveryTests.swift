import Foundation
import Testing

@testable import Qiqiao

struct BarOrderRecoveryTests {
  private let sampleRules = BarRules([
    "arrOfNormalHidden": ["甲 >>> alpha", "乙 >>> beta", "丙 >>> gamma"],
    "arrOfForEverHidden": ["私密 >>> secret"],
    "arrOfAlwaysDisplay": [
      "甲 >>> alpha", "其他 >>> delta", "乙 >>> beta", "私密 >>> secret", "丙 >>> gamma",
    ],
  ])

  private func runningApps() -> [Target] {
    ["alpha", "beta", "gamma", "delta", "secret"].enumerated().map { index, bundle in
      Target(
        pid: pid_t(200 + index), name: bundle, detail: "", appOnly: true, bundle: bundle)
    }
  }

  private func liveIcons(_ tag: String) -> [Target] {
    ["alpha", "beta", "gamma", "delta", "secret"].enumerated().map { index, bundle in
      Target(
        pid: pid_t(200 + index), name: bundle, detail: tag, appOnly: false, bundle: bundle)
    }
  }

  @MainActor private func preparedCatalog(
    rules: BarRules? = nil,
    access: DesktopAccess,
    icons: [Target] = []
  ) async -> Catalog {
    let chosen = rules ?? sampleRules
    let catalog = Catalog()
    catalog.barLibrary.change { _ = $0.add(name: "演示", rules: chosen) }
    catalog.applyRules(chosen)
    catalog.refreshBar(
      apps: { runningApps() }, authorization: { access }, retryDelay: .zero
    ) { _ in icons }
    await catalog.waitForRefresh()
    return catalog
  }

  @MainActor @Test func reorderRejectsWhenAccessRevokedBeforeCommitAndAllowsFreshRetry() async throws {
    let catalog = await preparedCatalog(access: .controls, icons: liveIcons("已授权"))
    #expect(catalog.trusted && catalog.section == .ordinary)
    let visible = catalog.filtered("")
    let from = try #require(visible.first { $0.bundle == "alpha" })
    let to = try #require(visible.first { $0.bundle == "gamma" })
    #expect(!from.appOnly && !to.appOnly)

    let staleMove = BarRowMove(row: from.id, revision: catalog.barLibrary.revision)
    let originalRules = catalog.rules
    let originalRevision = catalog.barLibrary.revision
    var reloadSections: [BarSection] = []

    let committed = try staleMove.apply(
      onto: to.id, in: catalog,
      refreshAccess: {
        catalog.refreshBar(
          apps: { runningApps() }, authorization: { .needsPermission }, retryDelay: .zero
        ) { _ in
          Issue.record("撤权后不应扫描真实图标")
          return []
        }
      },
      reload: { reloadSections.append($0) })

    #expect(!committed)
    #expect(reloadSections.isEmpty)
    #expect(catalog.access == .needsPermission)
    #expect(catalog.rows.allSatisfy { $0.appOnly })
    #expect(catalog.barLibrary.revision == originalRevision)
    #expect(catalog.barLibrary.layouts.selected?.rules == originalRules)

    let downgraded = catalog.filtered("")
    let retryFrom = try #require(downgraded.first { $0.bundle == "alpha" })
    let retryTo = try #require(downgraded.first { $0.bundle == "gamma" })
    let freshMove = BarRowMove(row: retryFrom.id, revision: catalog.barLibrary.revision)

    let retried = try freshMove.apply(
      onto: retryTo.id, in: catalog,
      refreshAccess: {},
      reload: { section in
        reloadSections.append(section)
        let next = catalog.barLibrary.layouts.selected?.rules ?? BarRules()
        catalog.applyRules(next)
        catalog.refreshBar(
          apps: { runningApps() }, authorization: { .needsPermission }, retryDelay: .zero
        ) { _ in [] }
        if next.hasRules { catalog.section = section }
      })

    #expect(retried)
    #expect(reloadSections == [.ordinary])
    #expect(catalog.section == .ordinary)
    #expect(catalog.rules.position(of: "alpha")?.index == 2)
    #expect(catalog.rules.position(of: "beta")?.index == 0)
    #expect(catalog.rules.position(of: "gamma")?.index == 1)
    #expect(catalog.barLibrary.canUndo)

    catalog.barLibrary.undo()
    #expect(catalog.barLibrary.layouts.selected?.rules == originalRules)
    #expect(
      try !freshMove.apply(
        onto: retryTo.id, in: catalog, refreshAccess: {}, reload: { _ in }))
  }

  @MainActor @Test func reorderRejectsWhenAccessGrantedBeforeCommitAndRetriesOnLiveIcons() async throws {
    let catalog = await preparedCatalog(access: .needsPermission)
    #expect(catalog.access == .needsPermission && catalog.section == .ordinary)
    let beforeRows = catalog.filtered("")
    let from = try #require(beforeRows.first { $0.bundle == "alpha" })
    let to = try #require(beforeRows.first { $0.bundle == "beta" })
    let staleMove = BarRowMove(row: from.id, revision: catalog.barLibrary.revision)
    let originalRules = catalog.rules
    let originalRevision = catalog.barLibrary.revision
    var reloadCount = 0

    let committed = try staleMove.apply(
      onto: to.id, in: catalog,
      refreshAccess: {
        catalog.refreshBar(
          apps: { runningApps() }, authorization: { .controls }, retryDelay: .zero
        ) { _ in liveIcons("恢复授权") }
      },
      reload: { _ in reloadCount += 1 })

    #expect(!committed)
    #expect(reloadCount == 0)
    #expect(catalog.barLibrary.revision == originalRevision)
    #expect(catalog.barLibrary.layouts.selected?.rules == originalRules)

    await catalog.waitForRefresh()
    #expect(catalog.trusted && !catalog.loading)
    let liveVisible = catalog.filtered("")
    let liveFrom = try #require(liveVisible.first { $0.bundle == "alpha" })
    let liveTo = try #require(liveVisible.first { $0.bundle == "beta" })
    #expect(!liveFrom.appOnly && !liveTo.appOnly)

    let freshMove = BarRowMove(row: liveFrom.id, revision: catalog.barLibrary.revision)
    let retried = try freshMove.apply(
      onto: liveTo.id, in: catalog,
      refreshAccess: {},
      reload: { section in
        reloadCount += 1
        let next = catalog.barLibrary.layouts.selected?.rules ?? BarRules()
        catalog.applyRules(next)
        catalog.refreshBar(
          apps: { runningApps() }, authorization: { .controls }, retryDelay: .zero
        ) { _ in liveIcons("重排后") }
        if next.hasRules { catalog.section = section }
      })

    #expect(retried)
    #expect(reloadCount == 1)
    await catalog.waitForRefresh()
    #expect(catalog.section == .ordinary)
    #expect(catalog.rules.position(of: "alpha")?.index == 1)
    #expect(catalog.rules.position(of: "beta")?.index == 0)
    #expect(catalog.filtered("").map(\.bundle) == ["beta", "alpha", "gamma"])
  }

  @MainActor @Test func reorderRejectsDivergentLibraryRulesAndUnselectedFullLibrary() async throws {
    let catalog = await preparedCatalog(access: .sandbox)
    let visible = catalog.filtered("")
    let from = try #require(visible.first { $0.bundle == "alpha" })
    let to = try #require(visible.first { $0.bundle == "gamma" })

    // Simulate a library profile switch that has not been reloaded into catalog.rules yet.
    let otherRules = BarRules(["arrOfNormalHidden": ["单独 >>> solo"]])
    catalog.barLibrary.change { _ = $0.add(name: "另一方案", rules: otherRules) }
    let divergentMove = BarRowMove(row: from.id, revision: catalog.barLibrary.revision)
    let divergentRevision = catalog.barLibrary.revision
    var reloads = 0

    let appliedDivergent = try divergentMove.apply(
      onto: to.id, in: catalog, refreshAccess: {}, reload: { _ in reloads += 1 })
    #expect(!appliedDivergent)
    #expect(reloads == 0)
    #expect(catalog.barLibrary.revision == divergentRevision)
    #expect(catalog.barLibrary.layouts.selected?.rules == otherRules)

    // Simulate 32 archived profiles with no selected profile while catalog.rules still holds rules.
    let fullUnselected = try fullUnselectedProfiles()
    catalog.barLibrary = BarLibrary(layouts: fullUnselected)
    let fullMove = BarRowMove(row: from.id, revision: catalog.barLibrary.revision)
    let fullRevision = catalog.barLibrary.revision

    let appliedFull = try fullMove.apply(
      onto: to.id, in: catalog, refreshAccess: {}, reload: { _ in reloads += 1 })
    #expect(!appliedFull)
    #expect(reloads == 0)
    #expect(catalog.barLibrary.revision == fullRevision)
    #expect(catalog.barLibrary.layouts.profiles.count == BarLibrary.maxLayouts)
    #expect(catalog.barLibrary.layouts.selected == nil)
    #expect(catalog.rules == sampleRules)
  }

  @MainActor @Test func reorderRejectsWhileCollectionPlanIsOpen() async throws {
    // Collection requires a live, unassigned icon. A saved app-only rule is ineligible.
    let catalog = await preparedCatalog(rules: sampleRules.removing(bundle: "delta"),
      access: .controls, icons: liveIcons("collection"))
    let plan = try #require(BarCollectPlan(catalog))
    #expect(plan.rows.map(\.bundle) == ["delta"])
    catalog.collectionPlan = plan

    let visible = catalog.filtered("")
    let from = try #require(visible.first { $0.bundle == "alpha" })
    let to = try #require(visible.first { $0.bundle == "gamma" })
    let move = BarRowMove(row: from.id, revision: catalog.barLibrary.revision)
    let revision = catalog.barLibrary.revision
    var reloads = 0

    let moved = try move.apply(
      onto: to.id, in: catalog, refreshAccess: {}, reload: { _ in reloads += 1 })
    #expect(!moved)
    #expect(reloads == 0)
    #expect(catalog.barLibrary.revision == revision)
    #expect(catalog.collectionPlan?.id == plan.id)
    #expect(try plan.apply(to: catalog, running: { _ in true }))
    #expect(catalog.barLibrary.layouts.selected?.rules.section("delta") == .ordinary)
  }

  @MainActor @Test func reorderThrowPreservesRulesAndAllowsSubsequentValidMove() async throws {
    // 512 bundles x 2 linked icons fill all 1024 arrOfAlwaysDisplay slots, leaving one implicit
    // ordinary bundle whose materialization exceeds the 1024-entry plist limit.
    let display = (0..<512).flatMap { index in
      ["主 >>> app.\(index)", "副 >>> app.\(index)"]
    }
    let ordinary = ["主 >>> app.0", "主 >>> app.1", "隐式 >>> app.overflow"]
    let crowded = BarRules([
      "arrOfAlwaysDisplay": display,
      "arrOfNormalHidden": ordinary,
    ])
    let catalog = await preparedCatalog(rules: crowded, access: .sandbox)
    catalog.refreshBar(apps: {
      ["app.0", "app.1", "app.overflow"].enumerated().map { offset, bundle in
        Target(pid: pid_t(700 + offset), name: bundle, detail: "", appOnly: true, bundle: bundle)
      }
    }, authorization: { .sandbox }, retryDelay: .zero) { _ in [] }
    await catalog.waitForRefresh()
    let visible = catalog.filtered("")
    let overflow = try #require(visible.first { $0.bundle == "app.overflow" })
    let first = try #require(visible.first { $0.bundle == "app.0" })
    let second = try #require(visible.first { $0.bundle == "app.1" })
    let revision = catalog.barLibrary.revision
    var reloads = 0

    let failingMove = BarRowMove(row: overflow.id, revision: revision)
    #expect(throws: (any Error).self) {
      _ = try failingMove.apply(
        onto: first.id, in: catalog, refreshAccess: {}, reload: { _ in reloads += 1 })
    }
    #expect(reloads == 0)
    #expect(catalog.barLibrary.revision == revision)
    #expect(catalog.barLibrary.layouts.selected?.rules == crowded)

    // A valid move within the already-materialized slots still succeeds cleanly afterward.
    let validMove = BarRowMove(row: second.id, revision: catalog.barLibrary.revision)
    let moved = try validMove.apply(
      onto: first.id, in: catalog, refreshAccess: {}, reload: { _ in reloads += 1 })
    #expect(moved)
    #expect(reloads == 1)
    #expect(catalog.barLibrary.layouts.selected?.rules.position(of: "app.1")?.index == 0)
    #expect(catalog.barLibrary.layouts.selected?.rules.position(of: "app.0")?.index == 1)
  }

  @MainActor @Test func collectPlanRefusesFullUnselectedLibraryAndCommitsWhenSelected() async throws {
    let catalog = Catalog()
    catalog.installLayouts(try fullUnselectedProfiles())
    catalog.refreshBar(apps: { runningApps() }, authorization: { .controls }, retryDelay: .zero) {
      _ in liveIcons("collection")
    }
    await catalog.waitForRefresh()

    #expect(catalog.barLibrary.layouts.profiles.count == BarLibrary.maxLayouts)
    #expect(catalog.barLibrary.layouts.selected == nil)
    #expect(BarCollectPlan(catalog) == nil)

    // Once one of the 32 profiles is selected, in-place collection stays within the 32-profile limit.
    let chosen = try #require(catalog.barLibrary.layouts.profiles.first)
    catalog.barLibrary.change { _ = $0.select(chosen.id) }
    catalog.applyRules(chosen.rules)
    catalog.refreshBar(apps: { runningApps() }, authorization: { .controls }, retryDelay: .zero) {
      _ in liveIcons("collection")
    }
    await catalog.waitForRefresh()

    let plan = try #require(BarCollectPlan(catalog))
    catalog.collectionPlan = plan
    #expect(try plan.apply(to: catalog, running: { _ in true }))
    #expect(catalog.barLibrary.layouts.profiles.count == BarLibrary.maxLayouts)
    #expect(catalog.barLibrary.layouts.selected?.id == chosen.id)
    #expect(catalog.barLibrary.layouts.selected?.rules.section("alpha") == .ordinary)
  }

  private func fullUnselectedProfiles() throws -> BarProfiles {
    let rows: [[String: Any]] = (1...BarLibrary.maxLayouts).map { index in
      ["id": UUID().uuidString, "name": "方案 \(index)", "rules": Data()]
    }
    let root: [String: Any] = ["version": 1, "profiles": rows, "selected": ""]
    let data = try PropertyListSerialization.data(
      fromPropertyList: root, format: .binary, options: 0)
    return try BarProfiles.restore(data)
  }
}
