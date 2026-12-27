import Foundation
import Testing
@testable import Qiqiao

@MainActor @Test func featureDirectoryTasks() {
  let cases: [(String, [String])] = [
    ("shot.long", ["滚动截图", "截全页", "长图"]),
    ("shot.text", ["识字", "图片转文字", "ocr"]),
    ("shot.color", ["吸管", "色值", "HEX"]),
    ("clip.plain", ["无格式粘贴", "去格式", "纯文本"]),
    ("clip.line", ["单行", "合并多行", "去换行"]),
    ("clip.pause", ["暂停记录", "停止记录", "恢复记录"]),
    ("shelf.join", ["拼图", "上下接图", "合并图片"]),
    ("shelf.pdf", ["图片合成文档", "照片合成文档", "p d F", "图片转 PDF", "图片转PDF", "转PDF"]),
    ("shelf.actions", ["暂存架即时动作", "快捷操作"]),
    ("shelf.ignore", ["忽略应用", "暂存架拖动唤出"]),
    ("clip.ignore", ["忽略应用", "剪贴板忽略应用"]),
    ("settings.feedback", ["关于七巧", "问题反馈"]),
    ("shelf.convert", ["HEIC", "去除拍摄信息", "转格式"]),
    ("bar.find", ["图标不见了", "刘海", "找不到图标"]),
    ("bar.layout", ["常驻", "一直显示", "固定图标"]),
    ("bar.delay", ["自动收起", "延迟收起", "收起延时"]),
    ("windows.scope", ["本屏", "当前屏幕", "仅当前屏"]),
    ("windows.tabs", ["网页标签", "tab", "标签页搜索"]),
    ("windows.restore", ["Dock", "程序坞", "恢复窗口"]),
    ("mouse.axis", ["反着滚", "自然滚动", "滚轮方向"]),
    ("mouse.buttons", ["侧键", "后退键", "按键映射"]),
    ("mouse.apps", ["鼠标 例外", "关闭平滑", "应用规则"]),
    ("awake.screen", ["不休眠", "防睡眠", "允许息屏"]),
    ("awake.ac", ["插电", "拔电", "接电自动开启"]),
    ("awake.stop", ["为什么还醒着", "停止唤醒", "剩余时间"])
  ]
  #expect(Set(cases.flatMap { $0.1 }).count >= 63)
  #expect(Set(Feature.search("长图").prefix(2).map(\.id)) == ["shot.long", "shelf.join"])
  for (id, queries) in cases {
    for query in queries {
      let first = Feature.search(query).prefix(3).map(\.id)
      #expect(first.contains(id), "\(query) → \(first) missing \(id)")
    }
  }
  #expect(Feature.search("p m q s").contains { $0.id == "shot.color" })
  #expect(Feature.search("Ｐ　Ｍ　Ｑ　Ｓ").contains { $0.id == "shot.color" })
  for module in Module.allCases {
    guard let link = module.managementLink else { continue }
    #expect(Feature.search(link.title).prefix(3).contains { $0.route == .manage(module) },
            "管理入口未出现在前三项 \(link.title)")
  }
  #expect(Feature.search("  ").isEmpty)
  #expect(Feature.search("不存在的测试动作").isEmpty)
}

@MainActor @Test func directoryCoverage() {
  let directory = Feature.directory
  #expect(Set(directory.map(\.id)).count == directory.count)
  for module in Module.allCases {
    #expect(directory.filter { $0.module == module && !$0.id.hasPrefix("module.") }.count >= 3)
  }
  for item in directory {
    #expect(!item.detail.isEmpty && !item.aliases.isEmpty)
    #expect(Feature.search(item.title).first?.id == item.id)
  }
  #expect(Feature.search("图片转文档").first?.route == .pdf)
  #expect(Feature.search("拼图").first?.route == .collage)
  #expect(Feature.search("侧键").first?.route == .wheelButtons)
}

@MainActor @Test func shelfInlineImageActionsRequireUniformImages() {
  let photo = URL(fileURLWithPath: "/tmp/test.HEIC", isDirectory: false)
  let text = URL(fileURLWithPath: "/tmp/test.txt", isDirectory: false)
  #expect(ShelfBrowser.imageBatch([photo, photo]))
  #expect(!ShelfBrowser.imageBatch([]))
  #expect(!ShelfBrowser.imageBatch([photo, text]))
  #expect(!ShelfBrowser.imageBatch([URL(fileURLWithPath: "/tmp/folder.jpg", isDirectory: true)]))
}

