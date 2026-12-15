import Testing

@testable import Qiqiao

@Test func usageCountsPayloadOncePerHistoryEntry() {
  var h = History()
  #expect(ClipUsage(h).bytes == 0)
  let clip = Clip(parts: [[:]], title: "测试", source: "synthetic", size: 1024)
  _ = h.add(clip)
  h.entries[0].pinned = true
  _ = h.add(clip)
  _ = h.add(Clip(parts: [[:]], title: "新", source: "synthetic", size: 45))
  let report = ClipUsage(h)
  #expect(report.bytes == 1069 && report.pinnedBytes == 1024)
  #expect(report.count == 2 && report.pinned == 1)
  #expect(report.description.contains("1.00 KiB"))
}
