#if !QIQIAO_STORE
  import SwiftUI
  import CryptoKit

  // User-selected, session-only executables. Never take commands from a document or the pasteboard.
  struct LocalTool: Sendable {
    let url: URL
    let digest: Data
    init(_ file: URL) throws {
      let path = file.resolvingSymlinksInPath()
      let info = try path.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      guard info.isRegularFile == true, let length = info.fileSize, length <= 128 << 20
      else { throw CocoaError(.fileReadTooLarge) }
      url = path
      digest = Data(SHA256.hash(data: try Data(contentsOf: path, options: .mappedIfSafe)))
    }

    @concurrent func run(_ arguments: [String], module: LocalTool? = nil) async throws -> Bool {
      guard try LocalTool(url).digest == digest else { throw CocoaError(.fileReadCorruptFile) }
      if let module, try LocalTool(module.url).digest != module.digest {
        throw CocoaError(.fileReadCorruptFile)
      }
      try Task.checkCancellation()
      let task = Process()
      task.executableURL = url
      task.arguments = (module.map { [$0.url.path] } ?? []) + arguments
      task.standardInput = FileHandle.nullDevice
      task.standardOutput = FileHandle.nullDevice
      task.standardError = FileHandle.nullDevice
      task.environment = [
        "HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
      ]
      try task.run()
      return await withTaskCancellationHandler {
        for _ in 0..<300 {
          if !task.isRunning { return task.terminationStatus == 0 }
          do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
        }
        if task.isRunning { task.terminate() }
        return false
      } onCancel: {
        if task.isRunning { task.terminate() }
      }
    }
  }

  @MainActor @Observable final class MouseTools {
    var script: (button: Int, file: LocalTool)?
    var note = ""
    private var job: Task<Void, Never>?
    var busy: Bool { job != nil }

    func execute(_ tool: LocalTool, arguments: [String] = [], module: LocalTool? = nil) {
      guard !busy else { return }
      note = "正在执行…"
      job = Task {
        defer { job = nil }
        do {
          let ok = try await tool.run(arguments, module: module)
          note = ok ? "脚本已退出，请核对实际效果" : "请检查脚本是否已生效"
        } catch { note = "文件已更改或无法执行，请重新选择" }
      }
    }
    func stop() {
      job?.cancel()
      script = nil
    }
  }
#endif
