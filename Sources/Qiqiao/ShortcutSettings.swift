import SwiftUI

struct ShortcutSettings: View {
  let model: Model
  let back: () -> Void
  private let initialFocus: ShortcutRowID?
  @Environment(\.clayQuiet) private var quiet
  @State private var failure = ""
  @State private var action: QuickAction
  @State private var expanded: QuickAction?
  @State private var query = ""
  @State private var filter: ShortcutFilter = .all
  @FocusState private var searchFocused: Bool
  init(model: Model, focus: ShortcutRowID? = nil, back: @escaping () -> Void) {
    self.model = model
    self.back = back
    self.initialFocus = focus
    switch focus {
    case .action(let item):
      _action = State(initialValue: item)
      _expanded = State(initialValue: item)
    case .module(let module):
      _action = State(initialValue: module.primaryAction)
    default:
      _action = State(initialValue: model.shortcut.firstConflict ?? .pasteList)
    }
  }
  @State private var chord = QuickAction.panel.suggestion

  private var enabledCount: Int {
    let manager = model.shortcut
    return manager.bindings.count + manager.activeBindingCount + (manager.cycling ? 1 : 0)
  }

  private var conflictCount: Int {
    let manager = model.shortcut
    return manager.conflicts.count + (manager.cycleConflict ? 1 : 0) + manager.bindingConflicts.count
  }

  private var hasAnyIssue: Bool {
    let manager = model.shortcut
    return conflictCount > 0 || manager.cycleRulesDamaged || manager.bindingsDamaged
  }

