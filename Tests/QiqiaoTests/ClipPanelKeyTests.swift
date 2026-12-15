import SwiftUI
import Testing

@testable import Qiqiao

struct ClipPanelKeyTests {
  private func resolve(
    _ key: KeyEquivalent, _ modifiers: EventModifiers, quick: Bool = false, repeating: Bool = false
  ) -> ClipPanelKey? {
    ClipPanelKey.resolve(key, modifiers: modifiers, repeating: repeating, quick: quick)
  }

  @Test func digitsAreOneBasedAndZeroAlwaysReturnsToAllBoards() {
    for quick in [false, true] {
      #expect(resolve("0", .command, quick: quick) == .board(0))
      #expect(resolve("0", [.command, .shift], quick: quick) == nil)
      #expect(resolve(")", [.command, .shift], quick: quick) == nil)
    }
    for (index, symbol) in "!@#$%^&*(".enumerated() {
      let number = index + 1
      let digit = KeyEquivalent(Character(String(number)))
      #expect(resolve(digit, .command) == .board(number))
      #expect(resolve(digit, .command, quick: true) == .quick(number, plain: false))
      #expect(resolve(KeyEquivalent(symbol), .command, quick: true) == nil)
      for key in [digit, KeyEquivalent(symbol)] {
        #expect(resolve(key, [.command, .shift]) == nil)
        #expect(resolve(key, [.command, .shift], quick: true) == .quick(number, plain: true))
        #expect(resolve(key, [.command, .shift], quick: true, repeating: true) == nil)
      }
    }
  }

  @Test func onlyArrowsAcceptTheSystemNumericPadFlag() {
    let arrows: [(KeyEquivalent, ClipPanelKey)] = [
      (.leftArrow, .stepBoard(-1)), (.rightArrow, .stepBoard(1)),
      (.upArrow, .edge(false)), (.downArrow, .edge(true)),
    ]
    for (key, expected) in arrows {
      for quick in [false, true] {
        #expect(resolve(key, .command, quick: quick) == expected)
        #expect(resolve(key, [.command, .numericPad], quick: quick) == expected)
        #expect(resolve(key, [.command, .numericPad], quick: quick, repeating: true) == nil)
        #expect(resolve(key, [.command, .numericPad, .shift], quick: quick) == nil)
        #expect(resolve(key, .numericPad, quick: quick) == nil)
      }
    }
  }

  @Test func panelCommandsNeverRepeatOrSwallowUnrelatedShortcuts() {
    let commands: [(KeyEquivalent, EventModifiers, ClipPanelKey)] = [
      ("[", .command, .stepBoard(-1)), ("]", .command, .stepBoard(1)),
      ("0", .command, .board(0)), ("e", .command, .edit), ("E", .command, .edit),
      ("a", .command, .selectAll), ("t", .command, .pause),
      ("n", [.shift, .command], .newBoard), ("N", [.shift, .command], .newBoard),
      (.delete, [], .remove),
    ]
    for quick in [false, true] {
      for (key, flags, expected) in commands {
        #expect(resolve(key, flags, quick: quick) == expected)
        #expect(resolve(key, flags, quick: quick, repeating: true) == nil)
        for extra in [EventModifiers.control, .option, .numericPad, .capsLock] {
          #expect(resolve(key, flags.union(extra), quick: quick) == nil)
        }
      }
      let ignored: [KeyEquivalent] = ["n", "c", "v", "中", "１", "①", "1️⃣", .space, .delete, .return]
      for key in ignored {
        #expect(resolve(key, .command, quick: quick) == nil)
      }
      let shifted: [KeyEquivalent] = ["[", "]", "a", "e", "t", "0", "中", "１", .delete]
      for key in shifted {
        #expect(resolve(key, [.command, .shift], quick: quick) == nil)
      }
      let plain: [KeyEquivalent] = ["1", "n", "[", .deleteForward, .space, .return, .escape]
      for key in plain {
        #expect(resolve(key, [], quick: quick) == nil)
      }
      #expect(resolve("1", [.command, .numericPad], quick: quick) == nil)
      #expect(resolve("1", [.command, .control], quick: quick) == nil)
      #expect(resolve("1", [.command, .option], quick: quick) == nil)
    }
  }

  @Test func quickPasteIsOptInAndRejectsCoercedBooleans() throws {
    let suite = "test.clipPanelKeys." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = "clip.quick.v1"
    #expect(!ClipPanelKey.quickEnabled(defaults))
    #expect(defaults.object(forKey: key) == nil)
    for value: Any in ["true", Data([1]), 1.0, 1, 0] {
      defaults.removeObject(forKey: key)
      defaults.set(value, forKey: key)
      #expect(!ClipPanelKey.quickEnabled(defaults))
      #expect(defaults.object(forKey: key) != nil)
      ClipPanelKey.saveQuick(true, to: defaults)
      #expect(ClipPanelKey.quickEnabled(defaults))
      ClipPanelKey.saveQuick(false, to: defaults)
      #expect(!ClipPanelKey.quickEnabled(defaults))
    }
  }
}
