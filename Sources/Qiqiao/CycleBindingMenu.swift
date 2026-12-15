import SwiftUI

extension Shortcut {
  func occupiedCycleKey(_ letter: String) -> String? {
    let chord = Chord(modifier: "⌥", letter: letter)
    if let owner = QuickAction.allCases.first(where: { bindings[$0] == chord || conflicts[$0] == chord }) {
      return "已用于" + owner.title
    }
    if mouseConflict(chord) { return "已用于鼠标按键" }
    return nil
  }
}

struct CycleBindingMenu: View {
  let manager: Shortcut
  @Environment(\.studio) private var studio
  @State private var failure: String?
  @State private var confirmingReset = false

  private var explanation: String {
    "添加即启用，关闭 ⌥ Tab 后仍可用。加 ⇧ 反向，松开 ⌥ 确认。所有组合共用「切换例外」中的暂停应用。"
  }

  private var status: String {
    if manager.bindingsDamaged { return "无法读取额外组合，已保留原设置" }
    if manager.cycleRulesDamaged { return "已暂停，请先修复「切换例外」" }
    if manager.cyclePaused { return "当前应用中已暂停，所有组合共用暂停规则" }
    let conflicts = manager.bindingConflicts.sorted()
    if let first = conflicts.first {
      let keys = conflicts.count == 1 ? "⌥" + first : "⌥\(first) 等 \(conflicts.count) 组"
      return keys + " 冲突，正反向均未启用"
    }
    return "独立于 ⌥ Tab · 加 ⇧ 反向 · 共用暂停规则"
  }

