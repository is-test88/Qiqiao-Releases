import SwiftUI

/// Exactly one surface per session. Disposing the host on close releases the
/// decoded preview. File lifetimes and the chosen subset belong to ShotBatch.
@MainActor final class ShotBatchWindows: NSObject, NSWindowDelegate {
  // ScreenCaptureKit can report an ordered-out window for one more frame.
  // Only match our own PID, and keep the short history bounded.
  private(set) static var overlayIDs: [CGWindowID] = []
  private weak var owner: ShotBatch?
  private(set) var panel: Popup?
  private var reviewFrame: NSRect?
  private var focusGrace: Task<Void, Never>?

  func hideAll() {
    focusGrace?.cancel()
    focusGrace = nil
    guard let old = panel else { return }
    if old.styleMask.contains(.resizable) { reviewFrame = old.frame }
    panel = nil
    owner = nil
    old.delegate = nil
    old.dismissAction = nil
    old.workspaceCaptureKey = nil
    old.orderOut(nil)
    old.contentView = nil
    old.close()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if sender === panel, !sender.isSheet, sender.attachedSheet == nil { owner?.dismiss() }
    return false
  }

  private func make(_ batch: ShotBatch, size: CGSize, review: Bool) -> Popup {
    hideAll()
    let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    let bounds = screen?.visibleFrame ?? CGRect(origin: .zero, size: size)
    let panel = Popup(contentRect: CGRect(origin: .zero, size: size),
      styleMask: review ? [.titled, .closable, .resizable, .nonactivatingPanel] : [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.animationBehavior = .none
    panel.level = .floating
    panel.collectionBehavior = review ? [.moveToActiveSpace, .fullScreenAuxiliary]
      : [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isExcludedFromWindowsMenu = true
    panel.acceptsMouseMovedEvents = true
    panel.delegate = self
    if panel.windowNumber > 0 {
      Self.overlayIDs = Array(Self.overlayIDs.suffix(2)) + [CGWindowID(panel.windowNumber)]
    }
    self.panel = panel
    owner = batch
    if !review {
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.setFrameTopLeftPoint(NSPoint(x: bounds.maxX - size.width - 18, y: bounds.maxY - 16))
    } else {
      panel.title = "连续截图"
      panel.contentMinSize = CGSize(width: 670, height: 430)
      var frame = reviewFrame ?? panel.frame
      frame.size.width = min(bounds.width, frame.width)
      frame.size.height = min(bounds.height, frame.height)
      if reviewFrame == nil || !bounds.contains(frame) {
        frame.origin = CGPoint(x: bounds.midX - frame.width / 2, y: bounds.midY - frame.height / 2)
      }
      panel.setFrame(frame.integral, display: false)
    }
    return panel
  }

  func counter(_ batch: ShotBatch, afterCancel: Bool) {
    let panel = make(batch, size: CGSize(width: 170, height: 42), review: false)
    panel.contentView = ShotBatchHost(rootView: ShotBatchCounter(batch: batch))
    panel.dismissAction = { [weak batch] in batch?.showReview() }
    panel.orderFrontRegardless()
    if afterCancel {
      // Only the counter that follows a cancelled selection accepts a second
      // Esc. Never install a global Escape shortcut over another application's IME.
      panel.workspaceCaptureKey = { [weak batch] event in
        guard event.keyCode == 53, !event.isARepeat,
          event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        batch?.showReview()
        return true
      }
      panel.makeKeyAndOrderFront(nil)
      focusGrace = Task { @MainActor [weak panel] in
        do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
      }
    }
  }

  func recovery(_ batch: ShotBatch) {
    let panel = make(batch, size: CGSize(width: 380, height: 148), review: false)
    panel.contentView = ShotBatchHost(rootView: ShotBatchRecovery(batch: batch))
    panel.dismissAction = { [weak batch] in batch?.dismiss() }
    panel.orderFrontRegardless()
  }

  func review(_ batch: ShotBatch) {
    if let panel, panel.styleMask.contains(.resizable) {
      panel.makeKeyAndOrderFront(nil)
      return
    }
    let panel = make(batch, size: CGSize(width: 780, height: 510), review: true)
    panel.contentView = ShotBatchHost(rootView: ShotBatchPanel(batch: batch))
    panel.dismissAction = { [weak batch] in batch?.dismiss() }
    panel.orderFrontRegardless()
    panel.makeKeyAndOrderFront(nil)
  }
}

private final class ShotBatchHost<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct ShotBatchCounter: View {
  let batch: ShotBatch

  var body: some View {
    HStack(spacing: 9) {
      Button("已收 \(batch.count) 张", systemImage: "plus.viewfinder", action: batch.more)
        .monospacedDigit()
        .accessibilityLabel("已收 \(batch.count) 张，继续截图")
        .help(batch.model?.shortcut.activeLabel(for: .area).map { "继续截图 \($0)" } ?? "点击继续截图")
      Button("完成", action: batch.showReview).buttonStyle(PanelAction(primary: true))
        .help("查看本批截图")
    }
    .font(.system(size: 14)).buttonStyle(.plain)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial, in: Capsule())
  }
}

struct ShotBatchRecovery: View {
  let batch: ShotBatch
  @State private var discarding = false

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Label("已收 \(batch.count) 张", systemImage: "rectangle.stack").font(.headline)
        if batch.pending != nil { Text("本张未加入").foregroundStyle(.secondary) }
        Spacer()
        Button("收起", action: batch.dismiss)
      }
      Text(batch.message).font(.callout).lineLimit(2).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        if batch.pending != nil {
          Button("复制本张", action: batch.copyPending)
          Button("另存…", action: batch.savePending)
          Button("放弃本张…") { discarding = true }
        } else {
          if batch.issue == .permission {
            Button("屏幕录制设置…") { PermissionPane.screen.open() }
          } else {
            Button("单张截图", action: batch.fallback).help("可直接复制或另存")
          }
          if batch.hasWork { Button("查看本批", action: batch.showReview) }
        }
        Spacer(minLength: 0)
        if batch.issue != .tooLarge {
          Button(batch.issue == .changed ? "恢复到新暂存架" : "重试", action: batch.more)
            .buttonStyle(.borderedProminent)
        }
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    .disabled(batch.delivering)
    .alert("放弃未加入的这张截图？", isPresented: $discarding) {
      Button("放弃本张", role: .destructive) {
        batch.discardPending()
        batch.showReview()
      }
      Button("取消", role: .cancel) {}
    } message: { Text("已收下的截图会保留。") }
  }
}
