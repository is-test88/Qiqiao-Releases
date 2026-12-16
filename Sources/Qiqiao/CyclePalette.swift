import SwiftUI

// Local to the switcher. Other panels keep their own appearance and system settings.
struct CyclePalette {
  let night: Bool
  let contrast: Bool
  let solid: Bool
  var followsSystem = false

  var ink: Color {
    if contrast { return night ? .white : .black }
    if followsSystem { return .primary }
    return night ? Color(red: 1, green: 0.96, blue: 0.91) : .ink
  }
  var secondary: Color {
    if contrast { return ink }
    if followsSystem { return .secondary }
    return night
      ? Color(red: 0.84, green: 0.83, blue: 0.88)
      : Color(red: 0.38, green: 0.25, blue: 0.18)
  }
  var accent: Color {
    if followsSystem { return .studioAccent }
    return night ? Color(red: 1, green: 0.75, blue: 0.44) : Color(red: 0.55, green: 0.23, blue: 0.025)
  }
  var selectedInk: Color {
    if followsSystem && !contrast { return .primary }
    return contrast ? .black : Color(red: 0.18, green: 0.095, blue: 0.035)
  }
  var recessed: Color {
    if followsSystem { return Color.primary.opacity(0.06) }
    return night ? Color(red: 0.09, green: 0.085, blue: 0.125) : Color(red: 1, green: 0.965, blue: 0.92)
  }
  var edge: Color { contrast ? ink : secondary.opacity(solid ? 1 : 0.28) }
  var shadow: Color { solid ? .clear : night ? .black.opacity(0.45) : .shadowClay.opacity(0.22) }

  var background: LinearGradient {
    if followsSystem {
      let fill = Color(nsColor: .windowBackgroundColor)
      return LinearGradient(colors: [fill, fill], startPoint: .top, endPoint: .bottom)
    }
    let colors: [Color] =
      night
      ? [Color(red: 0.205, green: 0.2, blue: 0.26), Color(red: 0.125, green: 0.12, blue: 0.16)]
      : [Color(red: 1, green: 0.975, blue: 0.93), .cream, Color(red: 1, green: 0.875, blue: 0.76)]
    return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
  }

  var selection: LinearGradient {
    if followsSystem && !contrast {
      let fill = Color.studioAccent.opacity(night ? 0.32 : 0.16)
      return LinearGradient(colors: [fill, fill], startPoint: .top, endPoint: .bottom)
    }
    let colors: [Color] =
      contrast
      ? [Color(red: 1, green: 0.91, blue: 0.65), Color(red: 1, green: 0.825, blue: 0.47)]
      : [Color(red: 1, green: 0.84, blue: 0.565), Color(red: 1, green: 0.64, blue: 0.285)]
    return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
  }
}

extension EnvironmentValues {
  @Entry var cyclePalette = CyclePalette(night: false, contrast: false, solid: false)
}

struct CycleView: View {
  let owner: WindowCycle
  @FocusState private var editing: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var solid

  private var palette: CyclePalette {
    let night: Bool =
      switch owner.appearance.theme {
      case .clay: false
      case .night: true
      case .system: scheme == .dark
      }
    return CyclePalette(night: night, contrast: contrast == .increased, solid: solid,
      followsSystem: owner.appearance.theme == .system)
  }