  var body: some View {
    Group {
      if studio && !manager.bindingsDamaged {
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text("按住 ⌥ 配合字母切换").font(.system(size: 13, weight: .medium))
            Spacer()
            addMenu
          }
          if !manager.cycleBindings.isEmpty {
            let access = DesktopAccess.resolve(
              sandboxed: AppEnvironment.sandboxed, authorized: AXIsProcessTrusted())
            ForEach(manager.cycleBindings, id: \.letter) { group in
              HStack {
                choices(for: group, access: access).fixedSize()
                Spacer()
                if manager.bindingConflicts.contains(group.letter) {
                  Text(manager.occupiedCycleKey(group.letter) ?? "正反向均未启用")
                    .foregroundStyle(Color.clayWarning)
                } else {
                  Text(group.order.label(applications: group.appsOnly || access != .controls))
                    .foregroundStyle(Color.studioDetail)
                }
              }
            }
          }
        }
      } else {
        compactControls
      }
    }
    .alert(
      "切换组合",
      isPresented: Binding(
        get: { failure != nil }, set: { if !$0 { failure = nil } }
      )
    ) {
      Button("知道了", role: .cancel) {}
    } message: {
      Text(failure ?? "")
    }
  }

  private var compactControls: some View {
    HStack(spacing: 10) {
      if manager.bindingsDamaged {
        Label("切换组合", systemImage: "exclamationmark.triangle")
      } else {
        Menu {
          Text("每组独立启用，关闭 ⌥ Tab 后仍可用")
          Text("所有组合共用「切换例外」中的暂停应用")
          Divider()
          let access = DesktopAccess.resolve(
            sandboxed: AppEnvironment.sandboxed, authorized: AXIsProcessTrusted())
          ForEach(manager.cycleBindings, id: \.letter) { group in
            choices(for: group, access: access)
          }
        } label: {
          Label("切换组合 · \(manager.cycleBindings.count)", systemImage: "keyboard")
        }
        .clayMenu().fixedSize().disabled(manager.cycleBindings.isEmpty)
        .accessibilityHint("逐组修改切换对象、排序或移除组合")
      }
      Text(status).font(.caption).lineLimit(1).truncationMode(.tail)
        .foregroundStyle(
          manager.bindingsDamaged || !manager.bindingConflicts.isEmpty
            ? Color.clayDetail : Color.ink
        )
        .help(status + "。" + explanation)
      Spacer(minLength: 0)
      if manager.bindingsDamaged {
        Button("重置组合…") { confirmingReset = true }
      } else {
        addMenu
      }
    }
    .frame(height: 32)
    .buttonStyle(ClayButton())
    .confirmationDialog("重置无法读取的切换组合？", isPresented: $confirmingReset, titleVisibility: .visible) {
      Button("清除额外组合", role: .destructive) {
        guard manager.bindingsDamaged else { return }
        manager.resetCycleBindings()
        if manager.bindingsDamaged { failure = "重置失败，请稍后重试。" }
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("将清除全部 ⌥ 字母组合，无法撤销。⌥ Tab 和切换例外保持不变。")
    }
  }

  private var addMenu: some View {
    let taken = Set(manager.cycleBindings.map(\.letter))
    return Menu {
      Text("选字母即启用 · 默认按最近使用的应用切换")
      Text("会占用 ⌥ 字母输入和 ⇧⌥ 反向组合")
      Divider()
      ForEach(Chord.letters, id: \.self) { letter in
        let reason = taken.contains(letter) ? "已添加" : manager.occupiedCycleKey(letter)
        Button("⌥" + letter + (reason.map { " · " + $0 } ?? "")) {
          guard manager.occupiedCycleKey(letter) == nil else { return }
          let values = manager.cycleBindings
          guard !values.contains(where: { $0.letter == letter }) else { return }
          save(values + [CycleBinding(letter: letter, appsOnly: true, order: .recent)])
        }.disabled(reason != nil)
      }
    } label: {
      Label("添加组合", systemImage: "plus")
    }
    .clayMenu().fixedSize().disabled(taken.count == Chord.letters.count)
    .help(explanation).accessibilityHint(explanation)
  }

  private func choices(for group: CycleBinding, access: DesktopAccess) -> some View {
    let letter = group.letter
    let conflict = manager.bindingConflicts.contains(letter)
    let mode = group.appsOnly ? "仅应用" : "窗口优先"
    let order = setting(group, \.order)
    let displayedOrder = Binding<CycleOrder>(
      get: { group.appsOnly && group.order == .title ? .name : group.order },
      set: { order.wrappedValue = $0 })
    return Menu("⌥" + letter + " · " + mode + (conflict ? " · 冲突" : "")) {
      Text("⌥\(letter) 正向 · ⇧⌥\(letter) 反向")
      if conflict {
        Button("释放快捷键后重试") { manager.retry() }
      }
      Picker("切换对象", selection: setting(group, \.appsOnly)) {
        Text("仅应用").tag(true)
        Text("窗口优先").tag(false)
      }.pickerStyle(.inline)
      if !group.appsOnly && access != .controls {
        Text(access == .sandbox ? "沙盒版当前按应用切换" : "未获辅助功能权限，当前按应用切换")
        Text("当前排序 · " + group.order.label(applications: true))
      }
      Divider()
      Picker("排序", selection: displayedOrder) {
        ForEach(CycleOrder.allCases, id: \.self) { order in
          if !group.appsOnly || order != .title {
            Text(
              order.label(applications: group.appsOnly).replacingOccurrences(of: "（默认）", with: "")
            )
            .tag(order)
          }
        }
      }.pickerStyle(.inline)
      Divider()
      Button("移除 ⌥" + letter + " 和反向组合", role: .destructive) {
        save(manager.cycleBindings.filter { $0.letter != letter })
      }
    }
  }

  // Resolve by letter on every edit so a menu never writes through a stale array index.
  private func setting<Value>(_ group: CycleBinding, _ key: WritableKeyPath<CycleBinding, Value>)
    -> Binding<Value>
  {
    Binding(
      get: { group[keyPath: key] },
      set: { value in
        var values = manager.cycleBindings
        guard let index = values.firstIndex(where: { $0.letter == group.letter }) else { return }
        values[index][keyPath: key] = value
        save(values)
      })
  }

  private func save(_ values: [CycleBinding]) {
    guard !manager.bindingsDamaged else { return }
    failure = manager.updateCycleBindings(values)
  }
}
