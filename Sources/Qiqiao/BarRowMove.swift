import SwiftUI
import UniformTypeIdentifiers

// Process-local, ephemeral identities only. Never offer application names or paths.
struct BarRowMove: Codable, Transferable {
  let row: UUID
  let revision: UUID

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: UTType(exportedAs: "local.qiqiao.bar-row"))
      .visibility(.ownProcess)
  }

  func reordered(
    onto destination: UUID, revision current: UUID, visible: [Target], rules: BarRules,
    section: BarSection
  ) throws -> BarRules? {
    guard revision == current,
      let from = visible.first(where: { $0.id == row }),
      let to = visible.first(where: { $0.id == destination }),
      rules.section(from.bundle) == section, rules.section(to.bundle) == section,
      let start = rules.position(of: from.bundle), let end = rules.position(of: to.bundle),
      start.index != end.index
    else { return nil }
    return try rules.reordered(bundle: from.bundle, by: end.index - start.index)
  }

  @MainActor func apply(onto destination: UUID, in catalog: Catalog) throws -> Bool {
    try apply(
      onto: destination, in: catalog,
      refreshAccess: { catalog.refreshBarAccessIfNeeded() },
      reload: { catalog.reloadLayout(section: $0) })
  }

  @MainActor func apply(
    onto destination: UUID,
    in catalog: Catalog,
    refreshAccess: @MainActor () -> Void,
    reload: @MainActor (BarSection) -> Void
  ) throws -> Bool {
    guard catalog.isBar, !catalog.loading, !catalog.barStorage.blocksList,
      catalog.collectionPlan == nil
    else { return false }
    let initialAccess = catalog.access
    refreshAccess()
    guard catalog.isBar, !catalog.loading, !catalog.barStorage.blocksList,
      catalog.access == initialAccess, catalog.collectionPlan == nil,
      let selected = catalog.barLibrary.layouts.selected,
      selected.rules == catalog.rules
    else { return false }
    let section = catalog.section
    let beforeRevision = catalog.barLibrary.revision
    guard let rules = try reordered(
      onto: destination, revision: beforeRevision, visible: catalog.filtered(""),
      rules: catalog.rules, section: section),
      rules != catalog.rules
    else { return false }
    guard catalog.barLibrary.commit(rules, replacing: catalog.rules, revision: beforeRevision)
    else { return false }
    reload(section)
    return true
  }
}

struct BarRowDrop: ViewModifier {
  let model: Model
  let row: Target
  let enabled: Bool
  @State private var targeted = false

  func body(content: Content) -> some View {
    Group {
      if enabled {
        content
          .overlay {
            if targeted {
              RoundedRectangle(cornerRadius: 12).stroke(.orange, lineWidth: 2)
                .allowsHitTesting(false)
            }
          }
          .dropDestination(for: BarRowMove.self) { items, _ in
            targeted = false
            let catalog = model.catalog
            guard items.count == 1, let item = items.first, model.tab == .bar,
              !model.settings, model.query.isEmpty,
              !model.divider.editingPrivate, !model.wheel.showingEditor
            else { return false }
            do {
              guard item.row != row.id else { return false }
              guard try item.apply(onto: row.id, in: catalog) else {
                model.say("未调整顺序，请在最新列表中重新拖动")
                return false
              }
              model.say("已调整七巧列表，可在「分组」中撤销")
              return true
            } catch {
              model.say("无法调整顺序，已保留原方案")
              return false
            }
          } isTargeted: { targeted = $0 }
      } else {
        content
      }
    }
    .onChange(of: enabled) { _, active in
      if !active { targeted = false }
    }
  }
}