  private var normalizedQuery: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    Group {
      workspaceBody
    }
    .onChange(of: chord) { _, _ in failure = "" }
    .onChange(of: action, initial: true) { _, new in
      failure = ""
      chord = model.shortcut.bindings[new] ?? model.shortcut.conflicts[new] ?? new.suggestion
    }
    .onChange(of: conflictCount) { _, count in
      if count == 0 && filter == .conflicts { filter = .all }
    }
  }

  private func selectAndOpen(_ target: QuickAction) {
    action = target
    chord = model.shortcut.bindings[target] ?? model.shortcut.conflicts[target] ?? target.suggestion
    failure = ""
    expanded = target
  }

  private func toggleRow(_ target: QuickAction) {
    let change = {
      if expanded == target {
        expanded = nil
        failure = ""
      } else {
        selectAndOpen(target)
      }
    }
    if quiet { change() } else { withAnimation(.easeOut(duration: 0.16), change) }
  }

  private func applyBinding(for target: QuickAction, collapseOnSuccess: Bool) {
    let manager = model.shortcut
    let restored = manager.conflicts[target] == chord
    failure = manager.bind(target, chord) ?? ""
    if failure.isEmpty {
      model.say((restored ? "已恢复 " : "已设置 ") + chord.label)
      if collapseOnSuccess {
        let collapse = { expanded = nil }
        if quiet { collapse() } else { withAnimation(.easeOut(duration: 0.16), collapse) }
      }
    } else if let old = manager.bindings[target] {
      failure += "，仍使用 " + old.label
    }
  }

  private func removeBinding(for target: QuickAction, collapse: Bool) {
    failure = ""
    model.shortcut.remove(target)
    model.say("已移除")
    if collapse {
      let close = { expanded = nil }
      if quiet { close() } else { withAnimation(.easeOut(duration: 0.16), close) }
    }
  }

  private func retryConflicts() {
    let manager = model.shortcut
    let before = conflictCount
    let pending = manager.conflicts[action]
    manager.retry()
    failure = ""
    if let pending, manager.bindings[action] == pending { chord = pending }
    if let next = manager.firstConflict {
      action = next
      if let saved = manager.conflicts[next] { chord = saved }
      expanded = next
    } else {
      if let current = expanded, manager.conflicts[current] == nil {
        expanded = nil
      }
      if !manager.hasCycleConflict {
        model.say("快捷键已恢复")
      } else if conflictCount < before {
        model.say("已恢复 \(before - conflictCount) 项，窗口切换仍有冲突")
      }
    }
  }

  // MARK: - Workspace Layout (B+ Studio)

  private var workspaceBody: some View {
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: 12) {
        workspaceToolbar(proxy: proxy)
        WorkspacePage {
          if hasAnyIssue {
            conflictBanner(proxy: proxy)
          }
          let groups = filteredGroups
          if groups.isEmpty {
            emptyState
          } else {
            ForEach(groups, id: \.group) { section in
              WorkspaceGroup(section.group.title) {
                VStack(alignment: .leading, spacing: 0) {
                  ForEach(section.actions, id: \.self) { item in
                    if item != section.actions.first { Divider().padding(.vertical, 2) }
                    shortcutRow(item).id(ShortcutRowID.action(item))
                  }
                  if section.includeCycleTab {
                    if !section.actions.isEmpty { Divider().padding(.vertical, 2) }
                    cycleTabRow.id(ShortcutRowID.cycleTab)
                  }
                  if section.includeCycleGroups {
                    if !section.actions.isEmpty || section.includeCycleTab {
                      Divider().padding(.vertical, 2)
                    }
                    cycleGroupsRow.id(ShortcutRowID.cycleGroups)
                  }
                }
              }.id(section.group)
            }
            Text("按键同时唤起两个工具时，请在其中一个工具里更换快捷键。")
              .font(.system(size: 12))
              .foregroundStyle(Color.studioDetail)
              .padding(.horizontal, 4)
              .padding(.top, 2)
          }
        }
      }
      .buttonStyle(.bordered)
      .toggleStyle(.switch)
      .onAppear {
        guard let target = initialFocus else { return }
        if case .module(let module) = target {
          if let group = ShortcutGroup.allCases.first(where: { $0.module == module }) {
            proxy.scrollTo(group, anchor: .top)
          }
        } else {
          proxy.scrollTo(target, anchor: .center)
        }
      }
    }
  }

  private func workspaceToolbar(proxy: ScrollViewProxy) -> some View {
    HStack(spacing: 10) {
      Button(action: back) {
        Label("返回", systemImage: "chevron.left")
      }
      .keyboardShortcut(.cancelAction)
      .fixedSize()
      ShortcutSearchField(query: $query, focused: $searchFocused) {
        let matches = filteredGroups.flatMap(\.actions)
        if matches.count == 1, let only = matches.first {
          selectAndOpen(only)
          scheduleScroll(.action(only), proxy: proxy)
        }
      }
      .frame(minWidth: 150, maxWidth: 260)
      Picker("筛选快捷键", selection: $filter) {
        Text("全部").tag(ShortcutFilter.all)
        Text("已启用").tag(ShortcutFilter.enabled)
        if conflictCount > 0 {
          Text("冲突 \(conflictCount)").tag(ShortcutFilter.conflicts)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
      Spacer(minLength: 4)
      Text("已启用 \(enabledCount) 项")
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Color.studioDetail)
        .monospacedDigit()
        .fixedSize()
    }
    .padding(.horizontal, 4)
  }

  private func conflictBanner(proxy: ScrollViewProxy) -> some View {
    let manager = model.shortcut
    let actionConflicts = QuickAction.menuOrder.filter { manager.conflicts[$0] != nil }
    let letterConflicts = manager.bindingConflicts.sorted()
    let title: String = {
      if conflictCount > 0 { return "有 \(conflictCount) 项快捷键冲突未启用" }
      if manager.bindingsDamaged { return "额外切换组合读取异常" }
      return "窗口切换例外规则需要修复"
    }()
    let subtitle: String = {
      if conflictCount > 0 {
        return "释放其他应用或系统占用的按键后可重试，或直接点选下方冲突项更换组合。"
      }
      if manager.bindingsDamaged {
        return "已保留原设置，可前往下方「窗口切换」重置无法读取的额外组合。"
      }
      return "窗口切换已暂停，请前往「窗口切换 → 切换例外」修复规则。"
    }()
    return VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
          .font(.system(size: 15))
          .padding(.top, 1)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(title).font(.system(size: 13, weight: .semibold))
          Text(subtitle)
            .font(.system(size: 12))
            .foregroundStyle(Color.studioDetail)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        if conflictCount > 0 {
          Button("重试冲突项", action: retryConflicts)
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fixedSize()
        }
      }
      if !actionConflicts.isEmpty || manager.cycleConflict || !letterConflicts.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(actionConflicts, id: \.self) { item in
              let label = manager.conflicts[item]?.label ?? ""
              Button {
                jumpToAction(item, proxy: proxy)
              } label: {
                HStack(spacing: 5) {
                  Text(item.purpose)
                  Text(label).fontWeight(.semibold)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.studioPanel, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.75))
              }
              .buttonStyle(.plain)
              .accessibilityLabel("定位到冲突项 \(item.title) \(label)")
            }
            if manager.cycleConflict {
              Button {
                jumpToRow(.cycleTab, proxy: proxy)
              } label: {
                HStack(spacing: 5) {
                  Text("切换窗口")
                  Text("⌥ Tab").fontWeight(.semibold)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.studioPanel, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.75))
              }
              .buttonStyle(.plain)
              .accessibilityLabel("定位到冲突项 ⌥ Tab 循环切换窗口")
            }
            ForEach(letterConflicts, id: \.self) { letter in
              Button {
                jumpToRow(.cycleGroups, proxy: proxy)
              } label: {
                HStack(spacing: 5) {
                  Text("切换组合")
                  Text("⌥" + letter).fontWeight(.semibold)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.studioPanel, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.75))
              }
              .buttonStyle(.plain)
              .accessibilityLabel("定位到冲突项 ⌥\(letter) 切换组合")
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 15)
    .padding(.vertical, 12)
    .background {
      let card = RoundedRectangle(cornerRadius: 12, style: .continuous)
      card.fill(Color.orange.opacity(0.09))
        .overlay(card.strokeBorder(Color.orange.opacity(0.36), lineWidth: 0.75))
    }
  }

  private func scheduleScroll(_ id: ShortcutRowID, proxy: ScrollViewProxy) {
    Task { @MainActor in
      await Task.yield()
      let scroll = { proxy.scrollTo(id, anchor: .center) }
      if quiet { scroll() } else { withAnimation(.easeOut(duration: 0.2), scroll) }
    }
  }

  private func jumpToAction(_ target: QuickAction, proxy: ScrollViewProxy) {
    if !normalizedQuery.isEmpty { query = "" }
    if filter == .enabled { filter = .all }
    selectAndOpen(target)
    scheduleScroll(.action(target), proxy: proxy)
  }

  private func jumpToRow(_ id: ShortcutRowID, proxy: ScrollViewProxy) {
    if !normalizedQuery.isEmpty { query = "" }
    if filter == .enabled { filter = .all }
    scheduleScroll(id, proxy: proxy)
  }

  private func shortcutRow(_ item: QuickAction) -> some View {
    let manager = model.shortcut
    let binding = manager.bindings[item]
    let conflict = manager.conflicts[item]
    let isExpanded = expanded == item
    let keycapState: ShortcutKeycap.State = {
      if let conflict { return .conflict(conflict.label) }
      if let binding { return .bound(binding.label) }
      return .unbound
    }()
    let accessibilityValue: String = {
      if let conflict { return "冲突，\(conflict.label) 未启用" }
      if let binding { return "已启用，\(binding.label)" }
      return "未设置"
    }()
    let subtitle = isExpanded ? nil : conflict.map { "\($0.label) 冲突未启用 · 点按更换或重试" }
    return VStack(alignment: .leading, spacing: 0) {
      ShortcutRowHeader(
        title: item.purpose,
        subtitle: subtitle,
        subtitleWarning: conflict != nil,
        keycapState: keycapState,
        expanded: isExpanded,
        accessibilityLabel: "\(item.purpose)，\(accessibilityValue)"
      ) {
        toggleRow(item)
      }
      if isExpanded {
        inlineEditor(for: item)
          .padding(.top, 8)
          .padding(.bottom, 6)
      }
    }
  }

  private func inlineEditor(for item: QuickAction) -> some View {
    let manager = model.shortcut
    let binding = manager.bindings[item]
    let pending = manager.conflicts[item]
    let retryingPending = pending != nil && chord == pending
    return VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 8) {
        Picker("修饰键", selection: $chord.modifier) {
          ForEach(Chord.modifiers, id: \.self) { key in
            Text(key).tag(key)
          }
        }
        .labelsHidden()
        .frame(width: 92)
        .accessibilityLabel("修饰键")

        Text("+")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(Color.studioDetail)
          .accessibilityHidden(true)

        Picker("字母", selection: $chord.letter) {
          ForEach(Chord.letters, id: \.self) { key in
            Text(key).tag(key)
          }
        }
        .labelsHidden()
        .frame(width: 68)
        .accessibilityLabel("字母")

        Spacer(minLength: 8)

        if item == .paste {
          Button("⇧⌘V") { chord = .pasteMigration }
            .fixedSize()
            .disabled(chord == .pasteMigration)
            .panelHint("设为 ⇧⌘V（剪贴板常用迁移键）")
          Button("建议 \(item.suggestion.label)") { chord = item.suggestion }
            .fixedSize()
            .disabled(chord == item.suggestion)
            .panelHint("恢复建议组合 \(item.suggestion.label)")
        } else if chord != item.suggestion {
          Button("建议 \(item.suggestion.label)") { chord = item.suggestion }
            .fixedSize()
            .panelHint("恢复建议组合 \(item.suggestion.label)")
        }

        if binding != nil || pending != nil {
          Button("移除") {
            removeBinding(for: item, collapse: true)
          }
          .fixedSize()
        }

        Button(retryingPending ? "重试启用" : "应用") {
          applyBinding(for: item, collapseOnSuccess: true)
        }
        .buttonStyle(.borderedProminent)
        .fixedSize()
        .disabled(binding == chord)
      }

      if !failure.isEmpty {
        Label(failure, systemImage: "exclamationmark.triangle.fill")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(Color.clayWarning)
          .fixedSize(horizontal: false, vertical: true)
      } else if let pending {
        Label(
          "\(pending.label) 未启用。请更换组合后点「应用」，或释放占用后点「重试启用」。",
          systemImage: "exclamationmark.triangle.fill"
        )
        .font(.system(size: 12))
        .foregroundStyle(Color.clayWarning)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background {
      let tray = RoundedRectangle(cornerRadius: 9, style: .continuous)
      tray.fill(Color.primary.opacity(0.035))
        .overlay(tray.strokeBorder(Color.studioLine.opacity(0.75), lineWidth: 0.5))
    }
  }

  private var cycleTabRow: some View {
    let manager = model.shortcut
    let keycapState: ShortcutKeycap.State = {
      if manager.cycleConflict { return .conflict("⌥ Tab") }
      if manager.cycling { return .bound("⌥ Tab") }
      return .muted("⌥ Tab")
    }()
    return HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text("按住 ⌥，按 Tab 逐个切换窗口").font(.system(size: 13, weight: .medium))
        if manager.cycleRulesDamaged {
          Label("已暂停，请到「窗口切换 → 切换例外」修复规则", systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 12))
            .foregroundStyle(Color.clayWarning)
            .fixedSize(horizontal: false, vertical: true)
        } else if manager.cyclePaused {
          Text("在当前应用中已暂停，切换应用后自动恢复")
            .font(.system(size: 12))
            .foregroundStyle(Color.studioDetail)
            .fixedSize(horizontal: false, vertical: true)
        } else if manager.cycleConflict {
          HStack(spacing: 8) {
            Label("注册失败，正反向均未启用", systemImage: "exclamationmark.triangle.fill")
              .font(.system(size: 12))
              .foregroundStyle(Color.clayWarning)
              .fixedSize(horizontal: false, vertical: true)
            Button("取消重试") { manager.setCycling(false) }
              .controlSize(.small)
              .fixedSize()
          }
        } else {
          Text("松开 ⌥ 确认 · 加 ⇧ 反向 · Esc 取消")
            .font(.system(size: 12))
            .foregroundStyle(Color.studioDetail)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 8)
      ShortcutKeycap(state: keycapState)
      Toggle(
        "⌥ Tab 循环切换",
        isOn: Binding(get: { manager.cycleRequested }, set: { manager.setCycling($0) })
      )
      .labelsHidden()
      .fixedSize()
    }
    .padding(.vertical, 6)
    .frame(minHeight: 38)
  }

  private var cycleGroupsRow: some View {
    CycleBindingMenu(manager: model.shortcut).padding(.vertical, 6)
  }

  private var emptyState: some View {
    VStack(spacing: 10) {
      Image(systemName: filter == .conflicts ? "checkmark.circle" : "magnifyingglass")
        .font(.system(size: 24))
        .foregroundStyle(Color.studioDetail)
        .accessibilityHidden(true)
      Text(filter == .conflicts ? "当前没有冲突快捷键" : "找不到匹配的快捷键")
        .font(.system(size: 14, weight: .semibold))
      Text(
        normalizedQuery.isEmpty
          ? "切换筛选条件即可查看全部快捷键。"
          : "试试搜索操作名称、模块名或按键（如 剪贴板、截图、⇧⌘V、V）。"
      )
      .font(.system(size: 12))
      .foregroundStyle(Color.studioDetail)
      .multilineTextAlignment(.center)
      Button("显示全部") {
        query = ""
        filter = .all
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 34)
    .padding(.horizontal, 20)
    .background {
      let surface = RoundedRectangle(cornerRadius: 12, style: .continuous)
      surface.fill(Color.studioPanel)
        .overlay(surface.strokeBorder(Color.studioLine, lineWidth: 0.5))
    }
  }

  private struct FilteredSection {
    let group: ShortcutGroup
    let actions: [QuickAction]
    let includeCycleTab: Bool
    let includeCycleGroups: Bool
  }

  private var filteredGroups: [FilteredSection] {
    let manager = model.shortcut
    let tokens = ShortcutSearchTerms(raw: normalizedQuery)
    return ShortcutGroup.allCases.compactMap { group in
      let matchedActions = group.actions.filter { item in
        matchesFilter(item, manager: manager)
          && matchesQuery(item, group: group, tokens: tokens, manager: manager)
      }
      let includeCycleTab = group == .windows && matchesCycleTab(tokens: tokens, manager: manager)
      let includeCycleGroups = group == .windows && matchesCycleGroups(tokens: tokens, manager: manager)
      guard !matchedActions.isEmpty || includeCycleTab || includeCycleGroups else { return nil }
      return FilteredSection(
        group: group,
        actions: matchedActions,
        includeCycleTab: includeCycleTab,
        includeCycleGroups: includeCycleGroups
      )
    }
  }

  private func matchesFilter(_ item: QuickAction, manager: Shortcut) -> Bool {
    switch filter {
    case .all: true
    case .enabled: manager.bindings[item] != nil
    case .conflicts: manager.conflicts[item] != nil
    }
  }

  private func matchesQuery(
    _ item: QuickAction, group: ShortcutGroup, tokens: ShortcutSearchTerms, manager: Shortcut
  ) -> Bool {
    guard !tokens.isEmpty else { return true }
    let binding = manager.bindings[item]
    let conflict = manager.conflicts[item]
    if let chord = tokens.chord { return chord == binding || chord == conflict }
    if tokens.cycle != nil { return false }
    var haystack = [item.purpose, item.title, group.title].joined(separator: " ")
    if let binding { haystack += " " + binding.label + " 已启用" }
    if let conflict { haystack += " " + conflict.label + " 冲突" }
    if binding == nil && conflict == nil { haystack += " 未设置 未启用" }
    return tokens.matches(haystack)
  }

  private func matchesCycleTab(tokens: ShortcutSearchTerms, manager: Shortcut) -> Bool {
    switch filter {
    case .all: break
    case .enabled: guard manager.cycling else { return false }
    case .conflicts: guard manager.cycleConflict else { return false }
    }
    guard !tokens.isEmpty else { return true }
    if let cycle = tokens.cycle { return cycle.letter == "TAB" }
    if tokens.chord != nil { return false }
    var haystack = "窗口切换 循环切换窗口 ⌥ Tab Option Tab"
    if manager.cycleConflict { haystack += " 冲突" }
    if manager.cycling { haystack += " 已启用" } else { haystack += " 未设置 未启用" }
    return tokens.matches(haystack)
  }

  private func matchesCycleGroups(tokens: ShortcutSearchTerms, manager: Shortcut) -> Bool {
    switch filter {
    case .all: break
    case .enabled: guard manager.activeBindingCount > 0 else { return false }
    case .conflicts: guard !manager.bindingConflicts.isEmpty || manager.bindingsDamaged else { return false }
    }
    guard !tokens.isEmpty else { return true }
    if let cycle = tokens.cycle {
      guard manager.cycleBindings.contains(where: { $0.letter == cycle.letter }) else { return false }
      let conflict = manager.bindingConflicts.contains(cycle.letter)
      return filter == .all || (filter == .conflicts ? conflict : !conflict)
    }
    if tokens.chord != nil { return false }
    let letters = manager.cycleBindings.map { "⌥" + $0.letter }.joined(separator: " ")
    var haystack = "窗口切换 额外切换组合 切换组合 ⌥ 字母 " + letters
    if !manager.bindingConflicts.isEmpty || manager.bindingsDamaged { haystack += " 冲突" }
    if manager.activeBindingCount > 0 { haystack += " 已启用" }
    return tokens.matches(haystack)
  }

}

