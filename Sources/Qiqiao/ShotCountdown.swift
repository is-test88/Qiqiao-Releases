import SwiftUI

@MainActor enum ShotCountdown {
  enum Action { case capture, cancel }

  static func wait(seconds: Int, on screen: NSScreen?) async throws {
    try Task.checkCancellation()
    guard [3, 5, 10].contains(seconds) else { return }
    guard let target = screen ?? NSScreen.main ?? NSScreen.screens.first else {
      throw ShotError.changed
    }
    let frame = target.visibleFrame
    let panel = CountdownPanel(
      contentRect: CGRect(x: floor(frame.midX - 146), y: frame.maxY - 76, width: 292, height: 56),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .popUpMenu
    panel.hasShadow = true
    panel.animationBehavior = .none
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isExcludedFromWindowsMenu = true
    panel.acceptsMouseMovedEvents = true
    let state = State(seconds)
    panel.contentView = CountdownHost(rootView: CountdownView(state: state))
    defer {
      panel.contentView = nil
      panel.close()
    }
    try await run(
      seconds: seconds,
      show: { remaining, choose in
        state.remaining = remaining
        state.choose = choose
        if !panel.isVisible { panel.orderFrontRegardless() }
      },
      hide: {
        state.choose = nil
        panel.orderOut(nil)
      }, sleep: { try await Task.sleep(for: $0) })
  }

  static func run(
    seconds: Int, show: (Int, @escaping @MainActor (Action) -> Void) -> Void,
    hide: () -> Void, sleep: @escaping @MainActor (Duration) async throws -> Void
  ) async throws {
    try Task.checkCancellation()
    guard [3, 5, 10].contains(seconds) else { return }
    do {
      defer { hide() }
      for remaining in (1...seconds).reversed() {
        try Task.checkCancellation()
        let tick = Task { try await sleep(.seconds(1)) }
        // A click belongs to one tick. Ignore a late second click and let
        // external cancellation win, including during the hide grace period.
        var choice: Action?
        show(remaining) { action in
          guard choice == nil else { return }
          choice = action
          tick.cancel()
        }
        do {
          try await withTaskCancellationHandler {
            try await tick.value
          } onCancel: {
            tick.cancel()
          }
        } catch is CancellationError where choice == .capture {
          // Only the pending one-second wait was skipped.
        }
        try Task.checkCancellation()
        if choice == .capture { break }
        guard !tick.isCancelled else { throw CancellationError() }
      }
    }
    try Task.checkCancellation()
    try await sleep(.milliseconds(100))
    try Task.checkCancellation()
  }

  @MainActor @Observable final class State {
    let total: Int
    var remaining: Int
    var choose: (@MainActor (Action) -> Void)?
    init(_ remaining: Int) { self.remaining = remaining; total = remaining }
  }

  private final class CountdownPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }

  private final class CountdownHost: NSHostingView<CountdownView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }

  struct CountdownView: View {
    let state: State
    var body: some View { panelContent.panelHintLayer() }

    @ViewBuilder private var panelContent: some View {
      HStack(spacing: 8) {
        ZStack {
          Circle().stroke(Color.shadowClay.opacity(0.14), lineWidth: 2.5)
          Circle().trim(from: 0, to: CGFloat(state.remaining) / CGFloat(max(1, state.total)))
            .stroke(Color.studioAccent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(-90))
          Image(systemName: "camera.fill").font(.system(size: 10)).foregroundStyle(Color.studioAccent)
        }.frame(width: 24, height: 24).accessibilityHidden(true)
        Text("\(state.remaining) 秒后截图")
          .font(.system(size: 14, weight: .semibold, design: .rounded))
          .monospacedDigit().foregroundStyle(Color.ink)
        Spacer(minLength: 0)
        Button("现在截") { state.choose?(.capture) }.buttonStyle(ClayButton(primary: true))
          .accessibilityLabel("立即截图").panelHint("跳过这次等待，保留延时设置")
        Button("取消") { state.choose?(.cancel) }.buttonStyle(ClayButton())
          .accessibilityLabel("取消截图").panelHint("取消截图")
      }
      .padding(.horizontal, 14).frame(width: 292, height: 56)
      .background {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        shape.fill(LinearGradient(colors: [.claySurface, .cream], startPoint: .top, endPoint: .bottom))
          .overlay(shape.strokeBorder(Color.shadowClay.opacity(0.18)))
      }
    }
  }
}
