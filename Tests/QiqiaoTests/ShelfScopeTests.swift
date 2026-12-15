import Foundation
import Testing

@testable import Qiqiao

@Test func shelfPreviewFollowsExplicitTarget() {
  let items = ["a", "b", "c"].map { URL(fileURLWithPath: "/tmp/" + $0) }
  var shelf = Shelf(urls: items)
  var preview = ShelfPreview()
  preview.open(items[2], in: shelf, selection: [items[0]])
  #expect(preview.current == items[2] && preview.urls == [items[2]])
  preview.open(items[2], in: shelf, selection: [items[0], items[2]])
  #expect(preview.urls == [items[0], items[2]])
  shelf.missing.insert(items[0])
  preview.reconcile(shelf)
  #expect(preview.urls == [items[2]])
  shelf.urls.removeLast()
  preview.reconcile(shelf)
  #expect(preview.current == nil && preview.urls.isEmpty)
}

@Test func shelfRemovalCannotExpandAfterConfirmationOpens() {
  let items = ["a", "b", "c"].map { URL(fileURLWithPath: "/tmp/" + $0) }
  var shelf = Shelf(urls: Array(items.prefix(2)), missing: [items[0]])
  let clear = ShelfRemoval(shelf, selection: [])
  shelf.urls.append(items[2])
  clear.apply(to: &shelf)
  #expect(shelf.urls == [items[2]] && shelf.missing.isEmpty)
  let stale = ShelfRemoval(shelf, selection: [items[1]])
  stale.apply(to: &shelf)
  #expect(shelf.urls == [items[2]])
}
