import AppKit

enum ShelfMovePlan {
  enum Failure: String, LocalizedError {
    case temporary = "临时内容请使用「复制到…」导出"
    case invalid = "请输入有效的文件名，不含斜杠、冒号或控制字符"
    case permission = "请选择原文件所在的文件夹，未移动原件"
    case changed = "暂存架已变化或目标已在架中，请检查后重新选择"
    var errorDescription: String? { rawValue }
  }

  static func freeze(_ source: URL) throws -> ShelfRelocation {
    guard !ShelfScratch.isTemporary(source), !ShelfLink.referencesPromise(source)
    else { throw Failure.temporary }
    return try ShelfRelocation(source)
  }

  static func destination(_ folder: URL, name: String) throws -> URL {
    guard ShelfIntake.local(folder), name != ".", name != "..", name.utf8.count <= 255,
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      name.rangeOfCharacter(from: .controlCharacters.union(.newlines).union(.init(charactersIn: "/:"))) == nil
    else { throw Failure.invalid }
    let output = URL(fileURLWithPath: folder.path, isDirectory: true).appendingPathComponent(name, isDirectory: false)
    guard !ShelfScratch.isTemporary(output), !ShelfLink.referencesPromise(output)
    else { throw Failure.temporary }
    return output
  }
}

@MainActor struct ShelfMoveDialogs {
  var folder: (URL) -> URL? = { source in
    choose(at: source.deletingLastPathComponent(), prompt: "选择目标文件夹",
      message: "移动「" + source.lastPathComponent + "」原件。请选择同一磁盘卷中的文件夹，下一步可改名。")
  }
  var authorize: (URL) -> URL? = { parent in
    choose(at: parent, prompt: "允许本次操作",
      message: "请确认原文件所在的文件夹，以便本次更改原件。七巧不会保存此文件夹的授权。")
  }
  var confirm: (URL, URL, Bool) -> String? = { source, folder, moving in
    let action = moving ? "移动原件" : "重命名原件"
    let alert = NSAlert()
    alert.messageText = action + "？"
    alert.informativeText = "原文件将更改，所有暂存架会同步更新。同名文件不会被覆盖。\n\n原件  "
      + source.path + "\n位置  " + folder.path
    let field = NSTextField(string: source.lastPathComponent)
    field.setAccessibilityLabel("新文件名，包含扩展名")
    field.frame = CGRect(x: 0, y: 0, width: 340, height: 26)
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.window.level = .floating
    alert.addButton(withTitle: "取消").keyEquivalent = "\r"
    alert.addButton(withTitle: action)
    guard alert.runModal() == .alertSecondButtonReturn else { return nil }
    return field.stringValue
  }

  private static func choose(at folder: URL, prompt: String, message: String) -> URL? {
    let panel = NSOpenPanel()
    panel.directoryURL = folder
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = prompt
    panel.message = message
    panel.level = .floating
    return panel.runModal() == .OK ? panel.url : nil
  }
}
