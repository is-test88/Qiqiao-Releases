#if VAULT_PROBE
  import Foundation

  enum VaultProbe {
    enum Failure: Error { case guardFailed, readback, unexpectedWrite, cleanup }
    static func run() async {
      do {
        guard CommandLine.arguments.count == 3,
          let id = UUID(uuidString: CommandLine.arguments[2]),
          Bundle.main.bundleIdentifier == "local.qiqiao.vaultprobe", ShelfLink.sandboxed
        else { throw Failure.guardFailed }
        let step = CommandLine.arguments[1]
        let name = "local.qiqiao.vaultprobe." + id.uuidString
        let root = URL.applicationSupportDirectory
        let historyLocation = VaultLocation(.history, root: root, bundle: name)
        let shelfLocation = VaultLocation(.shelf, root: root, bundle: name)
        let history = Vault(.history, location: historyLocation)
        let shelf = Vault(.shelf, location: shelfLocation)
        let folder = historyLocation.directory
        let file = folder.appendingPathComponent("临时样例.txt")
        let db = folder.appendingPathComponent("history.sqlite")
        let fm = FileManager.default
        let marker = "QIQIAO-SYNTHETIC-" + id.uuidString
        func removeProbeKey(_ kind: CollectionKind) throws {
          let key = folder.appendingPathComponent(kind.rawValue + ".local-key.v1")
          if fm.fileExists(atPath: key.path) { try fm.removeItem(at: key) }
        }
        switch step {
        case "write":
          guard !fm.fileExists(atPath: folder.path) else { throw Failure.guardFailed }
          let clip = Clip(
            parts: [["public.utf8-plain-text": Data(marker.utf8)]], title: marker, source: "test",
            size: marker.utf8.count)
          try await history.save(.init(clips: [clip]))
          try Data(marker.utf8).write(to: file)
          try await shelf.save(.init(files: [file]))
          guard try Data(contentsOf: db).range(of: Data(marker.utf8)) == nil else {
            throw Failure.readback
          }
        case "stale":
          guard let clips = try await history.load(), clips.clips.first?.pinned == false else {
            throw Failure.readback
          }
          FileHandle.standardOutput.write(Data("READY\n".utf8))
          guard readLine() == "resume" else { throw Failure.guardFailed }
          do {
            try await history.save(.init())
            throw Failure.unexpectedWrite
          } catch StoreError.changed {}
          do {
            try await history.remove()
            throw Failure.unexpectedWrite
          } catch StoreError.changed {}
          guard try await history.load()?.clips.first?.pinned == true else {
            throw Failure.readback
          }
        case "pin":
          guard var clips = try await history.load(), !clips.clips.isEmpty else {
            throw Failure.readback
          }
          clips.boards = [ClipBoard(name: "机密测试板", tint: .blue)]
          clips.clips[0].boardID = clips.boards[0].id
          clips.clips[0].pinned = true
          try await history.save(clips)
        case "restore":
          let clips = try await history.load()
          let files = try await shelf.load()
          guard clips?.clips.first?.pinned == true, clips?.clips.first?.title == marker,
            clips?.boards.first?.name == "机密测试板",
            clips?.clips.first?.boardID == clips?.boards.first?.id,
            files?.missing.isEmpty == true,
            let ref = files?.files.first, try Data(contentsOf: ref) == Data(marker.utf8)
          else { throw Failure.readback }
          try removeProbeKey(.history)
        case "missing-key":
          let before = try Data(contentsOf: db)
          do {
            _ = try await history.load()
            throw Failure.unexpectedWrite
          } catch StoreError.key {}
          do {
            try await history.save(.init())
            throw Failure.unexpectedWrite
          } catch StoreError.damaged {}
          guard try Data(contentsOf: db) == before, try await shelf.load()?.files.count == 1 else {
            throw Failure.readback
          }
        case "cleanup":
          for kind in CollectionKind.allCases { try removeProbeKey(kind) }
          if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        default: throw Failure.guardFailed
        }
        print("vault probe", step, "OK")
        exit(0)
      } catch {
        print("vault probe failed", error)
        exit(1)
      }
    }
  }
#endif
