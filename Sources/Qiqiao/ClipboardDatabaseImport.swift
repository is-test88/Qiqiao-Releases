import AppKit
import SQLite3
import Compression

// Legacy v6 databases and v7 pinboards. Never open a live library or substitute a truncated preview.
struct ClipboardDatabaseImport: Sendable {
  let archive: ClipArchive
  let skipped: Int
  var pinboardsOnly = false

  private enum Failure: String, LocalizedError {
    case format = "无法读取此副本，请选择兼容的独立 SQLite 剪贴板数据库"
    case active = "数据库仍有待合并日志，请先退出来源应用并导出独立副本"
    case capacity = "来源超过一万条或 64 MiB，请分批导入"
    case empty = "未找到可安全还原的完整记录，未使用截断预览"
    var errorDescription: String? { rawValue }
  }

  static func read(_ url: URL) throws -> Self {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Failure.format }
    for suffix in ["-wal", "-journal"] {
      if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path + suffix),
        let size = attributes[.size] as? NSNumber, size.intValue > 0 { throw Failure.active }
    }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(url.resolvingSymlinksInPath().absoluteString + "?immutable=1", &db,
      SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { throw Failure.format }
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 18 * 1024 * 1024)
    func rows(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
      var query: OpaquePointer?
      defer { sqlite3_finalize(query) }
      guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else { throw Failure.format }
      var step = sqlite3_step(query)
      while step == SQLITE_ROW {
        try Task.checkCancellation()
        try body(query)
        step = sqlite3_step(query)
      }
      guard step == SQLITE_DONE else { throw Failure.format }
    }
    func text(_ q: OpaquePointer, _ column: Int32) -> String {
      guard sqlite3_column_bytes(q, column) <= 4096, let ptr = sqlite3_column_text(q, column) else { return "" }
      return String(cString: ptr).components(separatedBy: .controlCharacters).joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var modern = false
    try rows("SELECT 1 FROM sqlite_master WHERE type='table' AND upper(name)='ZLISTENTITY'") { _ in modern = true }
    var boards = [ClipBoard]()
    var mapping = [Int64: ClipBoard]()
    var names = Set<String>()
    try rows(modern ? """
      SELECT b.Z_PK,b.ZNAME,b.ZRAWATTRIBUTES,b.ZIDENTIFIER FROM ZLISTENTITY b
      LEFT JOIN ZLISTMETADATAENTITY m ON m.Z_PK=b.ZMETADATA
      WHERE b.ZRAWTYPE=2 ORDER BY m.ZINDEX,b.Z_PK LIMIT 10001
      """ : """
      SELECT b.Z_PK,b.ZNAME FROM ZSNIPPETLIST b JOIN Z_PRIMARYKEY k ON k.Z_ENT=b.Z_ENT
      WHERE k.Z_NAME='Pinboard' ORDER BY b.ZDISPLAYORDER,b.Z_PK LIMIT 10001
      """) { q in
      guard boards.count < History.capacity else { throw Failure.capacity }
      let name = text(q, 1)
      let base = name.isEmpty ? "外部导入" : String(name.prefix(24))
      var unique = base
      var n = 1
      while !names.insert(unique.lowercased()).inserted { n += 1; unique = base + " (\(n))" }
      var tint = ClipBoard.Tint.blue
      if modern, let attributes = try? JSONSerialization.jsonObject(with: Data(text(q, 2).utf8)) as? [String: Any],
         let rgb = attributes["colorCode"] as? Int {
        let color = NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255,
                            green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
        switch color.hueComponent * 360 {
        case 10..<40: tint = .orange
        case 40..<75: tint = .yellow
        case 75..<175: tint = .mint
        case 175..<250: tint = .blue
        case 250..<310: tint = .purple
        default: tint = .pink
        }
      }
      let id = modern ? UUID(uuidString: text(q, 3)) : nil
      let board = ClipBoard(id: id ?? UUID(), name: unique, tint: tint)
      boards.append(board)
      mapping[sqlite3_column_int64(q, 0)] = board
    }
    var clips = [Clip]()
    var count = 0
    var remaining = History.byteLimit
    try rows(modern ? """
      SELECT i.ZTITLE,a.ZNAME,CASE WHEN length(d.ZRAWPASTEBOARDITEMS)<=16777216 THEN d.ZRAWPASTEBOARDITEMS END,
             i.ZLIST,i.ZTIMESTAMP
      FROM ZITEMENTITY i JOIN ZLISTENTITY b ON b.Z_PK=i.ZLIST AND b.ZRAWTYPE=2
      LEFT JOIN ZLISTMETADATAENTITY m ON m.Z_PK=b.ZMETADATA
      LEFT JOIN ZITEMDATAENTITY d ON d.Z_PK=i.ZDATA LEFT JOIN ZAPPLICATIONENTITY a ON a.Z_PK=i.ZSOURCEAPPLICATION
      ORDER BY m.ZINDEX,b.Z_PK,i.ZDISPLAYORDERINPINBOARD,i.Z_PK LIMIT 10001
      """ : """
      SELECT s.ZTITLE,a.ZNAME,CASE WHEN length(d.ZPASTEBOARDITEMS)<=16777216 THEN d.ZPASTEBOARDITEMS END,
        (SELECT b.Z_PK FROM Z_6LISTS l JOIN ZSNIPPETLIST b ON b.Z_PK=l.Z_13LISTS
          JOIN Z_PRIMARYKEY k ON k.Z_ENT=b.Z_ENT WHERE l.Z_6SNIPPETS=s.Z_PK AND k.Z_NAME='Pinboard'
          ORDER BY b.ZDISPLAYORDER,b.Z_PK LIMIT 1)
      FROM ZSNIPPET s LEFT JOIN ZSNIPPETDATA d ON d.Z_PK=s.ZDATA
      LEFT JOIN ZAPPLICATION a ON a.Z_PK=s.ZSOURCEAPPLICATION
      ORDER BY s.ZTIMESTAMP DESC,s.Z_PK DESC LIMIT 10001
      """) { q in
      count += 1
      guard count <= History.capacity else { throw Failure.capacity }
      guard let ptr = sqlite3_column_blob(q, 2) else { return }
      let bytes = Data(bytes: ptr, count: Int(sqlite3_column_bytes(q, 2)))
      guard let parts = autoreleasepool(invoking: { modern ? decodePin(bytes) : decode(bytes) }) else { return }
      let size = parts.flatMap(\.values).reduce(0) { $0 + $1.count }
      guard size <= remaining else { throw Failure.capacity }
      let app = text(q, 1)
      let name = text(q, 0)
      let preview = parts.first?[NSPasteboard.PasteboardType.string.rawValue]
        .map { String(decoding: $0.prefix(540), as: UTF8.self) } ?? name
      var item = Clip(parts: parts, title: String(preview.prefix(180)), source: app.isEmpty ? "外部导入" : app, size: size)
      if modern, sqlite3_column_type(q, 4) != SQLITE_NULL {
        item = Clip(created: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(q, 4)),
                    parts: parts, title: item.title, source: item.source, size: size)
      }
      if !name.isEmpty { item.nickname = String(name.prefix(80)) }
      let group = mapping[sqlite3_column_int64(q, 3)]
      item.boardID = group?.id
      item.pinned = item.boardID != nil
      guard (try? ClipArchive(entries: [item], boards: group.map { [$0] } ?? []).validate()) != nil else { return }
      remaining -= size
      clips.append(item)
    }
    guard !clips.isEmpty else { throw Failure.empty }
    let archive = ClipArchive(entries: clips, boards: boards)
    try archive.validate()
    return Self(archive: archive, skipped: count - clips.count, pinboardsOnly: modern)
  }

  static func decodePin(_ bytes: Data) -> [Clip.Part]? {
    guard bytes.first == 1, bytes.count > 1 else { return nil }
    var raw = Data(bytes.dropFirst())
    if !raw.starts(with: "bplist".utf8) && raw.first != 91 {
      let algorithm = raw.starts(with: "bvx".utf8) ? COMPRESSION_LZFSE : COMPRESSION_ZLIB
      var capacity = 4096
      while true {
        var buffer = Data(count: capacity)
        let length = raw.withUnsafeBytes { src in
          buffer.withUnsafeMutableBytes { dst in
            compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
              src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, algorithm)
          }
        }
        guard length > 0 else { return nil }
        if length < capacity { raw = buffer.prefix(length); break }
        guard capacity < 16 * 1024 * 1024 else { return nil }
        capacity *= 2
      }
    }
    struct Part: Decodable { let types: [String]; let dataByType: Clip.Part }
    guard let items = (try? PropertyListDecoder().decode([Part].self, from: raw))
      ?? (try? JSONDecoder().decode([Part].self, from: raw)),
      items.allSatisfy({ Clip.allowsTags($0.types) }) else { return nil }
    return supported(items.map(\.dataByType))
  }

  static func decode(_ bytes: Data, scope: ClipRecordingScope = ClipRecordingScope.active) -> [Clip.Part]? {
    guard let value = try? PropertyListSerialization.propertyList(from: bytes, format: nil) else { return nil }
    let decoded: Any?
    if (value as? [String: Any])?["$archiver"] as? String == "NSKeyedArchiver" {
      decoded = try? NSKeyedUnarchiver.unarchivedObject(
        ofClasses: [NSArray.self, NSDictionary.self, NSString.self, NSData.self], from: bytes)
    } else { decoded = value }
    guard let parts = (decoded as? [Clip.Part]) ?? (decoded as? Clip.Part).map({ [$0] }) else { return nil }
    return supported(parts, scope: scope)
  }

  private static func supported(_ parts: [Clip.Part], scope: ClipRecordingScope = ClipRecordingScope.active) -> [Clip.Part]? {
    guard (1...64).contains(parts.count) else { return nil }
    let allowed = Set(Clip.supported.map(\.rawValue))
    var result = [Clip.Part]()
    for part in parts {
      guard Clip.allowsTags(Array(part.keys), scope: scope) else { return nil }
      let values = part.filter { allowed.contains($0.key) }
      guard !values.isEmpty else { return nil }
      result.append(values)
    }
    return result
  }
}
