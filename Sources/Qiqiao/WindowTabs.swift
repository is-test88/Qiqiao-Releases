import SwiftUI

struct WindowTab: Identifiable, Equatable, Sendable {
  let id: UUID
  let group: Int
  let index: Int
  let title: String
  let selected: Bool

  func matches(_ query: String) -> Bool {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return term.isEmpty || title.localizedStandardContains(term)
  }
}

// Only opaque IDs leave the Desktop actor. Never select by title or list position.
struct WindowTabIndex<Handle: Hashable> {
  struct Entry {
    let group: Handle
    let tab: Handle
    let title: String
    let selected: Bool
  }
  let window: UUID
  let rows: [WindowTab]
  private let entries: [UUID: Entry]

  private static func consistent(_ values: [Entry]) -> Bool {
    guard !values.isEmpty, values.count <= 256, Set(values.map(\.tab)).count == values.count else { return false }
    let groups = values.filter(\.selected).map(\.group)
    return Set(groups).count == groups.count
  }

  init?(window: UUID, values: [Entry]) {
    guard Self.consistent(values) else { return nil }
    var groups: [Handle: Int] = [:]
    var counts: [Handle: Int] = [:]
    var records: [UUID: Entry] = [:]
    var items: [WindowTab] = []
    for entry in values {
      let number = groups[entry.group] ?? (groups.count + 1)
      groups[entry.group] = number
      counts[entry.group, default: 0] += 1
      let index = counts[entry.group, default: 0]
      let id = UUID()
      records[id] = entry
      let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
      items.append(WindowTab(id: id, group: number, index: index,
        title: title.isEmpty ? "标签页 \(index)" : title, selected: entry.selected))
    }
    self.window = window
    rows = items
    entries = records
  }

  func resolve(_ id: UUID, window: UUID, current: [Entry]) -> Entry? {
    guard self.window == window, let expected = entries[id],
      Self.consistent(current),
      let live = current.first(where: { $0.tab == expected.tab }),
      live.group == expected.group, live.title == expected.title else { return nil }
    return live
  }
}

extension Desktop {
  private typealias Index = WindowTabIndex<AXUIElement>

  // Chrome exposes its tab strip as nested native groups with AXTabButton
  // children. Never descend into web areas, toolbars or arbitrary controls.
  private func chromeMembers(_ group: AXUIElement) -> [AXUIElement] {
    guard attribute(group, kAXRoleAttribute) as? String == kAXTabGroupRole,
      let children = attribute(group, kAXChildrenAttribute) as? [AXUIElement],
      children.count <= 256 else { return [] }
    return children
  }

  private func tabEntries(_ row: Target) -> [Index.Entry] {
    guard row.pid > 0, !AppEnvironment.sandboxed, AXIsProcessTrusted(), let window = activeWindow(row) else { return [] }
    let deadline = ContinuousClock.now + .seconds(2)
    func valid(_ element: AXUIElement) -> Bool {
      var pid: pid_t = 0
      return !Task.isCancelled && ContinuousClock.now < deadline
        && AXUIElementGetPid(element, &pid) == .success && pid == row.pid
        && AXUIElementSetMessagingTimeout(element, 0.08) == .success
    }
    // Inspect only the selected window and its immediate native tab groups.
    // Never walk web content or interpret generic buttons as tabs.
    func tabs(_ element: AXUIElement) -> [AXUIElement] {
      attribute(element, kAXTabsAttribute) as? [AXUIElement] ?? []
    }
    let direct = tabs(window)
    var groups: [(AXUIElement, [AXUIElement])] = []
    if !direct.isEmpty {
      groups.append((window, direct))
    } else {
      let children = attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
      guard children.count <= 128 else { return [] }
      for child in children {
        guard valid(child) else { return [] }
        if attribute(child, kAXRoleAttribute) as? String == kAXTabGroupRole {
          groups.append((child, tabs(child)))
        }
      }
    }
    let chrome = row.bundle == "com.google.Chrome" && groups.allSatisfy { $0.1.isEmpty }
    if chrome {
      groups.removeAll()
      var pending = [(window, 0)]
      var visited = Set<AXUIElement>()
      while let (parent, depth) = pending.popLast() {
        guard visited.insert(parent).inserted else { continue }
        guard visited.count <= 128, valid(parent) else { return [] }
        let children = attribute(parent, kAXChildrenAttribute) as? [AXUIElement] ?? []
        guard children.count <= 128, pending.count + children.count <= 256 else { return [] }
        for child in children {
          guard valid(child) else { return [] }
          switch attribute(child, kAXRoleAttribute) as? String {
          case kAXGroupRole where depth < 8:
            pending.append((child, depth + 1))
          case kAXTabGroupRole:
            guard groups.isEmpty, let owner = attribute(child, kAXWindowAttribute),
              CFEqual(owner, window) else { return [] }
            groups.append((child, chromeMembers(child)))
          default: break
          }
        }
      }
    }
    var result: [Index.Entry] = []
    for (group, members) in groups {
      guard members.count <= 256 - result.count else { return [] }
      for tab in members {
        guard valid(tab), !CFEqual(tab, window), !CFEqual(tab, group),
          let owner = attribute(tab, kAXWindowAttribute), CFEqual(owner, window),
          let role = attribute(tab, kAXRoleAttribute) as? String,
          role == kAXRadioButtonRole || role == kAXButtonRole else { return [] }
        if chrome {
          guard role == kAXRadioButtonRole,
            attribute(tab, kAXSubroleAttribute) as? String == "AXTabButton" else { return [] }
        }
        let title = attribute(tab, kAXTitleAttribute) as? String
          ?? attribute(tab, kAXDescriptionAttribute) as? String ?? ""
        guard title.utf8.count <= 4096,
          let selected = attribute(tab, kAXSelectedAttribute) as? Bool
            ?? (attribute(tab, kAXValueAttribute) as? Bool) else { return [] }
        result.append(.init(group: group, tab: tab, title: title, selected: selected))
      }
    }
    return Task.isCancelled || ContinuousClock.now > deadline ? [] : result
  }

