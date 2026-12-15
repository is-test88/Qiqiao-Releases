import AppKit
import Testing

@testable import Qiqiao

@MainActor private func withShelfActionDefaults(_ body: (UserDefaults) throws -> Void) throws {
  let suite = "test.shelf.actions." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  try body(defaults)
}

@MainActor @Test func shelfActionsShipWithSixStableIDsAndTwelveWorkingIcons() throws {
  try withShelfActionDefaults { defaults in
    let actions = ShelfActions(defaults: defaults)
    #expect(!actions.damaged && actions.ordered == ShelfAction.allCases)
    #expect(
      actions.ordered.map(\.id) == ["copy", "paths", "reveal", "duplicate", "zip", "preview"])
    #expect(actions.ordered.map(\.title) == ["复制文件", "复制路径", "访达显示", "复制到…", "压缩 ZIP…", "快速查看"])
    #expect(actions.favorites == [.paths, .duplicate, .zip])
    #expect(ShelfActions.symbols.count == 12 && Set(ShelfActions.symbols).count == 12)
    for action in actions.ordered {
      #expect(actions.symbol(action) == action.symbol)
      #expect(ShelfActions.symbols.contains(action.symbol))
    }
    for name in ShelfActions.symbols {
      #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil)
    }
    #expect(defaults.object(forKey: ShelfActions.key) == nil)
  }
}

@MainActor @Test func shelfActionsFavoritesStayInMenuOrderAndRoundTrip() throws {
  try withShelfActionDefaults { defaults in
    let actions = ShelfActions(defaults: defaults)
    actions.toggle(.copy)
    actions.toggle(.reveal)
    actions.toggle(.preview)
    #expect(actions.favorites == ShelfAction.allCases)
    let favorites = actions.favorites
    for (index, action) in favorites.enumerated() {
      let x = 94 + (CGFloat(index) - 2.5) * (ShelfActionStrip.width(6) + ShelfActionStrip.spacing(6))
      #expect(ShelfActionStrip.hit(CGPoint(x: x, y: 23), in: favorites) == action)
    }
    actions.toggle(.preview)
    actions.toggle(.reveal)
    actions.toggle(.duplicate)
    actions.move(.zip, by: Int.min)
    actions.move(.paths, by: Int.max)
    actions.move(.preview, by: -1)
    #expect(actions.ordered == [.zip, .copy, .reveal, .preview, .duplicate, .paths])
    #expect(actions.favorites == [.zip, .copy, .paths])
    actions.setSymbol("star", for: .zip)
    actions.setSymbol("not.available", for: .zip)
    let saved = ShelfActions(defaults: defaults)
    #expect(saved.ordered == actions.ordered && saved.favorites == actions.favorites)
    #expect(saved.symbol(.zip) == "star")
    saved.setSymbol(ShelfAction.zip.symbol, for: .zip)
    for action in saved.favorites { saved.toggle(action) }
    let empty = ShelfActions(defaults: defaults)
    #expect(
      empty.favorites.isEmpty && !empty.damaged && empty.symbol(.zip) == ShelfAction.zip.symbol)
    empty.reset()
    #expect(empty.favorites == [.paths, .duplicate, .zip] && empty.ordered == ShelfAction.allCases)
    #expect(defaults.object(forKey: ShelfActions.key) == nil)
  }
}

@MainActor @Test func shelfActionsKeepUnrecognizedIDsAndAppendNewCommands() throws {
  try withShelfActionDefaults { defaults in
    let old = Data(
      #"{"version":1,"ordered":["zip","future","copy"],"favorites":["future","zip"],"symbols":{"future":"new.icon","zip":"star"}}"#
        .utf8)
    defaults.set(old, forKey: ShelfActions.key)
    let actions = ShelfActions(defaults: defaults)
    #expect(
      !actions.damaged && actions.ordered == [.zip, .copy, .paths, .reveal, .duplicate, .preview])
    #expect(actions.favorites == [.zip] && actions.symbol(.zip) == "star")
    #expect(defaults.data(forKey: ShelfActions.key) == old)
    actions.move(.copy, by: -1)
    actions.toggle(.paths)
    actions.toggle(.copy)
    let data = try #require(defaults.data(forKey: ShelfActions.key))
    let document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(
      document["ordered"] as? [String] == [
        "copy", "future", "zip", "paths", "reveal", "duplicate", "preview",
      ])
    #expect((document["favorites"] as? [String])?.contains("future") == true)
    #expect((document["symbols"] as? [String: String])?["future"] == "new.icon")
    let restored = ShelfActions(defaults: defaults)
    #expect(restored.favorites == [.copy, .zip, .paths])
  }
}

@MainActor @Test func shelfActionsDamagedOrNewerPreferencesRequireExplicitReset() throws {
  try withShelfActionDefaults { defaults in
    defaults.set(true, forKey: "unrelated")
    for invalid in [
      Data(), Data(count: 65537),
      Data(#"{"version":1,"version":1,"ordered":[],"favorites":[],"symbols":{}}"#.utf8),
      Data(#"{"version":1,"ordered":[],"favorites":[],"symbols":{},"extra":1}"#.utf8),
      Data(#"{"version":2,"ordered":[],"favorites":[],"symbols":{}}"#.utf8),
      Data(#"{"version":1,"ordered":["copy","copy"],"favorites":[],"symbols":{}}"#.utf8),
      Data(#"{"version":1,"ordered":["copy"],"favorites":["copy","copy"],"symbols":{}}"#.utf8),
      Data(#"{"version":1,"ordered":["copy"],"favorites":["zip"],"symbols":{}}"#.utf8),
      Data(#"{"version":1,"ordered":["copy"],"favorites":[],"symbols":{"copy":"invalid"}}"#.utf8),
    ] {
      let stale = ShelfActions(defaults: defaults)
      defaults.set(invalid, forKey: ShelfActions.key)
      stale.toggle(.paths)
      #expect(stale.damaged && stale.favorites.isEmpty)
      let actions = ShelfActions(defaults: defaults)
      #expect(actions.damaged && actions.favorites.isEmpty)
      actions.move(.zip, by: -2)
      actions.setSymbol("star", for: .preview)
      actions.toggle(.preview)
      #expect(defaults.data(forKey: ShelfActions.key) == invalid)
      actions.reset()
      #expect(!actions.damaged && actions.favorites == [.paths, .duplicate, .zip])
    }
    defaults.set("bad", forKey: ShelfActions.key)
    #expect(ShelfActions(defaults: defaults).damaged)
    #expect(defaults.bool(forKey: "unrelated"))
  }
}

@MainActor @Test func shelfActionsReplaceOneFavoriteWithoutChangingMenuOrder() throws {
  try withShelfActionDefaults { defaults in
    let actions = ShelfActions(defaults: defaults)
    actions.replace(.duplicate, with: .copy)
    actions.replace(.paths, with: .zip)
    actions.replace(.duplicate, with: .preview)
    let saved = ShelfActions(defaults: defaults)
    #expect(saved.ordered == ShelfAction.allCases)
    #expect(saved.favorites == [.copy, .paths, .zip])
  }
}