private enum ShortcutFilter: Hashable, Sendable {
  case all, enabled, conflicts
}

enum ShortcutRowID: Hashable, Sendable {
  case module(Module)
  case action(QuickAction)
  case cycleTab
  case cycleGroups
}

enum ShortcutGroup: String, CaseIterable, Identifiable, Sendable {
  case bar, paste, capture, awake, shelf, mouse, windows, general
  var id: String { rawValue }
  var module: Module? {
    switch self {
    case .bar: .bar
    case .paste: .paste
    case .capture: .capture
    case .awake: .awake
    case .shelf: .shelf
    case .mouse: .mouse
    case .windows: .windows
    case .general: nil
    }
  }
  var title: String { module?.rawValue ?? "通用" }
  var actions: [QuickAction] {
    switch self {
    case .bar: [.bar, .findBar]
    case .paste: [.pasteList, .pasteStack, .advanceStack, .paste]
    case .capture: [.area, .shotWindow, .shotWindows, .shotScreen, .shotLong, .ocr, .shotQR, .color]
    case .awake: [.toggleAwake, .awake]
    case .shelf: [.shelf, .newShelf, .clipboardShelf]
    case .mouse: [.mouse]
    case .windows: [.windows]
    case .general: [.panel]
    }
  }
}

struct ShortcutSearchTerms {
  let parts: [String]
  init(raw: String) {
    let mapped = raw.folding(options: .widthInsensitive, locale: nil)
      .replacingOccurrences(of: "command", with: "⌘", options: .caseInsensitive)
      .replacingOccurrences(of: "cmd", with: "⌘", options: .caseInsensitive)
      .replacingOccurrences(of: "option", with: "⌥", options: .caseInsensitive)
      .replacingOccurrences(of: "opt", with: "⌥", options: .caseInsensitive)
      .replacingOccurrences(of: "alt", with: "⌥", options: .caseInsensitive)
      .replacingOccurrences(of: "shift", with: "⇧", options: .caseInsensitive)
      .replacingOccurrences(of: "control", with: "⌃", options: .caseInsensitive)
      .replacingOccurrences(of: "ctrl", with: "⌃", options: .caseInsensitive)
    parts = mapped.split(whereSeparator: { $0.isWhitespace || $0 == "+" }).map(String.init)
  }
  var isEmpty: Bool { parts.isEmpty }