  func loadTabs(_ row: Target, session: UUID) -> [WindowTab] {
    guard !Task.isCancelled else { return [] }
    let index = Index(window: row.id, values: tabEntries(row))
    tabIndex = index.map { (session, $0) }
    return index?.rows ?? []
  }

  func releaseTabs(_ session: UUID) {
    if tabIndex?.0 == session { tabIndex = nil }
  }

  func chooseTab(_ id: UUID, row: Target, session: UUID, input: WindowInput) async -> WindowChange {
    guard input.current, !AppEnvironment.sandboxed, let (token, index) = tabIndex, token == session,
      let entry = index.resolve(id, window: row.id, current: tabEntries(row)),
      !Task.isCancelled, activeWindow(row) != nil, AXIsProcessTrusted() else { return .stale }
    let result = await WindowChange.perform(initial: entry.selected, desired: true, request: {
      input.current && AXUIElementPerformAction(entry.tab, kAXPressAction as CFString) == .success
    }, read: {
      guard input.current, tabIndex?.0 == token, AXIsProcessTrusted(), let window = activeWindow(row),
        let owner = attribute(entry.tab, kAXWindowAttribute), CFEqual(window, owner) else { return nil }
      let tabs = attribute(entry.group, kAXTabsAttribute) as? [AXUIElement] ?? []
      guard tabs.contains(entry.tab) || (row.bundle == "com.google.Chrome" && tabs.isEmpty
        && chromeMembers(entry.group).contains(entry.tab)) else { return nil }
      return attribute(entry.tab, kAXSelectedAttribute) as? Bool
        ?? (attribute(entry.tab, kAXValueAttribute) as? Bool)
    })
    // The old tab can remain selected during an animation. Check the whole
    // group once after confirmation, without re-enumerating on every poll.
    if result == .confirmed {
      guard input.current, tabIndex?.0 == token,
        index.resolve(id, window: row.id, current: tabEntries(row))?.selected == true
      else { return .stale }
    }
    return result
  }
}

@MainActor @Observable final class WindowTabs {
  private(set) var target: Target?
  private(set) var rows: [WindowTab] = []
  private(set) var busy = false
  private(set) var failure: String?
  private var session = UUID()
  private var task: Task<Void, Never>?
  private var release: (() -> Void)?

  func clear() {
    task?.cancel()
    task = nil
    release?()
    release = nil
    session = UUID()
    target = nil
    failure = nil
    rows = []
    busy = false
  }

  func show(_ row: Target, desktop: Desktop) {
    clear()
    guard !row.appOnly else { return }
    target = row
    busy = true
    let token = session
    release = { Task { await desktop.releaseTabs(token) } }
    task = Task { [weak self] in
      let result = await desktop.loadTabs(row, session: token)
      guard let self, !Task.isCancelled, self.session == token else { return }
      self.rows = result
      self.busy = false
    }
  }

  #if PREVIEW_FIXTURES
  func sample(_ row: Target, longTitle: Bool = false) {
    clear()
    target = row
    rows = ["项目概览", "设计讨论", "发布清单", "验收记录", "设计讨论", "下周计划"].enumerated().map { i, title in
      WindowTab(id: UUID(), group: i / 3 + 1, index: i % 3 + 1, title: longTitle && i < 2 ? row.detail + " · 第 " + String(i + 1) + " 版" : title,
        selected: i % 3 == 0)
    }
  }
  #endif

