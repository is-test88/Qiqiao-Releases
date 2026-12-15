import Testing
@testable import Qiqiao

@Test func barSystemItemRecognizesOnlySystemIdentifiers() {
  #expect(BarSystemItem.resolve("com.apple.menuextra.wifi", description: "Wi-Fi，已连接，3格")?.title == "Wi-Fi")
  #expect(BarSystemItem.resolve("com.apple.menuextra.clock")?.title == "时钟")
  #expect(BarSystemItem.resolve("com.apple.menuextra.controlcenter")?.title == "控制中心")
  #expect(BarSystemItem.resolve("com.apple.menuextra.focusmode")?.title == "专注模式")
  #expect(BarSystemItem.resolve("other.app", description: "时钟") == nil)
  #expect(BarSystemItem.resolve("") == nil)
}