  var keycap: String? {
    if let chord { return chord.label }
    guard let cycle else { return nil }
    return (cycle.reverse ? "⇧⌥" : "⌥") + (cycle.letter == "TAB" ? " Tab" : cycle.letter)
  }

  // Accept modifier names in either order, but never match just a letter
  // or a subset of the keys of a longer shortcut.
  var chord: Chord? {
    let joined = parts.joined().uppercased()
    guard let last = joined.last, Chord.letters.contains(String(last)) else { return nil }
    let prefix = joined.dropLast()
    guard let modifier = Chord.modifiers.first(where: {
      $0.count == prefix.count && Set($0) == Set(prefix)
    }) else { return nil }
    return Chord(modifier: modifier, letter: String(last))
  }

  /// Window cycling reserves the reverse direction as well as the forward key.
  var cycle: (letter: String, reverse: Bool)? {
    let value = parts.joined().uppercased()
    let modifiers = value.prefix { $0 == "⌥" || $0 == "⇧" }
    guard ["⌥", "⇧⌥", "⌥⇧"].contains(String(modifiers)) else { return nil }
    let letter = String(value.dropFirst(modifiers.count))
    guard letter == "TAB" || Chord.letters.contains(letter) else { return nil }
    return (letter, modifiers.count == 2)
  }