  func choose(_ item: WindowTab, model: Model) {
    let catalog = model.catalog
    guard !busy, let row = target, rows.contains(item), catalog.tabs === self,
      catalog.rows.contains(where: { $0.id == row.id }), catalog.trusted, !catalog.isBar else { return }
    let token = session
    let input = WindowInput()
    let revision = CyclePointer.revision
    busy = true
    task = Task { [weak self] in
      guard let self, !Task.isCancelled, self.session == token else { return }
      let outcome = await catalog.desktop.chooseTab(item.id, row: row, session: token, input: input)
      guard !Task.isCancelled, self.session == token else { return }
      self.task = nil
      self.busy = false
      guard revision == CyclePointer.revision, input.permitsContinuation(after: outcome) else {
        self.release?()
        self.release = nil
        if revision != CyclePointer.revision || !input.current {
          self.failure = "操作已中断，请刷新标签页"
        } else {
          switch outcome {
          case .denied: self.failure = "应用未接受切换，请返回窗口手动选择"
          case .timedOut: self.failure = "请刷新列表，查看当前标签页"
          default: self.failure = "标签页或访问权限已变化，请刷新"
          }
        }
        self.rows = []
        return
      }
      self.clear()
      catalog.open(row, bar: false, model: model, windowInput: input)
    }
  }
}

struct WindowTabPage: View {
  let model: Model
  let row: Target
  @State private var query = ""
  @State private var expanded = false

  private func tabButton(_ item: WindowTab, tabs: WindowTabs) -> some View {
    Button {
      tabs.choose(item, model: model)
    } label: {
      HStack(spacing: 10) {
        Text(String(item.index)).foregroundStyle(Color.clayCaption)
          .frame(minWidth: 24)
        Text(item.title).lineLimit(1).truncationMode(.middle).help(item.title)
        Spacer()
        Image(systemName: "checkmark").foregroundStyle(Color.studioAccent)
          .frame(width: 16).opacity(item.selected ? 1 : 0)
          .help("读取时选中，刷新可查看最新选择")
          .accessibilityHidden(true)
      }.frame(minHeight: 30).clayRow()
        .contentShape(Rectangle())
    }.buttonStyle(SoftPress(raised: false)).disabled(tabs.busy)
      .accessibilityLabel("第 \(item.group) 组，第 \(item.index) 页，\(item.title)")
      .accessibilityValue(item.selected ? "读取时选中" : "")
      .accessibilityHint("选择标签页并切换到此窗口")
  }

  var body: some View {
    let catalog = model.catalog
    let tabs = catalog.tabs
    let matches = tabs.rows.filter { $0.matches(query) }
    VStack(spacing: 8) {
      HStack {
        Button { tabs.clear() } label: { Label("返回列表", systemImage: "chevron.left") }.fixedSize()
        Text(row.name).foregroundStyle(Color.studioDetail).lineLimit(1).truncationMode(.middle).help(row.name)
        if !row.detail.isEmpty && row.detail != row.name {
          Text(row.detail).lineLimit(1).truncationMode(.middle).help(row.detail)
        }
        Spacer(minLength: 0)
        Button("刷新") { tabs.show(row, desktop: catalog.desktop) }.disabled(tabs.busy).fixedSize()
      }
      ClaySearch(hint: "查找标签页", query: $query)
      if tabs.busy && tabs.rows.isEmpty {
        TargetListPlaceholder(tabs: true)
      } else if matches.isEmpty {
        Spacer()
        Text(tabs.rows.isEmpty ? (tabs.failure ?? "无法读取此窗口的标签页") : "没有匹配的标签页")
          .foregroundStyle(Color.clayCaption)
        Spacer()
      } else {
        ClayScroll {
          LazyVStack(alignment: .leading, spacing: 6) {
            let visible = WindowResults.visible(matches, expanded: expanded, query: query)
            let groups = Dictionary(grouping: visible, by: \.group)
            ForEach(groups.keys.sorted(), id: \.self) { group in
              if tabs.rows.first?.group != tabs.rows.last?.group {
                Text("第 \(group) 组").font(.headline).padding(.leading, 8)
                  .padding(.top, 6).accessibilityAddTraits(.isHeader)
              }
              ForEach(groups[group] ?? []) { item in tabButton(item, tabs: tabs) }
            }
            if visible.count < matches.count {
              Button("显示更多") { expanded = true }.accessibilityLabel("显示全部标签页")
            }
          }
        }
      }
    }.padding(4)
      .task(id: row.id) {
        guard row.pid != getpid() else { return }
        while !Task.isCancelled {
          guard !AppEnvironment.sandboxed, AXIsProcessTrusted() else {
            tabs.clear()
            catalog.refresh(bar: false)
            return
          }
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
      }
  }
}
