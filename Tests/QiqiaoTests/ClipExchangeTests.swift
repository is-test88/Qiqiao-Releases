import AppKit
import SQLite3
import Testing
@testable import Qiqiao

@Test func exchangeBoardRoundTrip() async throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: folder) }
  let a = ClipBoard(name: "甲", tint: .blue)
  let b = ClipBoard(name: "乙", tint: .mint)
  var item = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data("消息".utf8)]],
    title: "消息", source: "测试", size: 6)
  item.pinned = true
  item.boardID = a.id
  let url = Data("file:///tmp/example".utf8)
  var file = Clip(parts: [[NSPasteboard.PasteboardType.fileURL.rawValue: url]], title: "example",
    source: "测试", size: url.count)
  file.pinned = true
  file.boardID = a.id
  let source = History(entries: [item, file], boards: [a])
  let pass = "example-long-test"
  let (sent, _) = try await ClipExchangePass().exchange(folder: folder, secret: pass, board: a, history: source)
  #expect(sent.sent == 1 && sent.skipped == 1)
  let other = History(boards: [b])
  await #expect(throws: (any Error).self) {
    _ = try await ClipExchangePass().exchange(folder: folder, secret: "incorrect-example", board: b, history: other)
  }
  let (received, result) = try await ClipExchangePass().exchange(folder: folder, secret: pass, board: b, history: other)
  let imported = try #require(result)
  #expect(imported.entries.count == 1 && imported.entries.first?.boardID == b.id)
  #expect(imported.entries.first?.parts == item.parts)
  let (next, _) = try await received.exchange(folder: folder, secret: pass, board: b, history: imported)
  #expect(next.sent == 0 && next.received == 1)
  #expect(try fm.contentsOfDirectory(atPath: folder.path).count == 1)
}

@Test func databaseImportSynthetic() throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: file) }
  let data = try PropertyListEncoder().encode([[NSPasteboard.PasteboardType.string.rawValue: Data("正文".utf8)]])
  let blob = data.map { String(format: "%02x", $0) }.joined()
  var db: OpaquePointer?
  try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
  let code = sqlite3_exec(db, """
    CREATE TABLE Z_PRIMARYKEY(Z_ENT,Z_NAME);
    INSERT INTO Z_PRIMARYKEY VALUES(13,'Pinboard');
    CREATE TABLE ZSNIPPETLIST(Z_PK,Z_ENT,ZNAME,ZDISPLAYORDER);
    INSERT INTO ZSNIPPETLIST VALUES(1,13,'常用',0);
    CREATE TABLE Z_6LISTS(Z_6SNIPPETS,Z_13LISTS);
    INSERT INTO Z_6LISTS VALUES(2,1);
    CREATE TABLE ZSNIPPET(Z_PK,ZTITLE,ZDATA,ZSOURCEAPPLICATION,ZTIMESTAMP);
    INSERT INTO ZSNIPPET VALUES(2,'名字',1,1,1),(3,'预览',2,1,2);
    CREATE TABLE ZAPPLICATION(Z_PK,ZNAME);
    CREATE TABLE ZSNIPPETDATA(Z_PK,ZPASTEBOARDITEMS);
    INSERT INTO ZSNIPPETDATA VALUES(1,X'\(blob)'),(2,X'FF');
    """, nil, nil, nil)
  sqlite3_close(db)
  try #require(code == SQLITE_OK)
  let result = try ClipboardDatabaseImport.read(file)
  #expect(result.skipped == 1 && result.archive.entries.count == 1)
  let clip = try #require(result.archive.entries.first)
  #expect(clip.pinned && clip.nickname == "名字" && clip.title == "正文")
  #expect(clip.boardID == result.archive.boards.first?.id)
}

