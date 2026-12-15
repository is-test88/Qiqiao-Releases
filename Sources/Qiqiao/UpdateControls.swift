import SwiftUI

struct UpdateControls: View {
  let model: Model
  @Environment(\.colorScheme) private var colorScheme
  @AppStorage("update.starPromptDismissed.v1") private var starDismissed = false
  private static let publicPage = URL(string: "https://github.com/\(UpdateRepository.defaultSlug)")!

  private var updater: UpdateController { model.updater }

  private var preview: Bool {
    #if PREVIEW_FIXTURES
      CommandLine.arguments.contains("--snapshot") || CommandLine.arguments.contains("--fixtures")
    #else
      false
    #endif
  }

  private var versionText: String {
    "七巧 " + updater.currentVersion.displayText
  }

  private var statusSummary: String {
    switch updater.state {
    case .idle:
      if let checked = updater.lastCheckedAt {
        return "上次检查：" + checked.formatted(date: .abbreviated, time: .shortened)
      }
      return "正式版"
    case .checking:
      return "正在检查更新…"
    case .upToDate(let date):
      return "已是最新版本 · " + date.formatted(date: .omitted, time: .shortened) + " 检查"
    case .available(let candidate):
      return "发现新版本 \(candidate.displayVersion)"
        + (candidate.isPrerelease ? "（测试版）" : "")
    case .downloading(let candidate, let progress, let received, let total):
      let percent = Int((progress * 100).rounded())
      if total > 0 {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return "正在下载 \(candidate.displayVersion) · \(percent)%（\(fmt.string(fromByteCount: received)) / \(fmt.string(fromByteCount: total))）"
      }
      return "正在下载 \(candidate.displayVersion)…"
    case .verifying(let candidate):
      return "正在校验 \(candidate.displayVersion) 的完整性与代码签名…"
    case .readyToInstall(let staged):
      return "新版本 \(staged.candidate.displayVersion) 已下载"
    case .failed(let message):
      return message
    }
  }

  var showsSection: Bool {
    #if QIQIAO_STORE
      false
    #else
      updater.isSupported || preview
    #endif
  }

  var body: some View {
    if showsSection { workspaceSection }
  }

  private var workspaceSection: some View {
    WorkspaceGroup("软件更新", spacing: 6) {
      HStack(spacing: 18) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 10) {
            Text(versionText).font(WorkspaceType.row).fixedSize()
            #if !QIQIAO_STORE
              if !starDismissed { starLink }
            #endif
          }
          Text(statusSummary).font(WorkspaceType.detail).lineSpacing(2)
            .foregroundStyle(Color.studioDetail).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 4)
        primaryActionControl.fixedSize(horizontal: true, vertical: false)
      }.frame(minHeight: 32)

      if case .downloading(_, let progress, _, _) = updater.state {
        ProgressView(value: progress > 0 ? progress : nil)
          .progressViewStyle(.linear)
          .padding(.vertical, 2)
      } else if case .verifying = updater.state {
        ProgressView()
          .progressViewStyle(.linear)
          .padding(.vertical, 2)
      }

      if let candidate = detailCandidate {
        releaseDetailCard(candidate)
      }

      if case .readyToInstall(let staged) = updater.state, let note = staged.installNote {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(Color.honey)
            .accessibilityHidden(true)
          Text(note)
            .font(.system(size: 12))
            .foregroundStyle(Color.studioDetail)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
      }

      Divider()
      StudioRow("自动检查更新", "仅提醒，不会自动下载或安装") {
        Toggle("自动检查更新", isOn: Binding(
          get: { updater.automaticCheck },
          set: { if !preview { updater.automaticCheck = $0 } }
        )).labelsHidden()
      }
    }
    .toggleStyle(ClaySwitch(hideLabel: true))
  }

  private var starLink: some View {
    Button {
      if !preview { NSWorkspace.shared.open(Self.publicPage) }
    } label: {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 4) {
          Image(systemName: "star.fill").foregroundStyle(.orange)
          Text("送我一颗小星星").foregroundStyle(colorScheme == .dark ? Color.orange : Color.studioAction)
        }.fixedSize()
        Image(systemName: "star.fill").foregroundStyle(.orange)
      }
      .font(WorkspaceType.detail).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("前往 GitHub 给七巧点 Star")
    .panelHint("前往 GitHub 给七巧点 Star")
  }

  private var detailCandidate: UpdateCandidate? {
    switch updater.state {
    case .available(let c): c
    case .readyToInstall(let staged): staged.candidate
    default: nil
    }
  }

  @ViewBuilder private var primaryActionControl: some View {
    switch updater.state {
    case .idle, .upToDate, .failed:
      Button("检查更新") {
        if !preview { updater.checkForUpdates(userInitiated: true) }
      }
      .buttonStyle(ClayButton())
    case .checking:
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Button("取消") { updater.cancelActiveWork() }
      }
    case .available(let candidate):
      HStack(spacing: 8) {
        Button("跳过此版本") {
          if !preview { updater.skipCurrentVersion() }
        }
        if candidate.asset != nil {
          Button("下载更新") {
            if !preview { updater.downloadUpdate() }
          }
          .buttonStyle(ClayButton(primary: true))
        } else {
          Button("前往下载") {
            if !preview { NSWorkspace.shared.open(candidate.releaseURL) }
          }
          .buttonStyle(ClayButton(primary: true))
        }
      }
    case .downloading, .verifying:
      Button("取消") { updater.cancelActiveWork() }
    case .readyToInstall(let staged):
      HStack(spacing: 8) {
        if staged.installable {
          Button("立即安装并重启") {
            if !preview { updater.installAndRelaunch() }
          }
          .buttonStyle(ClayButton(primary: true))
        } else {
          Button("保存到下载") {
            if !preview { updater.revealStagedPackage() }
          }
          .buttonStyle(ClayButton(primary: true))
        }
      }
    }
  }

  private func releaseDetailCard(_ candidate: UpdateCandidate) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(candidate.title)
          .font(.system(size: 13, weight: .semibold))
        if candidate.isPrerelease {
          Text("测试版")
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.studioAccent.opacity(0.14), in: Capsule())
            .foregroundStyle(Color.studioAccent)
        }
        Spacer()
        if let date = candidate.publishedAt {
          Text(date.formatted(date: .abbreviated, time: .omitted))
            .font(.caption).foregroundStyle(Color.studioDetail)
        }
        Button("查看发布页") {
          if !preview { NSWorkspace.shared.open(candidate.releaseURL) }
        }
        .font(.caption)
      }
      if !candidate.notes.isEmpty {
        ScrollView {
          Text(candidate.notes)
            .font(.system(size: 12))
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .frame(maxHeight: 120)
      }
    }
    .padding(10)
    .background(Color.studioCanvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .strokeBorder(Color.studioLine.opacity(0.5), lineWidth: 0.5)
    )
    .padding(.vertical, 4)
  }
}
