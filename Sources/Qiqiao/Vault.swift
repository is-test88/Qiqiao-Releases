import CryptoKit
import Foundation
import SQLite3

enum CollectionKind: String, CaseIterable, Sendable {
  case history, shelf
  var title: String { self == .history ? "剪贴板历史" : "暂存架引用" }
}

struct LibrarySnapshot: Sendable {
  var clips: [Clip] = []
  var boards: [ClipBoard] = []
  var files: [URL] = []
  var missing: Set<URL> = []
  var accesses: [URL: ShelfAccess] = [:]
  var refreshBookmarks = false
  var layout: ShelfLayout? = nil
  // In-memory only. Reauthorizing the same path must invalidate bookmark reuse.
  var fileRevision: UUID? = nil
}
enum StoreError: Error { case key, damaged, write, incompatible, changed }

struct VaultLocation: Sendable {
  let directory: URL
  init(
    _ kind: CollectionKind, root: URL = .applicationSupportDirectory,
    bundle: String = Bundle.main.bundleIdentifier ?? "local.qiqiao.preview"
  ) {
    let preview = "local.qiqiao.preview"
    let legacy = root.appendingPathComponent(preview, isDirectory: true).appendingPathComponent(
      kind.rawValue + ".sqlite")
    let current = root.appendingPathComponent(bundle, isDirectory: true).appendingPathComponent(
      kind.rawValue + ".sqlite")
    // Only the original sandbox test bundle ever wrote archives under the preview name.
    let oldProbe =
      bundle == "local.qiqiao.sandboxprobe" && !FileManager.default.fileExists(atPath: current.path)
      && FileManager.default.fileExists(atPath: legacy.path)
    let namespace = oldProbe ? preview : bundle
    directory = root.appendingPathComponent(namespace, isDirectory: true)
  }
}

