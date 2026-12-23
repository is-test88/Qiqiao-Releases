import SwiftUI

extension Color {
  static func studioColor(_ light: Int, _ dark: Int) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: 1)
      })
  }
  static let studioCanvas = studioColor(0xfafbfc, 0x202022)
  static let studioAccent = studioColor(0xb83b0a, 0xff9866)
  static let foldOrange = studioColor(0xf66329, 0xff905e)
  static let studioAction = Color(red: 0.79, green: 0.24, blue: 0.052)
  static let studioSwitchOff = studioColor(0x616b75, 0x6b747c)
  static let studioRail = studioColor(0xeff4fa, 0x29292b)
  static let studioPanel = studioColor(0xffffff, 0x303032)
  static let studioInk = Color(nsColor: .labelColor)
  static let studioDetail = studioColor(0x596370, 0xbabec5)
  static let studioLine = Color(nsColor: .separatorColor)
}

// Resolve against the view's appearance so auxiliary panels can choose a separate theme.
extension Color {
  private static func clay(_ day: (CGFloat, CGFloat, CGFloat), _ night: (CGFloat, CGFloat, CGFloat))
    -> Color
  {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
        return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
      })
  }

  static let ink = Color.studioInk
  static let honey = Color(red: 0.99, green: 0.44, blue: 0.035)
  static let clayActionInk = Color(red: 0.16, green: 0.075, blue: 0.025)
  static let clayOrangeEnd = Color(red: 0.94, green: 0.365, blue: 0.025)
  // Small labels need a stable foreground even over tinted cards and inactive windows.
  static let clayCaption = clay((0.335, 0.345, 0.37), (0.79, 0.80, 0.83))
  static let clayDetail = clay((0.29, 0.30, 0.34), (0.83, 0.84, 0.86))
  static let clayLink = clay((0.08, 0.31, 0.56), (0.53, 0.81, 1))
  static let clayWarning = clay((0.56, 0.15, 0.04), (1, 0.66, 0.47))
  static let shadowClay = Color.black
  static let clayRim = Color.studioLine
  static let clayShade = Color.black
  static let cream = Color.studioCanvas
  static let clayTop = Color.studioCanvas
  static let clayBottom = Color.studioCanvas
  static let clayCanvas = Color.studioPanel
  static let claySurface = Color.studioPanel
  static let clayInset = Color.studioRail
  static let clayButtonTop = Color.studioPanel
  static let clayButtonBottom = Color.studioRail
  static let clayThumb = clay((0.35, 0.36, 0.4), (0.80, 0.81, 0.84))
  static func clayScrollThumb(increased: Bool) -> Color {
    clayThumb.opacity(increased ? 1 : 0.90)
  }
  static let claySwitchOff = clay((0.843, 0.727, 0.618), (0.40, 0.35, 0.35))
  static let clayKnob = Color(red: 1, green: 0.925, blue: 0.846)
}
