import SwiftUI
import os

// All readers, including background imports, must agree on expiry. Avoid a defaults
// lookup for each item when searching a 10,000-entry history.
struct HistoryLifetime: RawRepresentable, Equatable, Sendable {
  let rawValue: Int
  init?(rawValue: Int) {
    guard (0...365).contains(rawValue) else { return nil }
    self.rawValue = rawValue
  }
  static let month = Self(rawValue: 30)!
  static let unlimited = Self(rawValue: 0)!
  static let marks = [1, 7, 30, 90, 180, 270, 365]
  static let key = "history.days.v1"
  static let copyKey = "picker.onlyCopy.v1"
  private static let current = OSAllocatedUnfairLock(initialState: Self.month)
  static var active: Self { current.withLock { $0 } }
  static func load(_ defaults: UserDefaults) -> Self {
    guard let value = defaults.object(forKey: key) as? Int else { return .month }
    return Self(rawValue: value) ?? .month
  }
  @MainActor static func install(_ policy: Self) {
    current.withLock { $0 = policy }
  }
  var label: String { self == .unlimited ? "不限时" : "\(rawValue) 天" }
  func deadline(_ creation: Date) -> Date {
    self == .unlimited ? .distantFuture : creation.addingTimeInterval(Double(rawValue) * 86400)
  }
  func affected(_ clips: [Clip], now: Date) -> Int {
    clips.lazy.filter { !$0.pinned && deadline($0.created) <= now }.count
  }
}

enum ClipRecordingScope: String, CaseIterable, Equatable, Sendable {
  case skipMarked
  case allReadable

  static let key = "history.recordingScope.v1"
  static let confirmedKey = "history.recordingScopeConfirmed.v1"
  private static let current = OSAllocatedUnfairLock(initialState: Self.skipMarked)
  static var active: Self { current.withLock { $0 } }

  var title: String {
    switch self {
    case .skipMarked: "跳过应用标记为私密或临时的内容"
    case .allReadable: "记录所有可读取内容"
    }
  }

  var summary: String {
    switch self {
    case .skipMarked: "由来源应用标记为私密、密码或临时的内容不会进入历史、缩略图或索引。"
    case .allReadable: "记录系统允许读取的全部剪贴板内容，密码、验证码等也可能留在历史中。手动忽略的应用与暂停仍生效。"
    }
  }

  static func load(_ defaults: UserDefaults) -> Self {
    guard let raw = defaults.string(forKey: key), let value = Self(rawValue: raw) else {
      return .skipMarked
    }
    return value
  }

  // Upgrading users already have existing clipboard behavior/preferences and
  // retain `.skipMarked` without blocking; first-time users see a one-time choice.
  static func isConfirmed(_ defaults: UserDefaults) -> Bool {
    if defaults.bool(forKey: confirmedKey) || defaults.string(forKey: key) != nil {
      return true
    }
    return defaults.object(forKey: HistoryLifetime.key) != nil
      || defaults.object(forKey: "clipExcluded.v1") != nil
      || defaults.object(forKey: "history.paused.v1") != nil
  }

  @MainActor static func install(_ scope: Self) {
    current.withLock { $0 = scope }
  }
}

struct ClipboardBehavior: View {
  @Bindable var model: Model
  @AppStorage(HistoryLifetime.copyKey) private var copyOnly = false
  @State private var draft = HistoryLifetime.active
  @State private var saved = HistoryLifetime.active
  @State private var lastDays = HistoryLifetime.month.rawValue
  @State private var confirmation = false
  @State private var confirmingAllReadable = false
  let privacy: () -> Void

