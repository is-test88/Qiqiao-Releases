import Foundation

/// Only product metadata belongs here. Never index the user's history or filenames.
struct Feature: Identifiable {
  enum Route: Hashable {
    case settings(Module), manage(Module), quick(QuickAction)
    case shortcuts, startup, update, feedback, privacy, ignored, shotFeedback, shotBatch
    case pdf, collage, convert, folder, importClipboard, shelfActions, shelfWatch
    case shelfHide, shelfExclude, shelfTrigger, wheelButtons, wheelApps, wheelDevices
    case windowRules, windowProfile, halfHour, historyImport, historyExport, client, usage
  }
  let id: String
  let module: Module?
  let title: String
  let detail: String
  let route: Route
  let aliases: [String]
  let binding: ShortcutRowID?

  init(_ id: String, _ module: Module?, _ title: String, _ detail: String,
       _ route: Route, _ words: String, binding: ShortcutRowID? = nil) {
    self.id = id
    self.module = module
    self.title = title
    self.detail = detail
    self.route = route
    self.binding = binding
    aliases = words.split(separator: " ").map(String.init)
  }

  static let modules: [Feature] = Module.allCases.map {
    Feature("module.\($0.symbol)", $0, $0.rawValue, "打开工具设置", .settings($0), "偏好设置")
  }
  static let directory: [Feature] = modules + [
    Feature("shot.area", .capture, "区域截图", "框选后标注，回车复制", .quick(.area), "截屏 框选 画箭头 打码 马赛克 标注"),
    Feature("shot.batch", .capture, "连续截图", "跨应用收集多张图，排序后拖出、拼图或导出 PDF", .shotBatch, "连截 批量截图 资料采集 多图交付 压缩副本 保存并复制路径"),
    Feature("shot.long", .capture, "滚动截长图", "框选后向上或向下滚动", .quick(.shotLong), "长截图 滚动长截图 滚动截图 截全页 长图 网页截图 cjt"),
    Feature("shot.text", .capture, "提取文字", "框选屏幕上的文字", .quick(.ocr), "识字 截图识字 OCR 图片转文字 图片变文字 文字识别"),
    Feature("shot.color", .capture, "屏幕取色", "点击屏幕复制色值", .quick(.color), "吸管 色值 HEX 拾色器 取色器"),
    Feature("shot.qr", .capture, "识别屏幕二维码", "框选二维码查看内容", .quick(.shotQR), "扫码 QR"),
    Feature("shot.window", .capture, "窗口截图", "选择一个窗口", .quick(.shotWindow), "截窗口"),
    Feature("shot.windows", .capture, "多窗口合成截图", "选择多个窗口合为一张图", .quick(.shotWindows), "多窗口截图"),
    Feature("shot.screen", .capture, "主屏幕截图", "截取整个主屏幕", .quick(.shotScreen), "全屏截图 全屏幕"),
    Feature("shot.save", .capture, "快速保存截图", "设置标注后快速保存的位置", .settings(.capture), "保存目录 保存路径 保存文件夹"),
    Feature("shot.open", .capture, "打开图片进行标注", "从本机或剪贴板打开图片", .manage(.capture), "截图与标注 剪贴板图片 打开文件 编辑图片 透明阴影"),
    Feature("shot.timing", .capture, "截图延时与尺寸", "调整框选尺寸、阴影和倒计时", .settings(.capture), "定时截图 延迟截图 截图阴影 窗口吸附 截图倒计时 截菜单 截下拉菜单 过几秒截图"),
    Feature("shot.feedback", .capture, "截图完成反馈", "设置提示音、触控板触感与通知", .shotFeedback, "提示音 触感 通知"),
    Feature("shelf.pdf", .shelf, "导出 PDF", "选择图片，按顺序每张一页", .pdf, "图片转PDF 图片制成PDF 照片合成文档 图片转文档 图片合成文档 图片合成PDF"),
    Feature("shelf.join", .shelf, "多张图片拼长图", "选择至少两张图片，调整排列和间距", .collage, "拼图 拼长图 合并图片 图片拼接 拼接图片 上下接图"),
    Feature("shelf.convert", .shelf, "转换图片格式", "选择图片，缩放或去除拍摄信息", .convert, "转换格式 转格式 图片压缩 缩放 JPG JPEG PNG HEIC 去除EXIF 移除元数据 EXIF 去除拍摄信息"),
    Feature("shelf.show", .shelf, "在桌面悬浮暂存架", "拖入文件，切换应用后再拖出", .quick(.shelf), "显示暂存架 浮窗 文件中转 临时放文件 跨窗口拖文件"),
    Feature("shelf.new", .shelf, "新建空暂存架", "打开新的空浮架", .quick(.newShelf), "新建空浮架 新建空架"),
    Feature("shelf.service", .shelf, "从访达加入暂存架", "在访达右键菜单的服务中选择加入七巧暂存架，也可直接拖入", .manage(.shelf), "访达服务 Finder 系统服务"),
    Feature("shelf.pick", .shelf, "添加文件到暂存架", "选择文件或文件夹", .folder, "添加文件夹"),
    Feature("shelf.paste", .shelf, "从剪贴板加入暂存架", "将文件、文字、图片或链接放到当前架", .importClipboard, "从剪贴板加入文件、文字、图片或链接到暂存架"),
    Feature("shelf.pasteNew", .shelf, "用剪贴板内容新建暂存架", "创建一个新的浮架", .quick(.clipboardShelf), "剪贴板新建浮架"),
    Feature("shelf.files", .shelf, "管理暂存文件", "选中文件后点「操作」打包、复制路径或分享", .manage(.shelf), "管理文件 ZIP 压缩包 打包 复制路径 复制文件名 复制名称清单 文件清单 复制到 快速查看 压缩ZIP 文件夹"),
    Feature("shelf.read", .shelf, "识别暂存图片", "选中图片，在操作中提取文字与二维码", .manage(.shelf), "图片识字 批量识别"),
    Feature("shelf.share", .shelf, "分享暂存文件", "在「操作」中选择分享方式", .manage(.shelf), "系统分享 隔空投送 AirDrop 打开方式"),
    Feature("shelf.actions", .shelf, "暂存架快捷操作", "收藏、图标与排序", .shelfActions, "暂存架即时动作 收藏动作"),
    Feature("shelf.watch", .shelf, "暂存架自动接收", "截图与文件夹监控", .shelfWatch, "文件夹监控 自动接收截图"),
    Feature("shelf.hide", .shelf, "暂存架浮窗自动收起", "拖出与闲置", .shelfHide, "自动关闭"),
    Feature("shelf.ignore", .shelf, "拖动时不唤出暂存架的应用", "选择拖动时不唤出浮窗的应用", .shelfExclude, "暂存架拖动唤出 忽略应用"),
    Feature("shelf.trigger", .shelf, "暂存架拖动唤出", "设置 Shift、摇动、刘海与屏幕角落", .shelfTrigger, "晃动 摇动 shift 热区"),
    Feature("clip.plain", .paste, "复制纯文本", "选中记录后按 ⇧↩ 去除格式", .manage(.paste), "纯文本粘贴 去格式 无格式粘贴 去除格式"),
    Feature("clip.line", .paste, "合并为一行", "选中多行文字，编辑副本后复制", .manage(.paste), "单行 去换行 合并多行 合并成一行 合并空白为单行"),
    Feature("clip.edit", .paste, "编辑剪贴板副本", "选中记录，在更多操作中编辑", .manage(.paste), "整理链接 移除查询参数 转换文本 去首尾空白 旋转图片 翻转图片"),
    Feature("clip.pause", .paste, "暂停或恢复记录", "在剪贴板设置或历史页顶部选择时长或恢复记录", .manage(.paste), "记录与保存 暂停5分钟 暂停30分钟 暂停到手动恢复 定时暂停 暂停记录 不记录 停止记录 暂停剪贴板 恢复记录"),
    Feature("clip.scope", .paste, "剪贴板记录范围", "选择记录所有可读取内容，或跳过应用标记为私密或临时的内容", .settings(.paste), "记录范围 记录所有 密码 验证码 私密 临时 敏感内容"),
    Feature("clip.ignore", .paste, "剪贴板忽略的应用", "设置不记录这些应用的忽略列表", .ignored, "剪贴板忽略应用 忽略应用 忽略列表 不记录这些应用 排除应用"),
    Feature("clip.keep", .paste, "历史保留时间", "调整剪贴板保存天数", .settings(.paste), "自动清理普通记录 普通记录保留时间 保留周期 过期"),
    Feature("clip.import", .paste, "导入剪贴板数据", "打开迁移向导，选择来源", .historyImport, "导入历史 迁移剪贴板"),
    Feature("clip.export", .paste, "加密导出历史或收藏板", "选择要备份的记录", .historyExport, "备份历史 导出剪贴板"),
    Feature("clip.client", .paste, "剪贴板本机客户端", "选择授权范围，查看连接状态", .client, "MCP 本地客户端"),
    Feature("clip.usage", .paste, "查看本地记录与占用", "统计历史及附件大小", .usage, "存储空间 占用空间"),
    Feature("clip.clear", .paste, "清理历史记录", "在「清理」中选择范围并确认", .manage(.paste), "删除记录 清空剪贴板 清空历史"),
    Feature("clip.history", .paste, "历史与收藏板", "查找、收藏或管理已有记录", .manage(.paste), "管理历史 剪贴板管理 历史记录 收藏夹 刚才复制的 上一次复制 找回复制内容 复制过的东西"),
    Feature("clip.picker", .paste, "剪贴板历史", "从设置打开时仅复制", .quick(.pasteList), "历史卡片 剪贴板快速列表 快速列表"),
    Feature("clip.queue", .paste, "连续粘贴", "在剪贴板历史中选择粘贴顺序", .quick(.pasteStack), "粘贴队列 连粘 填表"),
    Feature("bar.find", .bar, "找回图标", "按名称查找菜单栏图标", .manage(.bar), "全部图标 刘海 浏览全部图标与分组 图标不见了 找不到图标 查找图标 图标消失 图标找不到了 菜单栏图标不见了"),
    Feature("bar.layout", .bar, "排列菜单栏图标", "拖动到始终显示、收起或始终隐藏组", .settings(.bar), "始终显示 图标分组 常驻 一直显示 固定图标 排序 隐藏图标 分组"),
    Feature("bar.delay", .bar, "离开后自动收起", "调整菜单栏收起方式和延时", .settings(.bar), "自动收起 自动隐藏 收起延时 延迟收起"),
    Feature("bar.save", .bar, "保存菜单栏分组", "在「布局」中撤销、另存、导入或导出", .settings(.bar), "布局方案 分组备份 导入布局 导出布局 清空分组 删除布局 撤销排序"),
    Feature("bar.search", .bar, "查找菜单栏应用", "打开图标搜索", .quick(.findBar), "搜索菜单栏"),
    Feature("windows.scope", .windows, "只看本屏窗口", "在范围中选择指针所在屏幕", .manage(.windows), "本屏 当前屏幕 指针所在屏幕 只看当前屏 仅当前屏"),
    Feature("windows.tabs", .windows, "查找窗口标签页", "在目标窗口旁点「查标签页」，仅限应用公开的页面", .manage(.windows), "浏览器 浏览器标签 网页 页面 查标签页 网页标签 Tab 查看标签页 标签页搜索"),
    Feature("windows.restore", .windows, "恢复最小化窗口", "找到已最小化的窗口，选择恢复", .manage(.windows), "程序坞 Dock 恢复窗口 最小化"),
    Feature("windows.find", .windows, "查找窗口", "按标题或应用名切换", .quick(.windows), "搜索窗口 切窗 窗口太多 找不到窗口"),
    Feature("windows.style", .windows, "窗口切换设置", "主题与延时、导入导出", .windowProfile, "外观与显示延时 外观 主题 显示延时 导入导出 动画 光标跟随 指针跟随 仅标题 图标模式 重置设置"),
    Feature("windows.rules", .windows, "切换时跳过应用和窗口", "编辑窗口例外规则", .windowRules, "排除窗口 跳过应用"),
    Feature("mouse.axis", .mouse, "滚轮反向", "单独调整鼠标滚动方向并试滚", .settings(.mouse), "反着滚 自然滚动 滚轮方向 滚轮增强 滚动方向与手感 反向滚动 滚轮反了 触控板不变 试滚 鼠标快捷控制 快捷滚动"),
    Feature("mouse.buttons", .mouse, "中键与侧键", "设置按键映射与快捷键", .wheelButtons, "录制按键 手动选择鼠标按键 侧键1 侧键2 鼠标按键 前进键 后退键 鼠标后退键 拇指键 按键映射 按键录制 打开文件 启动应用 应用覆盖 按键冲突"),
    Feature("mouse.apps", .mouse, "按应用设置滚轮", "让指定应用使用独立滚动规则", .wheelApps, "例外 排除 关闭平滑 应用规则 白名单 拖入应用"),
    Feature("mouse.devices", .mouse, "按设备设置滚轮", "按型号和连接方式调整", .wheelDevices, "设备规则 不同鼠标"),
    Feature("awake.duration", .awake, "选择唤醒时长", "选择时长或指定截止时间", .settings(.awake), "定时 到期 截止时间 自定义时长"),
    Feature("awake.half", .awake, "保持唤醒 30 分钟", "立即开始，沿用当前屏幕设置", .halfHour, "半小时 保持运行半小时 30分钟"),
    Feature("awake.screen", .awake, "保持运行与允许息屏", "选择时长及是否保持屏幕亮起", .settings(.awake), "运行允许息屏 阻止休眠 阻止睡眠 防止睡眠 禁止休眠 电脑别睡 下载时不睡眠 屏幕别灭 屏幕一直亮 保持清醒 不让电脑睡眠 防止休眠 不休眠 防睡眠 允许息屏 常亮 保持亮屏"),
    Feature("awake.ac", .awake, "接电时唤醒", "查看接电启动和拔电结束规则", .settings(.awake), "接电自动开启 插电 拔电"),
    Feature("awake.stop", .awake, "查看或停止唤醒", "查看剩余时间，或提前结束唤醒", .settings(.awake), "请求 唤醒请求 防休眠 电脑唤醒中 为什么还醒着 停止唤醒 剩余时间 结束唤醒"),
    Feature("bar.mode", .bar, "选择菜单栏展开方式", "在「左击七巧」选择菜单、浮条或可用的菜单栏展开方式", .settings(.bar), "点击 单击 快捷菜单 聚合工具条 图标间距 平铺 展开方式"),
    Feature("bar.reconnect", .bar, "刷新与重新连接图标", "点击刷新，整组不可用时可重新连接", .manage(.bar), "重新扫描 重扫 刷新图标 图标缺失 重连"),
    Feature("bar.divider", .bar, "分隔符与空白区", "在图标列表查看当前模式可用的分隔符设置", .manage(.bar), "停留 悬停 空白区点击 空白区停留 按住Option 临时显示 翻组"),
    Feature("clip.behavior", .paste, "设置粘贴方式", "选择仅复制、粘贴到原应用或优先去掉格式", .settings(.paste), "直接粘贴 仅复制 总是纯文本 自动粘贴 纯文本优先"),
    Feature("clip.board", .paste, "管理收藏板", "打开收藏板菜单，管理收藏板和数字键用途", .manage(.paste), "新建收藏板 移到收藏板 切换收藏板 分组 置顶 固定 收藏板排序 移动到收藏板 快速粘贴"),
    Feature("clip.filter", .paste, "按来源和类型筛选", "在历史页输入内容或打开筛选菜单", .manage(.paste), "来源应用 搜索记录 搜索全文 类型筛选 拼音搜索"),
    Feature("clip.imageSearch", .paste, "搜索图片中的文字", "在历史搜索栏直接输入截图或图片里的文字，命中后可粘贴原图或提取文字", .manage(.paste), "搜图 搜截图 图中文字 图片识字 OCR 图片搜索 截图搜索"),
    Feature("clip.batch", .paste, "多选剪贴板记录", "点击历史页上方的多选按钮，逐条勾选", .manage(.paste), "批量操作 合并记录 多选记录"),
    Feature("clip.image", .paste, "编辑图片副本", "选择图片，打开更多操作中的编辑图片副本", .manage(.paste), "移除背景 还原背景 图片旋转 抠图 去背景 翻转"),
    Feature("clip.file", .paste, "查看剪贴板文件", "选择文件记录，从更多操作或右键菜单定位", .manage(.paste), "访达显示 多文件 文件引用 拖出 拖入 图片文件"),
    Feature("clip.color", .paste, "编辑颜色", "选中颜色记录，编辑副本并转换色值格式", .manage(.paste), "颜色转换 颜色编辑 色卡 RGB"),
    Feature("shot.mark", .capture, "截图标注工具", "框选后选择形状、画笔、文字、编号或遮挡", .quick(.area), "矩形 椭圆 铅笔 线条 箭头 高亮 步骤编号 实色遮挡 模糊 马赛克 安全马赛克 不可逆打码 画笔 文字标注"),
    Feature("shot.redactFinder", .capture, "查找可遮挡区域", "在截图编辑器主动查找手机号、邮箱或密钥并逐个确认遮挡", .manage(.capture), "遮挡建议 脱敏 隐藏敏感信息 打码 查找可遮挡区域 干净副本"),
    Feature("shot.beautifyRuler", .capture, "截图背景美化与像素标尺", "在截图编辑器设置留白、渐变、圆角、阴影、比例预设和原图像素测距", .manage(.capture), "背景美化 渐变 圆角 阴影 留白 比例 16:9 像素标尺 测距 量尺寸"),
    Feature("shot.pin", .capture, "截图贴在桌面", "框选后按 T 贴图，支持穿透找回、批量隐藏与可选重启恢复", .quick(.area), "悬浮截图 贴图 置顶 缩放贴图 鼠标穿透 找回贴图 批量隐藏 恢复贴图 重启恢复"),
    Feature("shot.reselect", .capture, "重选截图区域", "框选时可以调整边界，按 R 恢复上次区域", .quick(.area), "上次区域 重新框选 微调 撤销 重做"),
    Feature("shot.export", .capture, "编辑并另存图片", "打开图片后在编辑器选择保存格式和位置", .manage(.capture), "另存为 文件名模板 压缩质量 日期时间 保存格式 预览打开 透明背景"),
    Feature("awake.launch", .awake, "唤醒启动与通知", "设置启动时唤醒一小时，以及自动结束提醒", .settings(.awake), "到期提醒 通知开关 自动激活 启动时唤醒 自动结束时通知"),
    Feature("shelf.float", .shelf, "设置暂存架浮窗", "查看悬浮入口和闲置收起时间", .settings(.shelf), "显示浮窗 自动缩回 拖出后收起 闲置"),
    Feature("shelf.pages", .shelf, "管理多个暂存架", "点当前架名称，修改名称、颜色、视图或固定状态", .manage(.shelf), "解锁 固定此架 图标模式 列表模式 改名 多架"),
    Feature("shelf.reopen", .shelf, "重新打开已关闭的架", "点当前架名称，有关闭记录时可重新打开", .manage(.shelf), "最近关闭 恢复暂存架 重开"),
    Feature("shelf.transfer", .shelf, "跨架移动项目", "选中项目后点操作。撤销在当前架名称菜单中", .manage(.shelf), "跨架复制 撤销移动 移到其他架"),
    Feature("shelf.original", .shelf, "移动或重命名原件", "选中原件，在操作中核对磁盘路径后确认", .manage(.shelf), "移动原件 移动文件 重命名原件 文件改名"),
    Feature("shelf.trash", .shelf, "将原件移至废纸篓", "需明确选择原件，核对路径后另行确认", .manage(.shelf), "删除原件 废纸篓 撤销删除"),
    Feature("shelf.text", .shelf, "复制暂存文字", "选中文字或文本文件，在操作中选复制文字或纯文本", .manage(.shelf), "复制文字 复制原内容 复制纯文本 RTF"),
    Feature("shelf.intents", .shelf, "用快捷指令添加暂存内容", "在系统「快捷指令」中搜索七巧，选择打开、新建或添加内容", .manage(.shelf), "快捷指令 应用意图 Shortcuts AppIntents 第三方调用"),
    Feature("shelf.cloud", .shelf, "云分享单个文件", "选一份文件，在操作的分享菜单中选择服务并确认", .manage(.shelf), "iCloud Dropbox GoogleDrive Google Drive OneDrive S3 Imgur Nextcloud 预签名 分享链接 上传进度 云分享记录"),
    Feature("mouse.tune", .mouse, "平滑滚动与速度", "分轴调整平滑，更多参数在高级与快捷键中", .settings(.mouse), "水平平滑 垂直平滑 步长 缓动 增益 旁路 加速键 恢复默认 速度 手感 修饰键"),
    Feature("mouse.compatibility", .mouse, "滚动兼容性", "点「滚动兼容性」调整模拟触控板和高精度滚轮", .settings(.mouse), "滚动兼容性与更多设置 模拟触控板 精密滚轮 高精度滚轮"),
    Feature("mouse.extras", .mouse, "我的罗技鼠标", "识别型号后设置按键、DPI、回报率、SmartShift 和主机切换，选项以设备能力为准", .settings(.mouse), "我的鼠标 罗技 Logi MX Master Bolt DPI 回报率 轮询率 指针速度 SmartShift Easy-Switch 切换主机 设备与脚本 本机脚本"),
    Feature("windows.cycle", .windows, "循环切换窗口", "设置 ⌥ Tab 与切换对象，按住选择，松开切换", .settings(.windows), "应用级切换 窗口级切换 反向切换 OptionTab 手势 方向键 快捷键冲突"),
    Feature("windows.order", .windows, "切换范围与排序", "选择屏幕范围和顺序，具体选项取决于窗口权限", .settings(.windows), "显示范围 当前在屏 仅屏外 全部桌面 位置未知 位置未确认 切换范围与顺序 按名称排序 最近使用 新到旧 同应用分组 全部屏幕 排序方式"),
    Feature("windows.filter", .windows, "筛选窗口和应用", "在范围菜单按应用、桌面、可见性或窗口状态筛选", .manage(.windows), "窗口列表 同一应用 隐藏应用 其他桌面 全屏窗口 本桌面 显示全部"),
    Feature("windows.preview", .windows, "预览窗口", "在有预览按钮的窗口行点预览，查看画面需要录屏权限", .manage(.windows), "窗口缩略图 窗口预览 大图"),
    Feature("windows.actions", .windows, "管理窗口与应用", "点击目标行的更多操作，核对窗口再执行", .manage(.windows), "最小化 关闭窗口 全屏 退出全屏 隐藏应用 显示应用 退出应用"),
    Feature("settings.keys", nil, "全局快捷键", "按工具查看或修改", .shortcuts, "热键 快捷键冲突"),
    Feature("settings.start", nil, "登录时打开七巧", "管理登录项", .startup, "开机启动 自启动"),
    Feature("settings.privacy", nil, "隐私与数据", "系统权限与本地保存", .privacy, "辅助功能 屏幕录制 权限"),
    Feature("settings.feedback", nil, "问题反馈", "提交建议", .feedback, "关于七巧 建议 报错"),
    Feature("settings.update", nil, "软件更新", "检查更新与新版本", .update, "升级 检查更新")
  ]

