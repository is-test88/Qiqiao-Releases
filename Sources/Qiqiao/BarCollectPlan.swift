import Foundation

struct BarCollectPlan {
  let id = UUID()
  let rows: [Target]
  let iconCount: Int
  let saved: Bool
  private let storageMode: BarRetention.Mode
  private let revision: UUID
  private let rowIDs: [UUID]
  private let section: BarSection
  private let access: DesktopAccess

  @MainActor init?(_ catalog: Catalog) {
    guard catalog.isBar, !catalog.loading, !catalog.barStorage.blocksList,
      !catalog.barStorage.busy,
      catalog.barLibrary.canEditSelection,
      catalog.barLibrary.layouts.selected?.rules ?? BarRules() == catalog.rules
    else { return nil }
    var seen = Set<String>()
    let candidates = catalog.listedBarRows.filter {
      $0.systemSymbol == nil && $0.pid > 0 && !$0.bundle.isEmpty && !$0.appOnly && !catalog.rules.contains($0.bundle)
    }
    guard !candidates.isEmpty else { return nil }
    rows = candidates.filter { seen.insert($0.bundle.lowercased()).inserted }
    iconCount = candidates.count { !$0.appOnly }
    storageMode = catalog.barStorage.mode
    saved = storageMode == .automatic
    revision = catalog.barLibrary.revision
    rowIDs = candidates.map(\.id)
    section = catalog.section
    access = catalog.access
  }

  @MainActor func apply(to catalog: Catalog, running: (Target) -> Bool) throws -> Bool {
    guard catalog.collectionPlan?.id == id else { return false }
    catalog.collectionPlan = nil
    guard let current = BarCollectPlan(catalog),
      current.revision == revision, current.rowIDs == rowIDs,
      current.section == section, current.storageMode == storageMode,
      current.access == access,
      current.rows.map(\.bundle) == rows.map(\.bundle),
      current.rows.allSatisfy(running)
    else { return false }
    let updated = try catalog.rules.collecting(rows)
    return catalog.barLibrary.commit(updated, replacing: catalog.rules, revision: revision)
  }
}