  private var blocked: Bool {
    !model.historyStorage.enabled || model.historyStorage.busy || model.historyStorage.locked || model.clipMigration.active
      || !model.historyStorage.error.isEmpty || model.clipEditor != nil
  }
  private func commit() {
    guard !blocked else { draft = saved; return }
    if saved != .unlimited { lastDays = saved.rawValue }
    UserDefaults.standard.set(draft.rawValue, forKey: HistoryLifetime.key)
    HistoryLifetime.install(draft)
    saved = draft
    model.expireHistory()
  }
  var body: some View {
    WorkspaceGroup("记录与保存", target: .retention) {
      StudioRow(model.recording ? "正在记录" : "记录已暂停",
        model.historyStorage.enabled ? "自动加密保存在这台 Mac 上" : "仅本次使用") {
        Button("忽略应用…", action: privacy)
        RecordingControl(model: model)
      }
      Divider()
      recordingScopeSection
      if !model.historyStorage.error.isEmpty || !model.historyStorage.enabled {
        if model.historyStorage.restoring {
          Text("正在载入历史…")
        } else {
          if model.historyStorage.error.isEmpty {
            Button("恢复自动保存") { model.historyStorage.enable(model) }
              .disabled(model.historyStorage.busy)
          } else {
            StorageRecovery(model: model, store: model.historyStorage)
          }
          if !model.historyStorage.error.isEmpty {
            Text(model.historyStorage.error).foregroundStyle(.orange)
          }
        }
      }
      Divider()
      if model.historyStorage.enabled {
        retention
      } else {
        Text("退出时清空记录，包括固定项。开启本机保存后可设置保留时间。")
          .font(.callout).foregroundStyle(Color.studioDetail)
      }
    }
    WorkspaceGroup("选中记录后", target: .behavior) {
      HStack(spacing: 10) {
        ForEach([false, true], id: \.self) { copy in
          let selected = copyOnly == copy
          Button {
            copyOnly = copy
          } label: {
            Label(
              copy ? "仅复制" : "粘贴到原应用",
              systemImage: copy ? "doc.on.clipboard" : "arrow.turn.down.left"
            )
            .fontWeight(.medium).frame(maxWidth: .infinity).frame(height: 36)
            .foregroundStyle(selected ? Color.studioAccent : Color.studioInk)
            .background {
              if selected {
                StudioGlass(surface: .selection)
              } else {
                RoundedRectangle(cornerRadius: 10).fill(Color.studioPanel)
              }
            }.contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
      .help(copyOnly ? "回到目标应用按 ⌘V 粘贴" : "没有可粘贴的窗口时，仅复制")
      Divider()
      StudioRow("粘贴文字时去掉格式") {
        Toggle("优先使用纯文本", isOn: $model.alwaysPlain).labelsHidden()
      }
    }
  }
  private var recordingScopeSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("记录范围").fontWeight(.medium)
        Spacer()
        if !model.recordingScopeConfirmed {
          Text("请先选择").font(.callout).foregroundStyle(Color.studioAccent)
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        ForEach(ClipRecordingScope.allCases, id: \.self) { option in
          let selected = model.recordingScope == option && (model.recordingScopeConfirmed || option == .skipMarked)
          Button {
            if option == .allReadable && model.recordingScope != .allReadable {
              confirmingAllReadable = true
            } else {
              model.setRecordingScope(option)
            }
          } label: {
            HStack(spacing: 8) {
              Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Color.studioAccent : Color.studioDetail)
              Text(option.title)
                .foregroundStyle(Color.studioInk)
              Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(
              RoundedRectangle(cornerRadius: 8)
                .fill(selected ? Color.studioAccent.opacity(0.08) : Color.studioPanel)
            )
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
      Text(model.recordingScope.summary)
        .font(.callout)
        .foregroundStyle(Color.studioDetail)
    }
    .alert("开启「记录所有可读取内容」？", isPresented: $confirmingAllReadable) {
      Button("取消", role: .cancel) {}
      Button("确认开启") { model.setRecordingScope(.allReadable) }
    } message: {
      Text("开启后，密码管理器、验证码工具等应用标记为私密或临时的内容也可能留在剪贴板历史中。手动忽略的应用、暂停记录、保留时间和清空仍会按你的设置执行。")
    }
  }

  private func finishAdjustment() {
    guard !blocked, draft != saved else { draft = saved; return }
    let now = Date.now
    if draft.deadline(now) < saved.deadline(now) { confirmation = true }
    else { commit() }
  }
  private var retention: some View {
    Group {
      VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(model.historyStorage.enabled ? "普通记录保留时间" : "自动清理普通记录").fontWeight(.medium)
        Spacer()
        Button {
          draft = draft == .unlimited ? HistoryLifetime(rawValue: lastDays) ?? .month : .unlimited
          finishAdjustment()
        } label: {
          Label("不限时", systemImage: draft == .unlimited ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(draft == .unlimited ? Color.studioAccent : Color.studioDetail)
        }.buttonStyle(.plain).disabled(blocked)
          .accessibilityAddTraits(draft == .unlimited ? .isSelected : [])
      }
      StudioScale(name: "历史保留时间", labels: HistoryLifetime.marks.map { "\($0) 天" },
        index: Binding(get: { draft.rawValue }, set: { if let value = HistoryLifetime(rawValue: $0) { draft = value } }),
        readout: true, marks: HistoryLifetime.marks, valueLabel: draft.label,
        onCommit: finishAdjustment).disabled(blocked)
      HStack {
        Text(model.historyStorage.enabled ? "固定记录不过期" : "退出时清空记录，包括固定项")
          .foregroundStyle(Color.studioDetail)
          .help("最多 1 万条或 64 MiB，空间不足时会提前清理较早的普通记录。")
      }
      if blocked { Text("请先完成历史编辑、存档或恢复。").foregroundStyle(Color.studioDetail) }
      if model.history.nearCapacity {
        Label("历史空间快满了，较早的普通记录可能提前清理。", systemImage: "exclamationmark.circle")
          .font(.callout).foregroundStyle(Color.studioAccent)
      }
      }
    }.alert("缩短保留时间至" + draft.label + "？", isPresented: $confirmation) {
      Button("取消", role: .cancel) { draft = saved }
      Button("确认缩短", role: .destructive) { commit() }
    } message: {
      Text("按复制时间计算，当前有 \(draft.affected(model.history.entries, now: .now)) 条普通记录将被移除。到期记录无法恢复，固定记录保留。")
    }
  }
}

struct RecordingControl: View {
  let model: Model
  @ViewBuilder var body: some View {
    if model.recording {
      Menu("暂停记录") {
        Button("暂停 5 分钟") { model.pauseRecording(minutes: 5) }
        Button("暂停 30 分钟") { model.pauseRecording(minutes: 30) }
        Divider()
        Button("暂停到手动恢复") { model.setRecording(false) }
      }.clayMenu().fixedSize().disabled(model.historyStorage.locked || model.historyStorage.restoring)
    } else {
      if let until = model.resumeTime {
        Text("暂停至 " + until.formatted(date: .omitted, time: .shortened))
          .font(.callout).foregroundStyle(Color.studioDetail)
      }
      Button("恢复记录") { model.setRecording(true) }
        .buttonStyle(PanelAction(primary: true))
        .disabled(model.historyStorage.locked || model.historyStorage.restoring)
    }
  }
}
