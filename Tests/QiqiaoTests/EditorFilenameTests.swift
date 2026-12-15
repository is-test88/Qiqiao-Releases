import Foundation
import Testing

@testable import Qiqiao

@MainActor @Test func editorFilenameLocalTimeAndFields() {
  let instant = Date(timeIntervalSince1970: 1_609_430_399)
  let zone = TimeZone(secondsFromGMT: 8 * 3600)!
  let model = EditorFilename(date: instant, timeZone: zone)
  #expect(model.stem == "七巧截图 2020-12-31 23-59-59")
  model.edit("任务 {年}{月}{日}_{时}{分}{秒}")
  #expect(model.stem == "任务 20201231_235959")
  let next = EditorFilename(date: instant.addingTimeInterval(1), timeZone: zone)
  #expect(next.stem == "七巧截图 2021-01-01 00-00-00")
}

@MainActor @Test func editorFilenameRejectsUnsafeTemplates() {
  let model = EditorFilename(pattern: "../不可用")
  #expect(model.pattern == EditorFilename.standard)
  for invalid in [
    "", "    ", ".隐藏", "a/b", "a:b", "a\\b", "a\u{0}b", "\n", "a\u{202E}gpj",
    "a.", "a.PNG", "a.Jpeg", "{未知}", "{日期", String(repeating: "界", count: 81),
  ] {
    model.edit(invalid)
    #expect(model.stem == nil)
    #expect(model.suggestion(current: "保留.png", format: .jpeg, force: true) == nil)
  }
  model.edit(EditorFilename.standard)
  #expect(model.stem != nil)
}

@MainActor @Test func editorFilenameKeepsManualNameUntilExplicitApply() {
  let model = EditorFilename(pattern: "甲")
  #expect(model.suggestion(current: "", format: .png) == "甲.png")
  model.edit("乙")
  #expect(model.suggestion(current: "甲.png", format: .png) == "乙.png")
  #expect(model.changedFormat(current: "乙.png", format: .jpeg) == "乙.jpg")
  model.edit("丙")
  #expect(model.suggestion(current: "乙.jpg", format: .jpeg) == "丙.jpg")
  #expect(model.changedFormat(current: "手工.v2.jpg", format: .heic) == "手工.v2.heic")
  model.edit("丁")
  #expect(model.suggestion(current: "手工.v2.heic", format: .heic) == nil)
  #expect(model.manual)
  #expect(model.suggestion(current: "手工.v2.heic", format: .heic, force: true) == "丁.heic")
  #expect(!model.manual)
}