  private var emptyScope: String? {
    guard !owner.list.hasCandidates else { return nil }
    let appearance = owner.appearance
    var filters: [String] = []
    if appearance.desktopScope != .all { filters.append(appearance.desktopScope.label) }
    if !owner.applicationOnly && appearance.windowScope != .all {
      filters.append(appearance.windowScope.label)
    }
    guard !filters.isEmpty else { return nil }
    let target = owner.applicationOnly ? "应用" : "窗口"
    return "“" + filters.joined(separator: " · ") + "”下没有可切换的" + target
  }

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    let colors = palette
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    VStack(spacing: 6) {
      header(colors).frame(height: 24).padding(.horizontal, 8)
      if owner.list.rows.isEmpty {
        Spacer(minLength: 0)
        if owner.list.loading {
          ProgressView().controlSize(.small).accessibilityLabel("正在查找窗口")
        } else if let emptyScope {
          Text(emptyScope)
            .font(.callout).foregroundStyle(colors.secondary).lineLimit(2)
            .multilineTextAlignment(.center)
        } else {
          Text(owner.list.query.isEmpty ? "没有可切换的项目" : "没有匹配项，按退格键修改")
            .font(.callout).foregroundStyle(colors.secondary).lineLimit(1)
        }
      } else {
        CycleRows(owner: owner, layout: owner.layout, style: owner.appearance.style)
      }
      Spacer(minLength: 0)
    }
    .padding(16).frame(width: owner.layout.size.width, height: owner.layout.size.height)
    .foregroundStyle(colors.ink)
    .background {
      if colors.followsSystem && !colors.solid && !colors.contrast {
        Color.clear.menuBarGlass(radius: 24).allowsHitTesting(false)
      } else {
        shape.fill(colors.background)
          .overlay(shape.strokeBorder(colors.edge, lineWidth: colors.contrast ? 2 : 1))
      }
    }
    .environment(\.cyclePalette, colors)
    .environment(\.colorScheme, colors.night ? .dark : .light)
  }

  private func header(_ colors: CyclePalette) -> some View {
    HStack(spacing: 8) {
      if owner.list.searching {
        HStack(spacing: 5) {
          Image(systemName: "magnifyingglass").foregroundStyle(colors.accent)
          if owner.list.explicitSearch {
            TextField(owner.applicationOnly ? "输入名称或拼音" : "应用名、标题或拼音，空格组合",
              text: Binding(get: { owner.list.query }, set: owner.updateSearch))
              .textFieldStyle(.plain).focused($editing).foregroundStyle(colors.ink)
              .accessibilityLabel("搜索应用或窗口")
              .onAppear { editing = true }
            if !owner.list.query.isEmpty {
              Button { owner.updateSearch(""); editing = true } label: {
                Image(systemName: "xmark.circle.fill")
              }.buttonStyle(.plain).accessibilityLabel("清空搜索").panelHint("清空搜索")
            }
          } else {
            Text(owner.list.query).lineLimit(1).truncationMode(.head).foregroundStyle(colors.ink)
          }
          Spacer(minLength: 2)
          Text(String(owner.list.rows.count)).font(.caption.bold()).monospacedDigit()
            .foregroundStyle(colors.secondary)
        }.padding(.horizontal, 9).frame(height: 24)
          .background(colors.recessed, in: RoundedRectangle(cornerRadius: 10))
          .overlay(
            RoundedRectangle(cornerRadius: 10).strokeBorder(
              colors.accent, lineWidth: colors.contrast ? 2 : 1)
          )
          .accessibilityElement(children: .contain)
      } else {
        if owner.appearance.style == .icon, let item = owner.list.current {
          Text(item.appOnly || item.detail.isEmpty || item.name == item.detail ? item.name : item.name + " · " + item.detail)
            .bold().lineLimit(1).truncationMode(.middle).help(item.name + " · " + item.detail)
        } else {
          Text(owner.applicationOnly ? "应用切换" : "窗口切换").bold().lineLimit(1)
        }
        if !owner.list.rows.isEmpty {
            Text("\(owner.list.cursor + 1) / \(owner.list.rows.count)").font(.caption).monospacedDigit()
              .foregroundStyle(colors.secondary)
        }
        Spacer(minLength: 0)
        Button {
          owner.beginSearch()
        } label: {
          Label("搜索  /", systemImage: "magnifyingglass").labelStyle(.titleAndIcon).font(.caption.weight(.medium)).padding(.horizontal, 8).frame(height: 22)
            .foregroundStyle(colors.secondary)
            .background(colors.recessed, in: RoundedRectangle(cornerRadius: 8))

        }.buttonStyle(.plain).disabled(!owner.list.loading && !owner.list.hasCandidates).fixedSize()
          .panelHint("按 / 后松开 ⌥，输入名称或拼音，空格组合多个关键词。Home / End 跳至首尾，⌘⌫ 清空，回车确认")
          .accessibilityLabel("搜索应用或窗口")
      }
      if owner.list.searching, let reason = owner.searchLimit {
        Text(reason).font(.caption).foregroundStyle(colors.secondary).lineLimit(1).help(reason)
      } else if owner.layout.size.width >= 260 {
        Text(owner.list.current == nil && !owner.list.loading ? "Esc 取消" :
          owner.list.explicitSearch ? "↩ 确认" : "松开 ⌥ 确认")
          .font(.caption).foregroundStyle(colors.secondary).fixedSize().help(shortcuts)
          .accessibilityHint(shortcuts)
      }
    }
  }

  private var shortcuts: String {
    if owner.list.explicitSearch && owner.list.current != nil && owner.layout.size.width >= 505 {
      return owner.list.canJumpGroups ? "三指横滑选窗口 · 四指切组 · ↩ 确认" : "三指横滑选择 · ↩ 确认 · Esc 取消"
    }
    if owner.list.current == nil && !owner.list.loading { return "Esc 取消" }
    if owner.layout.size.width < 425 {
      return owner.list.explicitSearch ? "↩ 确认" : "松开 ⌥ 确认"
    }
    if owner.list.canJumpGroups {
      return "⇞ ⇟ 切组   ·   " + (owner.list.explicitSearch ? "↩ 确认" : "松开 ⌥ 确认") + "   ·   Esc 取消"
    }
    return owner.list.explicitSearch ? "↩ 确认   ·   Esc 取消" : "⇧ 反向   ·   松开 ⌥ 确认   ·   Esc 取消"
  }
}
