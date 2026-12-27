import SwiftUI

enum FeatureTarget: Hashable {
  case capture, saving, retention, behavior, groups, mode, collapse, scrolling
  case session, battery, launch, cycle, order, shelf, mouseOptions
}

struct FeatureVisit {
  let item: Feature
  let query: String
  let id = UUID()

  var target: FeatureTarget? { item.target }
}

extension Feature {
  var target: FeatureTarget? {
    switch id {
    case "shot.timing": .capture
    case "shot.save": .saving
    case "clip.keep", "clip.scope": .retention
    case "clip.behavior": .behavior
    case "bar.layout", "bar.save": .groups
    case "bar.mode": .mode
    case "bar.delay": .collapse
    case "mouse.axis", "mouse.tune": .scrolling
    case "mouse.compatibility", "mouse.extras": .mouseOptions
    case "awake.duration", "awake.screen", "awake.stop": .session
    case "awake.launch": .launch
    case "awake.ac": .battery
    case "windows.cycle": .cycle
    case "windows.order": .order
    case "shelf.float": .shelf
    default: nil
    }
  }

  var shortcutAction: QuickAction? {
    if case .quick(let action) = route { return action }
    if id == "awake.duration" { return .awake }
    if id == "mouse.axis" { return .mouse }
    return id == "clip.history" ? .paste : nil
  }

  /// Sensitive tasks open the original review flow. Selecting a result never confirms it.
  var needsReview: Bool {
    switch id {
    case "shelf.original", "shelf.trash", "shelf.cloud", "shelf.share", "clip.clear",
      "clip.client", "clip.export", "clip.import", "mouse.extras", "mouse.buttons",
      "bar.save", "windows.actions": true
    default: false
    }
  }

  var actionHint: String {
    if needsReview { return "打开操作入口，核对后再执行" }
    switch route {
    case .settings, .startup, .shortcuts, .privacy, .update, .wheelApps, .wheelDevices,
        .windowRules, .windowProfile, .shelfActions, .shelfWatch, .shelfHide,
        .shelfExclude, .shelfTrigger, .ignored, .shotFeedback: return "打开设置"
    case .pdf, .collage, .convert: return "使用已选图片，未选择时打开选图窗口"
    case .manage: return "进入工具查看操作方法"
    case .halfHour: return "立即开始或更新唤醒计时"
    default: return title
    }
  }

  var canReturn: Bool {
    switch route {
    case .quick, .shotBatch, .feedback, .folder, .importClipboard, .halfHour, .usage: false
    default: true
    }
  }

  @MainActor func guidance(_ model: Model) -> String {
    if let module, id == "module.\(module.symbol)" { return module.management }
    switch id {
    case "bar.delay" where model.divider.mode == .off:
      guard model.divider.canChooseInline else { return "当前版本使用浮条，再点七巧即可收起浮条" }
      return "请先在「左击七巧」选择在菜单栏展开，才能设置自动收起"
    case "awake.half" where model.power.active:
      return "将当前唤醒计时更新为 30 分钟，沿用屏幕设置"
    case "awake.stop" where !model.power.active:
      return "尚未开始唤醒，选择时长即可开始"
    case "awake.ac" where !model.power.batteryAvailable && !model.power.autoAC:
      return "未检测到电池，可先选择手动时长"
    case "windows.tabs", "windows.restore", "windows.actions", "windows.scope":
      if AppEnvironment.sandboxed { return "此版本只能切换应用。请在原应用中选择窗口或标签页" }
      if !AXIsProcessTrusted() { return "需辅助功能权限才能列出具体窗口。授权后请刷新" }
      return detail
    case "mouse.devices" where model.wheel.enabled:
      return "先恢复系统滚动，再编辑设备规则"
    case "mouse.buttons" where model.wheel.buttons.damaged:
      return "按键配置异常，请先检查已保存的规则"
    case "clip.keep" where !model.historyStorage.enabled:
      return "仅本次使用，退出时清空记录。开启本机保存后可设置保留时间"
    case "clip.export" where !model.hasHistoryToExport:
      return "没有可导出的记录，请先在历史中确认内容"
    case "shelf.cloud", "mouse.extras":
      #if QIQIAO_STORE
        return id == "shelf.cloud" ? "此版本请使用「操作」中的系统分享" : "此版本可在中键与侧键中配置快捷键"
      #else
        return detail
      #endif
    default: return detail
    }
  }
}

extension EnvironmentValues {
  @Entry var featureVisit: FeatureVisit? = nil
}

private struct FeatureAnchor: ViewModifier {
  let target: FeatureTarget
  @Environment(\.featureVisit) private var visit
  @AccessibilityFocusState private var reading: Bool
  @FocusState private var keyboard: Bool
  @State private var highlighted = false

  func body(content: Content) -> some View {
    content
      .overlay {
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(Color.studioAccent.opacity(highlighted ? 0.85 : 0), lineWidth: 2)
          .padding(-3).allowsHitTesting(false).accessibilityHidden(true)
      }
      .focusable(visit?.target == target)
      .focused($keyboard)
      .accessibilityFocused($reading)
      .id(target)
      .task(id: visit?.id) {
        highlighted = visit?.target == target
        guard highlighted else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        keyboard = true
        reading = true
        try? await Task.sleep(for: .seconds(2))
        if !Task.isCancelled { highlighted = false }
      }
  }
}

extension View {
  @ViewBuilder func featureTarget(_ target: FeatureTarget?) -> some View {
    if let target { modifier(FeatureAnchor(target: target)) }
    else { self }
  }
}