  func matches(_ haystack: String) -> Bool {
    parts.allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
  }
}

private struct ShortcutSearchField: View {
  @Binding var query: String
  var focused: FocusState<Bool>.Binding
  let submit: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 12))
        .foregroundStyle(Color.studioDetail)
        .accessibilityHidden(true)
      TextField("搜索操作或键位…", text: $query)
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .focused(focused)
        .onSubmit(submit)
      if !query.isEmpty {
        Button {
          query = ""
          focused.wrappedValue = true
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(Color.studioDetail)
        }
        .buttonStyle(.plain)
        .panelHint("清除搜索")
        .accessibilityLabel("清除搜索")
      }
    }
    .padding(.horizontal, 9)
    .frame(height: 28)
    .background {
      let field = RoundedRectangle(cornerRadius: 8, style: .continuous)
      field.fill(Color.studioPanel)
        .overlay(
          field.strokeBorder(
            focused.wrappedValue ? Color.studioAccent : Color.studioLine,
            lineWidth: focused.wrappedValue ? 1.5 : 0.75
          )
        )
    }
  }
}

private struct ShortcutRowHeader: View {
  let title: String
  let subtitle: String?
  let subtitleWarning: Bool
  let keycapState: ShortcutKeycap.State
  let expanded: Bool
  let accessibilityLabel: String
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.studioInk)
          if let subtitle {
            Text(subtitle)
              .font(.system(size: 12))
              .foregroundStyle(subtitleWarning ? Color.clayWarning : Color.studioDetail)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: 8)
        ShortcutKeycap(state: keycapState)
        Image(systemName: expanded ? "chevron.up" : "chevron.down")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(expanded ? Color.studioAccent : Color.studioDetail)
          .frame(width: 14)
          .accessibilityHidden(true)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .frame(minHeight: 36)
      .background {
        if expanded || hovering {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(expanded ? Color.studioAccent.opacity(0.07) : Color.primary.opacity(0.035))
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.horizontal, -8)
    .onHover { hovering = $0 }
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(expanded ? .isSelected : [])
  }
}

