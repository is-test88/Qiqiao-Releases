import SwiftUI
import Testing

@testable import Qiqiao

// Palette regression only. Gradients, icon masks, disabled controls and the final
// composited window are also checked in the panel and scroll probes.
@MainActor @Test func clayForegroundContrastInBothAppearances() {
  for scheme in [ColorScheme.light, .dark] {
    var env = EnvironmentValues()
    env.colorScheme = scheme
    func contrast(_ ink: Color, _ surface: Color) -> Double {
      let fg = ink.resolve(in: env)
      let bg = surface.resolve(in: env)
      func linear(_ value: Float) -> Double {
        let v = Double(value)
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
      }
      func channel(_ a: Float, _ b: Float) -> Double {
        linear(a * fg.opacity + b * (1 - fg.opacity))
      }
      let front = 0.2126 * channel(fg.red, bg.red) + 0.7152 * channel(fg.green, bg.green)
        + 0.0722 * channel(fg.blue, bg.blue)
      let back = 0.2126 * linear(bg.red) + 0.7152 * linear(bg.green) + 0.0722 * linear(bg.blue)
      return (max(front, back) + 0.05) / (min(front, back) + 0.05)
    }
    for surface: Color in [.cream, .clayCanvas, .clayInset, .claySurface, .clayButtonTop, .clayButtonBottom] {
      #expect(contrast(.ink, surface) >= 4.5)
      #expect(contrast(.clayCaption, surface) >= 4.5)
    }
    for accent: Color in [.honey, .clayOrangeEnd] {
      #expect(contrast(.clayActionInk, accent) >= 4.5)
    }
    for surface: Color in [.studioCanvas, .studioRail, .studioPanel] {
      #expect(contrast(.studioDetail, surface) >= 4.5)
      #expect(contrast(.studioAccent, surface) >= 4.5)
      for module in Module.allCases {
        #expect(contrast(module.tint, surface) >= 4.5)
      }
    }
    #expect(contrast(.white, .studioAction) >= 4.5)
    #expect(contrast(.white, .studioSwitchOff) >= 4.5)
    for surface: Color in [.cream, .clayInset] {
      #expect(contrast(.ink.opacity(0.78), surface) >= 4.5)
      #expect(contrast(.clayLink, surface) >= 4.5)
      #expect(contrast(.clayWarning, surface) >= 4.5)
      #expect(contrast(.clayDetail, surface) >= 4.5)
      for increased in [false, true] {
        #expect(contrast(.clayScrollThumb(increased: increased), surface) >= 3)
      }
    }
  }
}