  // The directory is immutable. Normalize labels once, independently of the
  // live permissions, shortcut bindings and availability shown by the view.
  private struct Entry {
    let item: Feature
    let title: String
    let aliases: [String]
    let text: String

    init(_ item: Feature) {
      self.item = item
      title = item.title.lowercased().filter { !$0.isWhitespace }
      aliases = item.aliases.map { $0.lowercased() }
      text = ([item.module?.rawValue ?? "", title, item.detail.lowercased()] + aliases).joined(separator: " ")
    }
  }

  private static let entries = directory.map(Entry.init)
  @MainActor private static let spelling = TargetNameIndex()

  /// Looking up a keystroke explains it. Opening that result edits the
  /// binding, even for actions that would start a capture or replace a timer.
  @MainActor static func search(_ query: String, shortcuts: Shortcut) -> [Feature] {
    guard query.utf8.count <= 64 else { return search(query) }
    let folded = query.folding(options: .widthInsensitive, locale: nil).lowercased()
      .trimmingCharacters(in: .whitespacesAndNewlines)
    // Keep Chinese queries and short pinyin fragments on the indexed path.
    guard let first = folded.first, "⌥⌃⌘⇧".contains(first)
      || ["cmd", "command", "alt", "opt", "ctrl", "control", "shift"].contains(where: folded.hasPrefix)
    else { return search(query) }
    let input = ShortcutSearchTerms(raw: folded)
    var found: [Feature] = []
    if let chord = input.chord {
      for action in QuickAction.menuOrder {
        let conflict = shortcuts.conflicts[action] == chord
        guard conflict || shortcuts.bindings[action] == chord else { continue }
        let hint = conflict ? "快捷键冲突，点按检查设置" : action.purpose + "。点按可修改快捷键"
        let module = ShortcutGroup.allCases.first { $0.actions.contains(action) }?.module
        found.append(Feature("binding.\(action.rawValue)", module, action.title,
          "\(chord.label)　\(hint)", .shortcuts, chord.label, binding: .action(action)))
      }
    }
    if let cycle = input.cycle, let key = input.keycap {
      let tab = cycle.letter == "TAB"
      if tab || shortcuts.cycleBindings.contains(where: { $0.letter == cycle.letter }) {
        let conflict = tab ? shortcuts.cycleConflict : shortcuts.bindingConflicts.contains(cycle.letter)
        let hint = conflict ? "快捷键冲突，点按检查设置" :
          tab && !shortcuts.cycleRequested ? "尚未开启" :
          shortcuts.cyclePaused ? "已暂停，查看快捷键设置" : "查看或修改切换设置"
        let id = tab ? "windows.cycle" : "windows.cycle.\(cycle.letter)"
        found.append(Feature(id, .windows, cycle.reverse ? "反向循环切换" : "循环切换",
          "\(key)　\(hint)", .shortcuts, key, binding: tab ? .cycleTab : .cycleGroups))
      }
    }
    if found.isEmpty, let key = input.keycap {
      // Do not claim the key is free. macOS or another app may still use it.
      return [Feature("binding.unassigned.\(key)", nil, "查看全局快捷键",
        "七巧没有为 \(key) 设置全局操作", .shortcuts, key)]
    }
    return found.isEmpty ? search(query) : found
  }

  @MainActor static func search(_ query: String) -> [Feature] {
    let terms = query.folding(options: .widthInsensitive, locale: nil).lowercased()
      .split(whereSeparator: \.isWhitespace).map(String.init)
    guard !terms.isEmpty else { return [] }
    let key = terms.joined()
    let phonetic = key.count >= 2 && key.utf8.allSatisfy { (97...122).contains($0) }
    var ranked = Array(repeating: [Feature](), count: 6)
    for entry in entries {
      let rank: Int
      if entry.title == key { rank = 0 }
      else if entry.aliases.contains(key) { rank = 1 }
      else if entry.title.contains(key) { rank = 2 }
      else if entry.aliases.contains(where: { $0.contains(key) }) { rank = 3 }
      else if terms.allSatisfy({ entry.text.contains($0) }) { rank = 4 }
      else if phonetic && spelling.matches(entry.item.title, query: key) { rank = 5 }
      else { continue }
      ranked[rank].append(entry.item)
    }
    return ranked.flatMap { $0 }
  }
}