@MainActor @Test func searchExportPreservesOrderAndRejectsChangedShelf() {
  let files = ["a.png", "b.png", "c.png"].map { URL(fileURLWithPath: "/synthetic/" + $0) }
  let model = Model()
  model.select(.shelf)
  model.shelf = Shelf(urls: files)
  model.query = "图片转文档"
  let request = ShelfMenuRequest(model: model, origin: model.deck.selected, selection: [files[2], files[0]])
  model.select(.shelf)
  request.export(in: model, pending: false, output: Feature.Route.pdf.composition)
  #expect(model.imageJob.inputs == [files[0], files[2]])
  #expect(model.imageJob.composition.output == .pdf)
  model.imageJob.close()
  #expect(model.shelf.urls == files)
  model.shelf.urls.removeLast()
  request.export(in: model, pending: false, output: Feature.Route.collage.composition)
  #expect(!model.imageJob.active)
  #expect(Feature.Route.convert.composition == nil)
}

@MainActor @Test func directoryAcceptanceMapping() {
  let ids = Feature.acceptance.values.flatMap { $0 }
  #expect(ids.count == Set(ids).count)
  #expect(Set(Feature.acceptance.keys).isSubset(of: Set(Feature.directory.map(\.id))))
  for item in Feature.directory where !item.id.hasPrefix("module.") {
    if case .settings = item.route {
      #expect(item.target != nil, "Missing destination for \(item.id)")
    }
  }
  #expect(Feature.search("贴图").first?.id == "shot.pin")
  #expect(Feature.search("访达服务").first?.id == "shelf.service")
  #expect(Feature.search("Google Drive").first?.id == "shelf.cloud")
  #expect(Feature.search(" \n ").isEmpty)
}

@MainActor @Test func directoryReviewOnlyOpensExistingControls() {
  for item in Feature.directory {
    #expect(!item.actionHint.isEmpty)
    if item.needsReview {
      switch item.route {
      case .manage, .settings, .historyExport, .historyImport, .client, .wheelButtons, .quick(.mouse):
        break
      default: Issue.record("Unexpected direct route for \(item.id)")
      }
    }
  }
  for id in ["shelf.original", "shelf.trash", "shelf.cloud", "clip.clear", "windows.actions"] {
    #expect(Feature.directory.first { $0.id == id }?.needsReview == true)
  }
  #expect(Feature.search("历史与收藏板").first?.shortcutAction == .paste)
  #expect(!Feature.search("复制").contains { $0.id == "shelf.original" })
}

@MainActor @Test func visibleLabelsAndFirstUseVocabularyFindTheirDestination() {
  let cases: [String: [String]] = [
    "bar.layout": [BarSection.always.rawValue, BarSection.privateItems.rawValue, "图标分组"],
    "bar.find": ["找回图标", "浏览全部图标与分组"],
    "windows.tabs": ["浏览器", "网页", "查标签页"],
    "windows.order": [DesktopScope.onScreen.label, "显示范围", "切换范围与顺序"],
    "windows.style": ["外观与显示延时"],
    "awake.screen": ["阻止休眠", "阻止睡眠", "禁止休眠", "不让电脑睡眠"],
    "awake.stop": ["请求", "防休眠", "唤醒请求"],
    "clip.pause": ["暂停 5 分钟", "暂停 30 分钟", "暂停到手动恢复", "恢复记录"],
    "clip.keep": ["普通记录保留时间"],
    "clip.board": ["新建收藏板", "移到收藏板"],
    "mouse.buttons": ["录制按键", "侧键 1", "侧键 2"],
    "mouse.axis": ["滚轮增强", "滚动方向与手感"],
    "mouse.extras": ["设备与脚本"],
    "shelf.convert": ["去除 EXIF", "移除元数据"]
  ]
  for (id, terms) in cases {
    for term in terms {
      #expect(Feature.search(term).prefix(2).contains { $0.id == id }, "未命中 \(term) → \(id)")
    }
  }
}

@Test func regionNumberHintsMatchToolbarOrder() {
  let tools: [RegionAction] = [.box, .ellipse, .line, .arrow, .pen, .mosaic, .redact, .highlight, .label, .number]
  for (key, tool) in zip("1234567890", tools) {
    #expect(RegionAction.drawingKeys[String(key)] == tool)
  }
}