// Each module has an independent DB. Row IDs, ordering and the presence of metadata are in the clear.
actor Vault {
  let directory: URL
  let kind: CollectionKind
  private var key: SymmetricKey?
  private static let payloadBudget = 96 * 1024 * 1024
  private static let contentBudget = 64 * 1024 * 1024
  // Even the default shelf needs an authenticated list in v3. A missing last
  // row would otherwise be indistinguishable from an intentional removal.
  private struct ContentManifest: Codable {
    let files: [URL]
    let layout: ShelfLayout?
  }
  private struct Stamp: Equatable {
    let pinned: Bool
    let date: Date?
    let ordinal: Int
    var boardID: UUID? = nil
    var nickname: String? = nil
    var explicitStar: Bool? = nil
  }
  private var known: [String: Stamp] = [:]
  private var links: [URL: ShelfLink] = [:]
  private struct ShelfRows {
    struct Scope { weak var access: ShelfAccess? }
    let files: [URL]
    let missing: Set<URL>
    let scopes: [URL: Scope]
    let layout: ShelfLayout?
    let revision: UUID?

    init(_ snapshot: LibrarySnapshot) {
      files = snapshot.files
      missing = snapshot.missing
      scopes = snapshot.accesses.mapValues { Scope(access: $0) }
      layout = snapshot.layout
      revision = snapshot.fileRevision
    }

    func canReuse(for next: LibrarySnapshot) -> Bool {
      !next.refreshBookmarks && revision == next.fileRevision && layout != next.layout
        && files == next.files && missing == next.missing && scopes.count == next.accesses.count
        && next.accesses.allSatisfy { scopes[$0.key]?.access === $0.value }
    }
  }
  private var shelfRows: ShelfRows?
  private var ready = false
  private var observedEmpty = false
  private var revision: VaultRevision?
  private var file: URL { directory.appendingPathComponent(kind.rawValue + ".sqlite") }
  init(
    _ kind: CollectionKind, directory: URL? = nil, testKey: SymmetricKey? = nil,
    location: VaultLocation? = nil
  ) {
    let target = location ?? VaultLocation(kind)
    self.kind = kind
    self.directory = directory ?? target.directory
    self.key = testKey
  }
  private func database<T>(create: Bool, _ body: (OpaquePointer, Int32) throws -> T) throws -> T {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
    guard sqlite3_open_v2(file.path, &db, flags, nil) == SQLITE_OK, let db else {
      throw StoreError.write
    }
    try execute(db, "PRAGMA secure_delete=ON; PRAGMA synchronous=FULL;")
    if create {
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
      try execute(
        db,
        "CREATE TABLE entries(id TEXT PRIMARY KEY, ordinal INTEGER NOT NULL, payload BLOB NOT NULL); PRAGMA user_version=1;"
      )
    }
    guard
      sqlite3_exec(db, "SELECT id,ordinal,payload FROM entries LIMIT 0", nil, nil, nil) == SQLITE_OK
    else { throw StoreError.damaged }
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil) == SQLITE_OK,
      sqlite3_step(stmt) == SQLITE_ROW
    else { throw StoreError.incompatible }
    let version = sqlite3_column_int(stmt, 0)
    guard (1...3).contains(version) else {
      throw StoreError.incompatible
    }
    sqlite3_reset(stmt)
    return try body(db, version)
  }
  private func execute(_ db: OpaquePointer, _ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw StoreError.write }
  }

  // SQLite increments this connection's data_version when another connection
  // commits. A rollback of our own pages must leave it unchanged.
  private static func dataVersion(_ db: OpaquePointer) -> Int64? {
    var query: OpaquePointer?
    defer { sqlite3_finalize(query) }
    guard sqlite3_prepare_v2(db, "PRAGMA data_version", -1, &query, nil) == SQLITE_OK,
      sqlite3_step(query) == SQLITE_ROW else { return nil }
    return sqlite3_column_int64(query, 0)
  }

  // When there may not be room for a new archive and its rollback journal,
  // keep a bounded, in-memory proof of the original file. A hot-journal
  // recovery can itself advance SQLite's data_version. Use a separate file
  // descriptor only outside the SQLite connection's lifetime (POSIX locks).
  private func lowSpaceDigest(_ current: VaultRevision?) -> Data? {
    guard let current, current.size <= Self.payloadBudget * 3 else { return nil }
    let fd = open(directory.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    guard LocalStorage.hasSpace(on: fd, for: Int(current.size) + Self.payloadBudget) == false,
      !FileManager.default.fileExists(atPath: file.path + "-wal"),
      !FileManager.default.fileExists(atPath: file.path + "-journal") else { return nil }
    return try? ShelfFiles.digest(of: file)
  }

  private func recoverFailedWrite(_ db: OpaquePointer, original: VaultRevision?, dataVersion: Int64?,
                                  fullVolume: inout VaultRevision?) {
    // BEGIN succeeded and COMMIT did not. SQLite can already have rolled
    // the transaction back (e.g. SQLITE_FULL or a ROLLBACK constraint).
    // Issuing ROLLBACK again in that case would itself be an error.
    let full = sqlite3_errcode(db) == SQLITE_FULL
    var spilled: Int32 = 0, unused: Int32 = 0
    let status = sqlite3_db_status(db, SQLITE_DBSTATUS_CACHE_SPILL, &spilled, &unused, 0)
    if sqlite3_get_autocommit(db) == 0 {
      guard sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK else { return }
    }
    // A spill and its restoration change ctime even when not one byte
    // changed. Refresh only after a successful rollback under our file lock,
    // for the same database and with no intervening external commit.
    // Re-enter SQLite before reading the filesystem. After a full volume
    // the journal may still need to restore the original page count.
    guard status == SQLITE_OK, spilled > 0, let original, let dataVersion,
      let recoveredVersion = Self.dataVersion(db),
      let restored = try? VaultRevision.read(file),
      restored.device == original.device, restored.inode == original.inode, restored.size == original.size else { return }
    if recoveredVersion == dataVersion { revision = restored }
    else if full { fullVolume = restored }
  }
  // Bind v3 shelf rows to their format. Even after a header downgrade, an
  // older reader must never decode content as a regular, missing bookmark.
  private func aad(_ id: String, contentArchive: Bool) -> Data {
    let prefix = contentArchive ? "v3/" : "v1/"
    return Data((prefix + kind.rawValue + "/" + id).utf8)
  }
  func load(now: Date = Date()) throws -> LibrarySnapshot? {
    ready = false
    known = [:]
    links = [:]
    shelfRows = nil
    revision = nil
    observedEmpty = false
    guard try VaultRevision.read(file) != nil else {
      observedEmpty = true
      return nil
    }
    return try VaultRevision.synchronized(file) {
      guard try VaultRevision.read(file) != nil else {
        observedEmpty = true
        return nil
      }
      return try loadLocked(now: now)
    }
  }

  private static let inlineBudget = 8 << 20

  private static func payloadSize(_ db: OpaquePointer) throws -> Int {
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, "SELECT IFNULL(SUM(length(payload)),0) FROM entries",
            -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW
    else { throw StoreError.damaged }
    return Int(sqlite3_column_int64(statement, 0))
  }

  // The entries table has a rowid on every supported version. SQLite
  // sorts the entire projection. For large stores, sort only metadata and
  // read each encrypted BLOB in the same snapshot while its row is current.
  private func readEntries(_ db: OpaquePointer, key: SymmetricKey, version: Int32, bytes: Int,
                           visit: (String, Int64, Data) throws -> Void) throws {
    guard (0...Self.payloadBudget).contains(bytes) else { throw StoreError.damaged }
    let inline = bytes <= Self.inlineBudget
    let last = inline ? "payload" : "rowid"
    var order: OpaquePointer?
    defer { sqlite3_finalize(order) }
    let sql = "SELECT id,ordinal,length(payload),\(last) FROM entries ORDER BY ordinal"
    guard sqlite3_prepare_v2(db, sql, -1, &order, nil) == SQLITE_OK else { throw StoreError.damaged }
    var total = 0
    while true {
      let state = sqlite3_step(order)
      if state == SQLITE_DONE { break }
      guard state == SQLITE_ROW, let name = sqlite3_column_text(order, 0),
        sqlite3_column_type(order, 1) == SQLITE_INTEGER,
        sqlite3_column_type(order, 3) == (inline ? SQLITE_BLOB : SQLITE_INTEGER)
      else { throw StoreError.damaged }
      let id = String(cString: name)
      let size = Int(sqlite3_column_int64(order, 2))
      guard id.utf8.count == Int(sqlite3_column_bytes(order, 0)),
        UUID(uuidString: id)?.uuidString == id || (kind == .history && version == 3 && id == "boards")
          || (kind == .shelf && version >= 2 && id == "layout"),
        size > 0, size <= bytes - total else { throw StoreError.damaged }
      total += size
      func read() throws -> Data {
        if inline {
          guard let data = sqlite3_column_blob(order, 3), sqlite3_column_bytes(order, 3) == size
          else { throw StoreError.damaged }
          return Data(bytes: data, count: size)
        }
        var blob: OpaquePointer?
        guard sqlite3_blob_open(db, "main", "entries", "payload", sqlite3_column_int64(order, 3), 0,
                &blob) == SQLITE_OK else { throw StoreError.damaged }
        defer { sqlite3_blob_close(blob) }
        guard sqlite3_blob_bytes(blob) == size else { throw StoreError.damaged }
        var data = Data(count: size)
        try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
          guard sqlite3_blob_read(blob, buffer.baseAddress, Int32(size), 0) == SQLITE_OK
          else { throw StoreError.damaged }
        }
        return data
      }
      let payload = try AES.GCM.open(
        AES.GCM.SealedBox(combined: read()), using: key,
        authenticating: aad(id, contentArchive: kind == .shelf && version == 3))
      try visit(id, sqlite3_column_int64(order, 1), payload)
    }
    guard total == bytes else { throw StoreError.damaged }
  }

  private func loadLocked(now: Date) throws -> LibrarySnapshot? {
    let k = try key ?? LocalStorage(directory: directory).key(kind.rawValue, create: false)
    key = k
    var out = LibrarySnapshot()
    var upgrade = false
    try database(create: false) { db, version in
      var shelfRows = [ShelfLink]()
      var manifest: ContentManifest?
      var canonicalOrder = true
      let decoder = PropertyListDecoder()
      // Pin one snapshot for the size check, the ordering and each BLOB.
      try execute(db, "BEGIN")
      try readEntries(db, key: k, version: version, bytes: Self.payloadSize(db)) { id, position, payload in
        if kind == .history {
          if id == "boards" {
            out.boards = try decoder.decode([ClipBoard].self, from: payload)
            known[id] = Stamp(pinned: false, date: nil, ordinal: 0)
            return
          }
          let clip = try decoder.decode(Clip.self, from: payload)
          guard Self.valid(clip, id: id) else { throw StoreError.damaged }
          known[id] = Stamp(
            pinned: clip.pinned, date: clip.created,
            ordinal: Int(position), boardID: clip.boardID, nickname: clip.nickname, explicitStar: clip.explicitStar)
          if !clip.expired(at: now) {
            out.clips.append(clip)
            if version == 1 && out.clips.count > 100 { upgrade = true }
          }
        } else {
          let ordinal = Int(position)
          known[id] = Stamp(pinned: false, date: nil, ordinal: ordinal)
          if id == "layout" {
            if version == 3 {
              guard ordinal == -1 else { throw StoreError.damaged }
              manifest = try decoder.decode(ContentManifest.self, from: payload)
              out.layout = manifest?.layout
            } else {
              out.layout = try decoder.decode(ShelfLayout.self, from: payload)
            }
          } else {
            let link = try decoder.decode(ShelfLink.self, from: payload)
            guard link.url.isFileURL, !ShelfPromiseDirectory.contains(link.url),
              version == 1 || ordinal == shelfRows.count
            else {
              throw StoreError.damaged
            }
            if link.content != nil {
              guard version == 3, link.bookmark == nil, link.scoped == nil else {
                throw StoreError.damaged
              }
            }
            if ordinal != shelfRows.count { canonicalOrder = false }
            shelfRows.append(link)
          }
        }
      }
      try execute(db, "COMMIT")
      if kind == .history {
        guard (version == 3) == !out.boards.isEmpty, ClipBoard.valid(out.boards, entries: out.clips)
        else { throw StoreError.damaged }
        upgrade = upgrade || known.count != out.clips.count + (out.boards.isEmpty ? 0 : 1)
      } else {
        // Validate the archived order before a bookmark can move or merge rows.
        let files = shelfRows.map(\.url)
        if version == 3 {
          guard manifest?.files == files, Set(files).count == files.count,
            shelfRows.contains(where: { $0.content != nil })
          else { throw StoreError.damaged }
        }
        if version == 2 || out.layout != nil {
          guard let layout = out.layout, ShelfLayout.valid(layout, files: files)
          else { throw StoreError.damaged }
        }
        var moved = [URL: URL]()
        var remaining = Self.contentBudget
        var restored = [URL: ShelfLink]()
        for link in shelfRows {
          if let content = link.content {
            // The archived URL is only a layout key. Never open it or resolve
            // a bookmark for a previous session's ephemeral file.
            let item = try ShelfAccess.materialize(content)
            remaining -= item.access.contentBytes
            guard remaining >= 0, restored[item.url] == nil else { throw StoreError.damaged }
            moved[link.url] = item.url
            out.files.append(item.url)
            out.accesses[item.url] = item.access
            restored[item.url] = link
            continue
          }
          let resolved = link.resolve()
          let url = resolved?.url ?? link.url
          // A bookmark can follow an ordinary file moved into a session directory.
          guard !ShelfLink.referencesPromise(url) else { throw StoreError.damaged }
          if url != link.url {
            moved[link.url] = url
            out.refreshBookmarks = true
          }
          guard restored[url]?.content == nil else { throw StoreError.damaged }
          if restored[url] == nil { out.files.append(url) }
          if let resolved {
            out.missing.remove(url)
            if let access = resolved.access { out.accesses[url] = access }
            if resolved.refresh { out.refreshBookmarks = true }
          } else if restored[url] == nil {
            out.missing.insert(url)
          } else {
            continue
          }
          restored[url] = link
        }
        links = restored
        if !moved.isEmpty { out.layout?.remap(moved) }
        out.fileRevision = UUID()
        // Legacy duplicates, stale bookmarks and old non-contiguous ordinals must
        // be rewritten before a v2 layout can refer to these rows.
        if canonicalOrder, !out.refreshBookmarks, shelfRows.count == out.files.count {
          self.shelfRows = ShelfRows(out)
        }
      }
    }
    revision = try VaultRevision.read(file)
    ready = true
    if kind == .history && upgrade { try saveLocked(out) }
    return out
  }
  private static func valid(_ clip: Clip, id: String) -> Bool {
    guard clip.validNickname, clip.boardID == nil || clip.pinned, clip.id.uuidString == id,
      clip.size >= 0, clip.size <= 16 * 1024 * 1024 else { return false }
    return clip.contentKey.validForArchive
  }

  // Migration can supply an existing ID and timestamp for different content.
  // Read even the rows skipped by Stamp, on the same connection before COMMIT.
  private func verifyHistory(_ snapshot: LibrarySnapshot, db: OpaquePointer, key: SymmetricKey,
                             version: Int32, bytes: Int) throws {
    let decoder = PropertyListDecoder()
    var index = 0
    var sawBoards = false
    var lastOrdinal: Int64?
    try readEntries(db, key: key, version: version, bytes: bytes) { id, ordinal, payload in
      if id == "boards" {
        guard !sawBoards, !snapshot.boards.isEmpty, ordinal == 0,
          try decoder.decode([ClipBoard].self, from: payload) == snapshot.boards
        else { throw StoreError.write }
        sawBoards = true
        return
      }
      guard index < snapshot.clips.count, lastOrdinal.map({ $0 < ordinal }) ?? true
      else { throw StoreError.write }
      let expected = snapshot.clips[index]
      let clip = try decoder.decode(Clip.self, from: payload)
      guard Self.valid(clip, id: id), clip.id == expected.id, clip.created == expected.created,
        clip.explicitStar == expected.explicitStar, clip.nickname == expected.nickname,
        clip.contentKey == expected.contentKey, clip.title == expected.title, clip.source == expected.source,
        clip.size == expected.size, clip.pinned == expected.pinned, clip.boardID == expected.boardID
      else { throw StoreError.write }
      lastOrdinal = ordinal
      index += 1
    }
    guard index == snapshot.clips.count, sawBoards == !snapshot.boards.isEmpty
    else { throw StoreError.write }
  }

  func saveVerifiedHistory(_ snapshot: LibrarySnapshot) throws {
    guard kind == .history else { throw StoreError.write }
    try save(snapshot, verify: true)
  }
  func save(_ snapshot: LibrarySnapshot) throws {
    try save(snapshot, verify: false)
  }
  private func save(_ snapshot: LibrarySnapshot, verify: Bool) throws {
    defer { withExtendedLifetime(snapshot.accesses) {} }
    if !ready {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    try VaultRevision.synchronized(file) { try saveLocked(snapshot, verify: verify) }
  }
  private func saveLocked(_ snapshot: LibrarySnapshot, verify: Bool = false) throws {
    guard ClipBoard.valid(snapshot.boards, entries: snapshot.clips) else { throw StoreError.write }
    if let layout = snapshot.layout {
      guard kind == .shelf, ShelfLayout.valid(layout, files: snapshot.files) else {
        throw StoreError.write
      }
    }
    var hasContent = false
    if kind == .shelf {
      var remaining = Self.contentBudget
      for url in snapshot.files {
        guard snapshot.accesses[url]?.isPromised != true, !ShelfLink.referencesPromise(url)
        else { throw StoreError.write }
        if let access = snapshot.accesses[url], access.content != nil {
          guard url.isFileURL, access.owns(url), access.contentBytes <= remaining else {
            throw StoreError.write
          }
          remaining -= access.contentBytes
          hasContent = true
        } else if links[url]?.content != nil {
          // Losing the grant must not turn an embedded item into a temporary bookmark.
          throw StoreError.write
        }
      }
      if hasContent && Set(snapshot.files).count != snapshot.files.count { throw StoreError.write }
    }
    let fm = FileManager.default
    let current = try VaultRevision.read(file)
    if ready {
      guard current == revision, current != nil else { throw StoreError.changed }
    } else if current != nil {
      throw observedEmpty ? StoreError.changed : StoreError.damaged
    }
    let create = current == nil
    let k = try key ?? LocalStorage(directory: directory).key(kind.rawValue, create: create)
    key = k
    let previous = known
    let reuse = !create && ready && shelfRows?.canReuse(for: snapshot) == true
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    let before = lowSpaceDigest(current)
    var fullVolume: VaultRevision?
    do {
      let (updated, newLinks) = try database(create: create) { db, version in
        var updated: [String: Stamp] = [:]
        var newLinks: [URL: ShelfLink] = [:]
        // Spill encrypted dirty pages inside the existing transaction.
        // Keep the journal and FULL synchronization in force throughout.
        try execute(db, "PRAGMA cache_size=-512; PRAGMA cache_spill=ON; BEGIN IMMEDIATE")
        let dataVersion = Self.dataVersion(db)
        var committed = false
        defer {
          if !committed {
            recoverFailedWrite(db, original: current, dataVersion: dataVersion, fullVolume: &fullVolume)
          }
        }
        if !create, try VaultRevision.read(file) != current { throw StoreError.changed }
        func store<T: Encodable>(_ value: T, id: UUID?, index: Int, pinned: Bool) throws {
          let name = id?.uuidString ?? (kind == .history ? "boards" : "layout")
          let stamp = Stamp(
            pinned: pinned, date: (value as? Clip)?.created, ordinal: index,
            boardID: (value as? Clip)?.boardID, nickname: (value as? Clip)?.nickname,
            explicitStar: (value as? Clip)?.explicitStar)
          updated[name] = stamp
          if id != nil, !create, let old = previous[name], old.date == stamp.date,
            old.pinned == stamp.pinned, old.boardID == stamp.boardID, old.nickname == stamp.nickname,
            old.explicitStar == stamp.explicitStar
          {
            if old.ordinal == index { return }
            try execute(db, "UPDATE entries SET ordinal=\(index) WHERE id='\(name)'")
            guard sqlite3_changes(db) == 1 else { throw StoreError.write }
            return
          }
          let data = try encoder.encode(value)
          guard let sealed = try AES.GCM.seal(
            data, using: k, authenticating: aad(name, contentArchive: hasContent)
          ).combined
          else { throw StoreError.write }
          var stmt: OpaquePointer?
          defer { sqlite3_finalize(stmt) }
          guard
            sqlite3_prepare_v2(
              db, "INSERT OR REPLACE INTO entries VALUES ('\(name)',\(index),?)", -1, &stmt, nil)
              == SQLITE_OK
          else { throw StoreError.write }
          guard sealed.count <= Self.payloadBudget else { throw StoreError.write }
          if sealed.count < 1 << 20 {
            try sealed.withUnsafeBytes { buf in
              defer { sqlite3_clear_bindings(stmt) }
              guard sqlite3_bind_blob(stmt, 1, buf.baseAddress, Int32(buf.count), nil) == SQLITE_OK,
                sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.write }
            }
          } else {
            // Reserve inside the uncommitted row, avoiding another whole
            // BLOB in the insert VM. A failed write or close rolls back.
            guard sqlite3_bind_zeroblob(stmt, 1, Int32(sealed.count)) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw StoreError.write }
            var blob: OpaquePointer?
            guard sqlite3_blob_open(db, "main", "entries", "payload", sqlite3_last_insert_rowid(db),
                    1, &blob) == SQLITE_OK else { throw StoreError.write }
            let written = sqlite3_blob_bytes(blob) == sealed.count && sealed.withUnsafeBytes {
              sqlite3_blob_write(blob, $0.baseAddress, Int32($0.count), 0) == SQLITE_OK
            }
            guard sqlite3_blob_close(blob) == SQLITE_OK, written else { throw StoreError.write }
          }
        }
        if kind == .history {
          // Keep ordinals for the longest still-ordered suffix. Inserting or
          // recopying at the front then writes one row, even in a large archive.
          if !snapshot.boards.isEmpty {
            try store(snapshot.boards, id: nil, index: 0, pinned: false)
          }
          let items = snapshot.clips
          var split = items.count
          var first = Int.max
          while split > 0, let old = previous[items[split - 1].id.uuidString],
            old.ordinal < first
          {
            first = old.ordinal
            split -= 1
          }
          if split == items.count || first < Int.min + split {
            split = items.count
            first = split
          }
          for (i, item) in items.enumerated() {
            let ordinal = i < split ? first - (split - i) : previous[item.id.uuidString]!.ordinal
            try store(item, id: item.id, index: ordinal, pinned: item.pinned)
          }
        } else {
          if reuse {
            updated = previous
            updated.removeValue(forKey: "layout")
            newLinks = links
          } else {
            for (i, url) in snapshot.files.enumerated() {
              let link: ShelfLink
              if let content = snapshot.accesses[url]?.content {
                link = ShelfLink(url: url, bookmark: nil, scoped: nil, content: content)
              } else if snapshot.missing.contains(url) {
                // A replacement may already occupy this path. Only a prior bookmark
                // can follow the original until the user explicitly locates it.
                let old = links[url]
                link = ShelfLink(url: url, bookmark: old?.bookmark, scoped: old?.scoped)
              } else {
                link = try ShelfLink.make(url)
              }
              try store(link, id: UUID(), index: i, pinned: false)
              newLinks[url] = link
            }
          }
          if hasContent {
            // Metadata-only edits reuse encrypted rows. Map materialized paths
            // back to their stored keys without rewriting the embedded bytes.
            var layout = snapshot.layout
            if reuse { layout?.remap(newLinks.mapValues(\.url)) }
            let files = snapshot.files.map { newLinks[$0]?.url ?? $0 }
            try store(ContentManifest(files: files, layout: layout), id: nil, index: -1, pinned: false)
          } else if let layout = snapshot.layout {
            try store(layout, id: nil, index: -1, pinned: false)
          }
        }
        for name in known.keys where updated[name] == nil {
          try execute(db, "DELETE FROM entries WHERE id='\(name)'")
        }
        // Never commit an archive that would exceed our own restore limit.
        guard let bytes = try? Self.payloadSize(db), (0...Self.payloadBudget).contains(bytes)
        else { throw StoreError.write }
        // Old builds cap the list at 100 and silently evict the rest on insert.
        // A v2 history keeps the same encrypted records but blocks v1-only readers.
        let required: Int32
        if kind == .history {
          required = !snapshot.boards.isEmpty ? 3 : snapshot.clips.count > 100 ? 2 : 1
        } else {
          required = hasContent ? 3 : snapshot.layout == nil ? 1 : 2
        }
        if version != required { try execute(db, "PRAGMA user_version=\(required)") }
        if verify {
          do { try verifyHistory(snapshot, db: db, key: k, version: required, bytes: bytes) }
          catch { throw StoreError.write }
        }
        try execute(db, "COMMIT")
        committed = true
        return (updated, newLinks)
      }
      known = updated
      links = newLinks
      if kind == .shelf {
        shelfRows = links.count == snapshot.files.count ? ShelfRows(snapshot) : nil
      }
      ready = true
    } catch {
      if create { try? fm.removeItem(at: file) }
      if let fullVolume, let before,
        !fm.fileExists(atPath: file.path + "-wal"), !fm.fileExists(atPath: file.path + "-journal"),
        (try? ShelfFiles.digest(of: file)) == before, (try? VaultRevision.read(file)) == fullVolume {
        revision = fullVolume
      }
      throw error
    }
    revision = try VaultRevision.read(file)
  }
  func remove() throws {
    let existing = try VaultRevision.read(file)
    if ready || existing != nil {
      try VaultRevision.synchronized(file) {
        guard ready, let revision, try VaultRevision.read(file) == revision else {
          throw StoreError.changed
        }
        try FileManager.default.removeItem(at: file)
      }
    }
    revision = nil
    observedEmpty = true
    known = [:]
    links = [:]
    shelfRows = nil
    ready = false
  }
}
