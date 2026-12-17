import ImageIO
import SwiftUI
import UniformTypeIdentifiers

extension Model {
  func importImage(clipboard: Bool, file: URL? = nil, menuFailure: ((String) -> Void)? = nil) {
    func notify(_ message: String) {
      if let menuFailure { menuFailure(message) } else { say(message) }
    }
    guard !busy, !revealEditor() else { return }
    busy = true
    let request: CaptureImageImport
    do {
      if let file {
        request = CaptureImageImport(file: file)
      } else if clipboard {
        request = try CaptureImageImport(board: .general)
      } else {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.level = .floating
        guard picker.runModal() == .OK, let file = picker.url else {
          busy = false
          return
        }
        request = CaptureImageImport(file: file)
      }
    } catch {
      busy = false
      notify((error as? CaptureImageImport.Failure)?.rawValue ?? "无法读取剪贴板图片")
      return
    }

    Task {
      defer { busy = false }
      do {
        let result = try await request.load()
        guard editing == nil, menuFailure != nil || tab == .capture else { return }
        try request.checkCurrent()
        hide()
        edit(result.image)
        if let title = result.title { editing?.title = title }
      } catch is CancellationError {
        return
      } catch let failure as CaptureImageImport.Failure {
        notify(failure.rawValue)
      } catch { notify(CaptureImageImport.Failure.unreadable.rawValue) }
    }
  }
}
