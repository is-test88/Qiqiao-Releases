import ScreenCaptureKit
import SwiftUI

extension Desktop {
  // One inventory per visible page. Never capture minimized, ambiguous or stale windows.
  func cycleImages(_ rows: [Target], deliver: @MainActor @Sendable (UUID, CGImage) -> Void) async {
    guard !rows.isEmpty, !Task.isCancelled, !PreviewDisplays.pausedNow,
      CGPreflightScreenCaptureAccess(),
      let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    else { return }
    for row in rows.prefix(9) {
      guard !Task.isCancelled, CGPreflightScreenCaptureAccess() else { return }
      guard let key = identity(of: row), let size = key.previewSize else { continue }
      let windows = content.windows.filter {
        $0.isOnScreen && $0.windowLayer == 0 && $0.owningApplication?.processID == row.pid
          && $0.owningApplication?.bundleIdentifier == row.bundle
      }
      let candidates = windows.map { WindowIdentity(pid: row.pid, title: $0.title ?? "", frame: $0.frame) }
      guard let i = try? key.previewIndex(in: candidates, bundle: row.bundle)
      else { continue }
      let scale = min(1, 400 / size.width, 240 / size.height)
      let target = CGSize(width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
      guard let image = try? await WindowSurface.capture(windows[i], size: target),
        !Task.isCancelled, identity(of: row) == key, CGPreflightScreenCaptureAccess() else { continue }
      await deliver(row.id, image)
    }
  }

  func thumbnail(for row: Target) async throws -> CGImage {
    guard let identity = identity(of: row), let size = identity.detailSize else {
      throw PreviewError.changed
    }
    try Task.checkCancellation()
    guard CGPreflightScreenCaptureAccess() else { throw PreviewError.permission }
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: false)
    try Task.checkCancellation()
    let windows = content.windows.filter {
      $0.windowLayer == 0 && $0.owningApplication?.processID == row.pid
    }
    let candidates = windows.map {
      WindowIdentity(pid: row.pid, title: $0.title ?? "", frame: $0.frame)
    }
    let index = try identity.previewIndex(in: candidates, bundle: row.bundle)
    let window = windows[index]
    guard window.isOnScreen, window.owningApplication?.bundleIdentifier == row.bundle,
      self.identity(of: row) == identity
    else { throw PreviewError.changed }
    let image = try await WindowSurface.capture(window, size: size)
    try Task.checkCancellation()
    guard self.identity(of: row) == identity else { throw PreviewError.changed }
    guard CGPreflightScreenCaptureAccess() else { throw PreviewError.permission }
    return image
  }
}

@MainActor @Observable final class WindowPreview {
  private(set) var page = 0
  private(set) var target: Target?
  private(set) var image: CGImage?
  private(set) var failure: PreviewError?
  var message: String? { failure?.rawValue }
  private var task: Task<Void, Never>?
  func clear() {
    task?.cancel()
    task = nil
    page = 0
    target = nil
    image = nil
    failure = nil
  }
  func show(_ row: Target, page: Int = 0, load: @escaping @Sendable () async throws -> CGImage) {
    clear()
    guard row.canPreview(page: page) else { return }
    self.page = page
    target = row
    task = Task { [weak self] in
      do {
        try Task.checkCancellation()
        let result: CGImage
        do {
          result = try await load()
        } catch PreviewError.changed {
          // Re-query only the original handle after a transient inventory mismatch.
          try await Task.sleep(for: .milliseconds(160))
          result = try await load()
        }
        guard !Task.isCancelled else { return }
        self?.image = result
      } catch {
        guard !Task.isCancelled else { return }
        self?.failure = PreviewError.classify(error)
      }
    }
  }
}
struct PreviewOpenRequest {
  // Catalog.open validates the original row UUID and application launch date.
  // Changing the action must not manufacture a different row.
  let target: Target
  let application: Bool

  init(_ row: Target, failure: PreviewError?) {
    target = row
    application = row.appOnly || failure != nil
  }
}

struct WindowDetail: View {
  let model: Model
  let row: Target
  var body: some View {
    let preview = model.catalog.preview
    let destination = PreviewOpenRequest(row, failure: preview.failure)
    let needsSelection = preview.failure == .changed || preview.failure == .ambiguous
    VStack(spacing: 14) {
      HStack {
        Button { preview.clear() } label: { Label("返回列表", systemImage: "chevron.left") }
        Spacer()
        Text(row.name).font(.headline).lineLimit(1).truncationMode(.middle).help(row.name)
      }
      if preview.failure == nil {
        ZStack {
          if let image = preview.image {
            Image(decorative: image, scale: 2).resizable().scaledToFit().clipShape(
              RoundedRectangle(cornerRadius: 8)
            ).accessibilityLabel("窗口缩略图")
          } else {
            ProgressView().controlSize(.small).accessibilityLabel("正在获取缩略图")
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let failure = preview.failure {
        Label(failure.rawValue, systemImage: "macwindow")
          .foregroundStyle(Color.clayCaption).fixedSize(horizontal: false, vertical: true)
        if failure == .permission {
          Button("检查录屏设置") { PermissionPane.screen.open() }
        }
      }
      VStack(spacing: 10) {
        if row.appOnly {
          HStack {
            Button {
              model.catalog.previewWindow(row, page: preview.page - 1)
            } label: {
              Image(systemName: "chevron.left")
            }
            .disabled(preview.page == 0).accessibilityLabel("上一个窗口").panelHint("上一个窗口")
            Text("窗口 \(preview.page+1) / \(row.surfaces.count)").monospacedDigit()
            Button {
              model.catalog.previewWindow(row, page: preview.page + 1)
            } label: {
              Image(systemName: "chevron.right")
            }
            .disabled(preview.page + 1 >= row.surfaces.count).accessibilityLabel("下一个窗口").panelHint("下一个窗口")
          }
        } else {
          Text(row.detail).lineLimit(2).truncationMode(.middle).help(row.detail)
        }

        HStack {
          if let failure = preview.failure {
            if failure.canRetry {
              Button("重试") { model.catalog.previewWindow(row, page: preview.page) }
            } else {
              Button("刷新列表") { model.catalog.refresh(bar: false) }
                .buttonStyle(ClayButton(primary: needsSelection))
            }
          }
          Button(destination.application ? "打开应用" : "切换窗口") {
            model.catalog.open(destination.target, bar: false, model: model, application: destination.application)
          }.buttonStyle(ClayButton(primary: !needsSelection))
        }
      }
    }
    .padding(16)
    .frame(maxWidth: 760)
    .background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 16))
    .padding(.horizontal, 10)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .onMoveCommand { direction in
        guard row.appOnly else { return }
        if direction == .left && preview.page > 0 {
          model.catalog.previewWindow(row, page: preview.page - 1)
        }
        if direction == .right && preview.page + 1 < row.surfaces.count {
          model.catalog.previewWindow(row, page: preview.page + 1)
        }
      }
  }
}
