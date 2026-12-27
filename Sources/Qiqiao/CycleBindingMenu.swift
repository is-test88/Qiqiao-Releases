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
  @State private var failure: String?
  @State private var confirmingReset = false

  private var explanation: String {
    "添加即启用，关闭 ⌥ Tab 后仍可用。加 ⇧ 反向，松开 ⌥ 确认。所有组合共用「切换例外」中的暂停应用。"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if manager.bindingsDamaged {
        damagedControls
      } else {
        HStack {
          Text("按住 ⌥ 配合字母切换").font(WorkspaceType.row)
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
      if let failure {
        Text(failure).foregroundStyle(Color.clayWarning).fixedSize(horizontal: false, vertical: true)
      }
    }.onChange(of: failure) { _, text in
      if let text { AccessibilityNotification.Announcement(text).post() }
    }
  }

  private var damagedControls: some View {
    HStack(spacing: 10) {
      if confirmingReset {
        Text("清除全部 ⌥ 字母组合后无法撤销。⌥ Tab 和切换例外保持不变。")
          .fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button("取消", role: .cancel) { confirmingReset = false }.fixedSize()
        Button("清除额外组合", role: .destructive) {
          confirmingReset = false
          guard manager.bindingsDamaged else { return }
          manager.resetCycleBindings()
          failure = manager.bindingsDamaged ? "重置失败，请稍后重试。" : nil
        }.fixedSize()
      } else {
        Text("无法读取额外切换组合，已保留原设置").foregroundStyle(Color.clayWarning)
        Spacer()
        Button("重置组合…") { confirmingReset = true }.fixedSize()
      }
    }.buttonStyle(ClayButton())
  }

  private var addMenu: some View {
    let taken = Set(manager.cycleBindings.map(\.letter))
    return Menu {
      Text("选择字母会同时启用 ⌥ 和 ⇧⌥ 组合，占用原有输入。")
      Text("默认按最近使用的应用切换")
      Divider()
      ForEach(Chord.letters, id: \.self) { letter in
        let reason = taken.contains(letter) ? "已添加" : manager.occupiedCycleKey(letter)
        Button("⌥" + letter + (reason.map { "（" + $0 + "）" } ?? "")) {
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
    return Menu("⌥" + letter + "（" + (conflict ? "快捷键冲突" : mode) + "）") {
      Text("按 ⇧⌥\(letter) 反向切换")
      if conflict {
        Button("释放快捷键后重试") { manager.retry() }
      }
      Picker("切换对象", selection: setting(group, \.appsOnly)) {
        Text("仅应用").tag(true)
        Text("窗口优先").tag(false)
      }.pickerStyle(.inline)
      if !group.appsOnly && access != .controls {
        Text(access == .sandbox ? "此版本只能切换应用" : "未获辅助功能权限，当前按应用切换")
      }
      Divider()
      Picker("排序方式", selection: displayedOrder) {
        ForEach(CycleOrder.allCases, id: \.self) { order in
          if !group.appsOnly || order != .title {
            Text(order.label(applications: group.appsOnly)).tag(order)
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
