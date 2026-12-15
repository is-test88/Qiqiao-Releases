import Foundation

extension QuickAction {
  // The short titles are also used in narrow menus. Here the user is choosing
  // a binding, so distinguish the destination or result of each command.
  var purpose: String {
    switch self {
    case .panel: "显示或隐藏七巧主窗口"
    case .pasteList: "从屏幕底部选取历史记录粘贴"
    case .paste: "在主窗口管理历史与收藏板"
    case .pasteStack: "打开粘贴队列，选中记录时将它加入队列"
    case .advanceStack: "确认当前项，复制队列下一条"
    case .area: "框选屏幕并标注"
    case .shotWindow: "截取一个窗口"
    case .shotWindows: "将多个窗口合成一张截图"
    case .shotScreen: "截取整个主屏幕"
    case .shotLong: "滚动截取长图"
    case .ocr: "框选并提取文字"
    case .shotQR: "框选并识别二维码"
    case .color: "从屏幕取色并复制色值"
    case .bar: "展开或收起菜单栏图标"
    case .findBar: "按名称查找菜单栏图标"
    case .shelf: "显示当前暂存架"
    case .newShelf: "新建空白暂存架"
    case .clipboardShelf: "用剪贴板内容新建暂存架"
    case .toggleAwake: "开始或停止保持唤醒"
    case .awake: "打开唤醒时长选择器"
    case .mouse: "打开鼠标快捷控制面板"
    case .windows: "按标题搜索并切换窗口"
    }
  }
}