private struct ShortcutKeycap: View {
  enum State: Equatable {
    case bound(String)
    case conflict(String)
    case muted(String)
    case unbound
  }

  let state: State

  var body: some View {
    HStack(spacing: 4) {
      if case .conflict = state {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 10))
          .accessibilityHidden(true)
      }
      Text(label)
        .font(.system(size: 12, weight: isUnbound ? .regular : .medium))
        .tracking(isUnbound ? 0 : 0.6)
        .monospacedDigit()
    }
    .foregroundStyle(foreground)
    .padding(.horizontal, 9)
    .frame(minWidth: 76, minHeight: 25)
    .background {
      let badge = RoundedRectangle(cornerRadius: 6, style: .continuous)
      badge.fill(background)
        .overlay(badge.strokeBorder(border, lineWidth: 0.6))
    }
  }

  private var isUnbound: Bool {
    if case .unbound = state { return true }
    return false
  }

  private var label: String {
    switch state {
    case .bound(let text), .conflict(let text), .muted(let text): text
    case .unbound: "未设置"
    }
  }

  private var foreground: Color {
    switch state {
    case .bound: Color.studioInk
    case .conflict: Color.clayWarning
    case .muted, .unbound: Color.studioDetail
    }
  }

  private var background: Color {
    switch state {
    case .bound: Color.primary.opacity(0.065)
    case .conflict: Color.orange.opacity(0.14)
    case .muted: Color.primary.opacity(0.035)
    case .unbound: Color.clear
    }
  }

  private var border: Color {
    switch state {
    case .bound: Color.studioLine.opacity(0.9)
    case .conflict: Color.orange.opacity(0.55)
    case .muted, .unbound: Color.studioLine.opacity(0.6)
    }
  }

}
