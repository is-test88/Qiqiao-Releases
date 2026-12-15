import Testing
@testable import Qiqiao

@Test func barGroupActionOnlyOffersDistinctChanges() {
  func actions(_ mode: DividerMode, normal: Bool = true, hidden: Bool = false,
               hiding: Bool = false, seconds: Int = 0, timed: Bool = false) -> [BarGroupAction] {
    BarGroupAction.available(mode: mode, normal: normal, hidden: hidden,
      hidingPrivate: hiding, seconds: seconds, willAutoCollapse: timed)
  }
  #expect(actions(.off).isEmpty)
  #expect(actions(.expanded, normal: false).isEmpty)
  #expect(actions(.expanded) == [.collapse])
  #expect(actions(.collapsed) == [.reveal])
  #expect(actions(.collapsed, seconds: 3) == [.reveal, .restore])
  #expect(actions(.expanded, seconds: 3, timed: true) == [.collapse, .restore])
  #expect(actions(.expanded, seconds: 3) == [.collapse])
  #expect(actions(.expanded, normal: false, hidden: true) == [.collapse])
  #expect(actions(.collapsed, normal: false, hidden: true, hiding: true) == [.restore])
  #expect(actions(.expanded, normal: false, hidden: true, hiding: true) == [.restore])
  #expect(actions(.collapsed, hidden: true, hiding: true) == [.reveal, .restore])
  #expect(actions(.expanded, hidden: true, hiding: true) == [.collapse, .restore])
}