@MainActor @Test func pickerUndoBatchChecksRevision() {
  let model = Model()
  let session = PickerSession(model: model, target: nil, close: {})
  let original = ["A", "B"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]], title: $0, source: "测试", size: 1)
  }
  let pinned = original.map { clip in var copy = clip; copy.pinned = true; return copy }
  model.history.entries = pinned
  session.rememberOrganization(original)
  session.undoOrganization()
  #expect(model.history.entries.allSatisfy { !$0.pinned })
  model.history.entries = pinned
  session.rememberOrganization(original)
  model.history.entries[0].nickname = "新版本"
  session.undoOrganization()
  #expect(model.history.entries.allSatisfy { $0.pinned })
  #expect(model.history.entries[0].nickname == "新版本")
}

@MainActor @Test func pickerRemovalRechecksLiveRecord() async throws {
  let model = Model()
  let session = PickerSession(model: model, target: nil, close: {})
  let clips = ["A", "B"].map {
    Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: Data($0.utf8)]], title: $0, source: "测试", size: 1)
  }
  model.history.entries = clips
  await session.refresh(session.request)
  session.beginWork("delete", item: clips[1])
  let revision = model.historyGeneration
  model.history.entries.reverse()
  session.confirmRemoval(clips[1], generation: revision)
  #expect(model.history.entries.count == 2)
  await session.refresh(session.request)
  session.beginWork("delete", item: clips[1])
  session.confirmRemoval(clips[1], generation: model.historyGeneration)
  #expect(model.history.entries.map(\.id) == [clips[0].id])
  model.history.entries[0].pinned = true
  await session.refresh(session.request)
  session.beginWork("delete")
  #expect(session.work == nil)
}

@Test func databaseImportSevenPinboards() throws {
  struct Part: Encodable { let types: [String]; let dataByType: Clip.Part }
  let tag = NSPasteboard.PasteboardType.string.rawValue
  let content = [tag: Data("收藏正文".utf8)]
  let items = [Part(types: [tag], dataByType: content)]
  let plist = try PropertyListEncoder().encode(items)
  #expect(ClipboardDatabaseImport.decodePin(Data([1]) + plist) == [content])
  let json = try JSONEncoder().encode(items)
  let bytes = try (json as NSData).compressed(using: .zlib) as Data
  let blob = bytes.map { String(format: "%02x", $0) }.joined()
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: file) }
  let id = UUID()
  var db: OpaquePointer?
  try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
  let code = sqlite3_exec(db, """
    CREATE TABLE ZLISTENTITY(Z_PK,ZNAME,ZRAWATTRIBUTES,ZIDENTIFIER,ZMETADATA,ZRAWTYPE);
    INSERT INTO ZLISTENTITY VALUES(1,'常用','{"colorCode":16430848}','\(id.uuidString)',1,2),(2,'其他',NULL,NULL,2,0);
    CREATE TABLE ZLISTMETADATAENTITY(Z_PK,ZINDEX);
    CREATE TABLE ZITEMDATAENTITY(Z_PK,ZRAWPASTEBOARDITEMS);
    INSERT INTO ZITEMDATAENTITY VALUES(1,X'01\(blob)');
    CREATE TABLE ZAPPLICATIONENTITY(Z_PK,ZNAME);
    CREATE TABLE ZITEMENTITY(Z_PK,ZTITLE,ZLIST,ZTIMESTAMP,ZDATA,ZSOURCEAPPLICATION,ZDISPLAYORDERINPINBOARD);
    INSERT INTO ZITEMENTITY VALUES(1,'收藏',1,720000000,1,NULL,0),(2,'普通历史',2,720000001,1,NULL,1);
    """, nil, nil, nil)
  sqlite3_close(db)
  try #require(code == SQLITE_OK)
  let result = try ClipboardDatabaseImport.read(file)
  #expect(result.pinboardsOnly && result.skipped == 0)
  #expect(result.archive.boards.map(\.id) == [id])
  #expect(result.archive.entries.count == 1)
  let clip = try #require(result.archive.entries.first)
  #expect(clip.parts == [content] && clip.pinned && clip.boardID == id)
  #expect(clip.nickname == "收藏")
  #expect(clip.created.timeIntervalSinceReferenceDate == 720000000)
}
