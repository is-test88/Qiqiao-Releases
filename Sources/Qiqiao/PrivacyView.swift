import SwiftUI

struct PrivacyView: View {
  let model: Model
  private static let sections: [(title: String, body: String)] = {
    guard let file = Bundle.main.url(forResource: "Privacy", withExtension: "txt"),
      let text = try? String(contentsOf: file, encoding: .utf8)
    else { return [("隐私说明", "暂时无法读取说明，请检查应用资源。")] }
    var contents = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n")
      .compactMap { section -> (title: String, body: String)? in
        let parts = section.split(separator: "\n", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let title = String(parts[0])
        var body = String(parts[1])
        #if !QIQIAO_STORE
          if title == "分享与授权" {
            body = "拖入暂存架不会自动上传。只有你确认云分享后，七巧才会通过所选服务分享文件。" + body
          }
        #endif
        if title == "系统权限" && !AppEnvironment.sandboxed {
          body = "辅助功能用于操作菜单栏、切换窗口和粘贴。" + body
        }
        return (title, paragraphs(body))
      }
    // People often arrive from “查看权限与说明”. Keep the exact disclosure
    // and expose the system actions immediately after the introduction.
    if let permissions = contents.firstIndex(where: { $0.title == "系统权限" }), permissions > 1 {
      let section = contents.remove(at: permissions)
      contents.insert(section, at: 1)
    }
    return contents
  }()

  private static func paragraphs(_ text: String) -> String {
    guard text.count > 100 else { return text }
    var lines = [String]()
    var remaining = text[...]
    while remaining.count > 90, let stop = remaining.dropFirst(48).firstIndex(of: "。") {
      lines.append(String(remaining[...stop]))
      remaining = remaining[remaining.index(after: stop)...]
    }
    if !remaining.isEmpty { lines.append(String(remaining)) }
    return lines.joined(separator: "\n\n")
  }

  var body: some View {
    WorkspacePage {
      ForEach(Self.sections, id: \.title) { section in
        if section.title != "软件更新" || UpdateControls(model: model).showsSection {
          WorkspaceGroup(section.title, spacing: 8) {
            Text(section.body).font(.system(size: 13)).lineSpacing(4)
              .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if section.title == "本机保存" && model.shelfStorage.enabled {
              ShelfContentSwitch(model: model, store: model.shelfStorage)
            }
            if section.title == "系统权限" {
              HStack {
                if !AppEnvironment.sandboxed {
                  Button("首次使用引导") { FirstUse.shared.show() }
                  AccessibilitySettingsButton()
                }
                Button("打开屏幕录制设置") { PermissionPane.screen.open() }
              }
            }
          }
        }
      }
    }
  }
}
