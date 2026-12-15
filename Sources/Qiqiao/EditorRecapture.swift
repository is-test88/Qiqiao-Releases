import AppKit

// Compare the exact task, even if a window is closed and reused before capture finishes.
@MainActor private final class RecaptureRequest {
  var task: Task<Void, Never>?
}

extension Model {
  func recapture(
    window: NSWindow, area: ShotArea?, options: ShotOptions,
    completion: @escaping @MainActor (Result<(CGImage, ShotArea), Error>) -> Void
  ) {
    guard editing === window else { return }
    guard !busy, shotTask == nil else {
      completion(.failure(CancellationError()))
      return
    }
    busy = true
    let request = RecaptureRequest()
    let task = Task { @MainActor [weak self, weak window] in
      defer {
        if let self, self.shotTask == request.task {
          self.shotTask = nil
          self.busy = false
        }
        request.task = nil
      }
      guard let self, let window, self.editing === window, self.shotTask == request.task else {
        return
      }
      let result: Result<(CGImage, ShotArea), Error>
      do {
        try Task.checkCancellation()
        guard !PreviewDisplays.pausedNow else { throw CancellationError() }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
          throw CocoaError(.fileReadNoPermission)
        }
        // Permission UI may have run a nested event loop. Never hide a replacement editor.
        try Task.checkCancellation()
        guard self.editing === window, self.shotTask == request.task else { return }
        window.orderOut(nil)
        guard case .image(let image, let selected, _, _, _) = try await Capture.take(
          .area, previous: area, options: options, reselect: true) else { throw ShotError.invalid }
        try Task.checkCancellation()
        guard let selected, selected.display.current else { throw ShotError.changed }
        result = .success((image, selected))
      } catch {
        result = .failure(error)
      }

      guard self.shotTask == request.task else { return }
      self.shotTask = nil
      self.busy = false
      guard self.editing === window else { return }
      // Esc cancels only the picker. Sleep, session or Space changes cancel the task itself.
      // Leave the editor available through the normal Show action without taking focus.
      guard !Task.isCancelled, !PreviewDisplays.pausedNow else {
        completion(.failure(CancellationError()))
        return
      }
      window.makeKeyAndOrderFront(nil)
      guard self.editing === window, self.shotTask == nil else { return }
      completion(result)
    }
    request.task = task
    shotTask = task
  }

  func cancelRecapture(window: NSWindow) {
    guard editing === window, let task = shotTask else { return }
    shotTask = nil
    busy = false
    task.cancel()
  }
}
