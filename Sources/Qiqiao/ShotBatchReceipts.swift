import AppKit
import Observation

/// The batch owns these grants and receipts. Hiding a panel releases only its
/// views, while a new selection (including a new revision at the same URL)
/// must never reuse a previous selection's exported paths.
@MainActor @Observable final class ShotBatchReceipts {
  private var selection: [ShelfImageInput] = []
  private(set) var latest: ShotBatchDelivery.Receipt?
  private(set) var saved: ShotBatchDelivery.Receipt?
  private(set) var retry: ShotBatchDelivery.PathFormat?

  func clear() {
    selection = []
    latest = nil
    saved = nil
    retry = nil
  }

  func synchronize(_ files: [ShelfImageInput]) {
    if selection == files, latest == nil || files.allSatisfy({ ShelfImageInput($0.url) == $0 }) {
      return
    }
    clear()
    selection = files
  }

  func record(_ receipt: ShotBatchDelivery.Receipt) {
    guard !selection.isEmpty, selection == receipt.selection else { return }
    latest = receipt
    if receipt.isOriginal {
      saved = receipt
      retry = nil
    }
  }

  func dismissRetry() { retry = nil }

  func copyPaths(
    _ format: ShotBatchDelivery.PathFormat, for files: [ShelfImageInput],
    to board: NSPasteboard, original: Int
  ) async throws -> ShotBatchDelivery.Receipt {
    guard let receipt = saved, selection == files else { throw ShotBatchDelivery.Failure.changedOutput }
    do {
      try await receipt.copyPaths(format, to: board, original: original) {
        // The path checks suspend. A late completion cannot publish paths for
        // a different selection or resurrect an already-discarded receipt.
        guard self.selection == files, self.saved?.url == receipt.url else { throw CancellationError() }
        for file in files { try file.verify() }
      }
      retry = nil
      return receipt
    } catch {
      guard selection == files, saved?.url == receipt.url else { throw error }
      if error is ShelfImages.Failure {
        clear()
      } else if error is ShotBatchDelivery.Failure {
        // A second clipboard write cannot repair a changed or unreadable file.
        if latest?.url == receipt.url { latest = nil }
        saved = nil
        retry = nil
      } else {
        retry = format
      }
      throw error
    }
  }
}
