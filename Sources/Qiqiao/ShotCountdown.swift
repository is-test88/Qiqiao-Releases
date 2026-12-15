import SwiftUI

@MainActor enum ShotCountdown {
  static func wait(seconds: Int, on screen: NSScreen?) async throws {
    try Task.checkCancellation()
    guard [3, 5, 10].contains(seconds) else { return }
    guard let target = screen ?? NSScreen.main ?? NSScreen.screens.first else {
      throw ShotError.changed
    }
    let frame = target.visibleFrame
    let panel = CountdownPanel(
      contentRect: CGRect(x: floor(frame.midX - 104), y: frame.maxY - 76, width: 208, height: 56),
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
      show: { remaining, cancel in
        state.remaining = remaining
        state.cancel = cancel
        if !panel.isVisible { panel.orderFrontRegardless() }
      },
      hide: {
        state.cancel = nil
        panel.orderOut(nil)
      }, sleep: { try await Task.sleep(for: $0) })
  }

  static func run(
    seconds: Int, show: (Int, @escaping @MainActor () -> Void) -> Void,
    hide: () -> Void, sleep: @escaping @MainActor (Duration) async throws -> Void
  ) async throws {
    try Task.checkCancellation()
    guard [3, 5, 10].contains(seconds) else { return }
    do {
      defer { hide() }
      for remaining in (1...seconds).reversed() {
        try Task.checkCancellation()
        let tick = Task { try await sleep(.seconds(1)) }
        show(remaining) { tick.cancel() }
        try await withTaskCancellationHandler {
          try await tick.value
        } onCancel: {
          tick.cancel()
        }
        guard !tick.isCancelled else { throw CancellationError() }
      }
    }
    try Task.checkCancellation()
    try await sleep(.milliseconds(100))
    try Task.checkCancellation()
  }

  @MainActor @Observable fileprivate final class State {
    var remaining: Int
    var cancel: (@MainActor () -> Void)?
    init(_ remaining: Int) { self.remaining = remaining }
  }

  private final class CountdownPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }

  private final class CountdownHost: NSHostingView<CountdownView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }

  private struct CountdownView: View {
    let state: State
    var body: some View { panelContent.panelHintLayer() }

    @ViewBuilder private var panelContent: some View {
      HStack(spacing: 8) {
        Image(systemName: "timer").font(.system(size: 19, weight: .semibold))
          .foregroundStyle(Color.honey).accessibilityHidden(true)
        Text("\(state.remaining) 秒后截图")
          .font(.system(size: 14, weight: .semibold, design: .rounded))
          .monospacedDigit().foregroundStyle(Color.ink)
        Spacer(minLength: 0)
        Button("取消") { state.cancel?() }.buttonStyle(ClayButton())
          .accessibilityLabel("取消截图").panelHint("取消截图")
      }
      .padding(.horizontal, 14).frame(width: 208, height: 56)
      .background {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        shape.fill(LinearGradient(colors: [.claySurface, .cream], startPoint: .top, endPoint: .bottom))
          .overlay(shape.strokeBorder(Color.shadowClay.opacity(0.18)))
      }
    }
  }
}
