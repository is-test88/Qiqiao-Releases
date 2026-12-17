#if !QIQIAO_STORE
  import Foundation

  /// Original drawing families. Product identifiers are aliases, never permission to write HID reports.
  enum MouseShell: String, CaseIterable, Sendable {
    case generic
    case basic
    case silent
    case comfort
    case compact
    case wired
    case grip
    case blueBall
    case ergoBall
    case travel
    case marathon
    case triathlon
    case anywhere
    case anywhere3
    case ergo
    case master
    case master2
    case master3
    case master4
    case vertical
    case lift
    case performance
    case pop
    case signature550
    case signature650
    case signature750
    case signature520
    case pebble
    case egg
    case diamond
    case fusion
    case hero
    case proteus
    case lightspeed
    case multi
    case ambidextrous
    case classic
    case mini
    case mmo
    case aurora
    case pro
    case dex

    struct Model: Sendable {
      let key: String
      let shell: MouseShell
      let ids: [Int]
      let aliases: [String]
      init(_ key: String, _ shell: MouseShell, _ ids: [Int], _ aliases: [String]) {
        self.key = key
        self.shell = shell
        self.ids = ids
        self.aliases = [key] + aliases
      }
    }

    // OpenLogi device index, mouse and trackball entries. Retain the 16-bit HID product portion.
    static let models: [Model] = [
      Model("m185", .basic, [0x4091], []),
      Model("m187", .basic, [0x4054], []),
      Model("m280", .comfort, [0x4057, 0x4040, 0x4058], ["M275", "M280", "M320", "M330", "M331"]),
      Model("m310", .basic, [0x4055], []),
      Model("m325", .comfort, [0x4094], ["M325"]),
      Model("m335", .compact, [0x4050], ["M335"]),
      Model("m336", .compact, [0xB014], ["M336", "M337", "M535"]),
      Model("m337", .compact, [0xB016], ["M336", "M337", "M535"]),
      Model("m500s", .wired, [0xC093], ["M500s"]),
      Model("m510", .grip, [0x4051], ["M510"]),
      Model("m545_m546", .grip, [0x4052], ["M545", "M546"]),
      Model("m570", .blueBall, [0x1028], ["M570"]),
      Model("m575", .ergoBall, [0xB027], ["Ergo M575", "M575"]),
      Model("m575_for_business", .ergoBall, [0xB02F], ["Ergo M575 for Business"]),
      Model("m585", .travel, [0xB01B], ["M585", "M590"]),
      Model("m705", .marathon, [0x406D], ["M705"]),
      Model("m705_lcc", .marathon, [0x101B], ["M705"]),
      Model("m720_triathlon", .triathlon, [0xB015], ["M720 TRIATHLON"]),
      Model("mx_anywhere", .anywhere, [0x1017], ["MX Anywhere"]),
      Model("mx_anywhere_2", .anywhere, [0xB013], ["MX Anywhere 2"]),
      Model("mx_anywhere_2_cr", .anywhere, [0xB01F], ["MX Anywhere 2"]),
      Model("mx_anywhere_2_restage", .anywhere, [0xB018], ["MX Anywhere 2"]),
      Model("mx_anywhere_2s", .anywhere, [0xB01A], ["MX Anywhere 2S"]),
      Model("mx_anywhere_3", .anywhere3, [0xB025], ["MX Anywhere 3"]),
      Model("mx_anywhere_3_for_business", .anywhere3, [0xB02D], ["MX Anywhere 3 for Business"]),
      Model("mx_ergo", .ergo, [0xB01D, 0x406F], ["MX Ergo", "MX Ergo Multi-Device Trackball"]),
      Model("mx_master", .master, [0xB012], ["MX Master"]),
      Model("mx_master_2s", .master2, [0xB019, 0x4069], ["MX Master 2S", "Wireless Mouse MX Master 2S"]),
      Model("mx_master_3", .master3, [0xB023], ["MX Master 3", "Wireless Mouse MX Master 3"]),
      Model("mx_master_3_for_business", .master3, [0xB028], ["MX Master 3 B"]),
      Model(
        "mx_master_3s", .master3, [0xB034, 0xB043],
        ["MX Master 3S", "MX M3S", "MX Master 3S Bluetooth"]),
      Model(
        "mx_master_3s_for_business", .master3, [0xB035, 0xB044], ["MX Master 3s for Business"]),
      Model("mx_master_cr", .master, [0xB01E], ["MX Master"]),
      Model("mx_master_restage", .master, [0xB017], ["MX Master"]),
      Model("mx_vertical", .vertical, [0xB020], ["MX Vertical"]),
      Model("mx_vertical_mini", .lift, [0xB031], ["LIFT", "Lift Left", "Lift Vertical"]),
      Model("mx_vertical_mini_for_business", .lift, [0xB033], ["LIFT for Business"]),
      Model("performance_mx", .performance, [0x101A], ["Performance MX"]),
      Model("pop_mouse", .pop, [0xB030], ["POP Mouse"]),
      Model("signature_m550", .signature550, [0xB02B], ["Signature M550 L", "M550"]),
      Model("signature_m650", .signature650, [0xB02A], ["Signature M650 L", "M650"]),
      Model(
        "signature_m650_for_business", .signature650, [0xB032],
        ["Signature M650 For Business", "M650"]),
      Model("signature_m750", .signature750, [0xB02C], ["Signature Plus M750 L", "M750"]),
      Model("mx_master_4", .master4, [0xB042], ["MX Master 4"]),
      Model(
        "signature_ai_edition_m750", .signature750, [0xB040], ["Signature AI Edition M750", "M750"]),
      Model("mx_master_4_for_business", .master4, [0xB048], ["MX Master 4 for Business"]),
      Model(
        "signature_wired_m520_l_for_business", .signature520, [0xC0A2],
        ["Signature Wired M520 L for Business", "M520"]),
      Model("mx_anywhere_3s", .anywhere3, [0xB037], ["MX Anywhere 3S"]),
      Model("m240_silent", .silent, [0xB03A], ["M240 Silent", "M240"]),
      Model("mx_anywhere_3s_for_business", .anywhere3, [0xB038], ["MX Anywhere 3S for Business"]),
      Model("mx_ergo_s", .ergo, [0xB03E], ["MX Ergo S"]),
      Model(
        "signature_plus_m750_l_for_business", .signature750, [0xB03D],
        ["Signature Plus M750 L For Business", "M750"]),
      Model("m240_silent_for_business", .silent, [0xB03B], ["M240 Silent for Business"]),
      Model(
        "pebble_mouse_2_m350s", .pebble, [0xB036], ["Pebble Mouse 2 M350s", "M350S", "Pebble"]),
      Model(
        "ergo_m575s_trackball", .ergoBall, [0xB041],
        ["ERGO M575S Trackball", "M575S", "ERGO M575S"]),
      Model("g203", .egg, [0xC084], ["G102"]),
      Model("g203_lightsync", .egg, [0xAAFD], ["G203 Lightsync"]),
      Model("g302", .diamond, [0xAAB5], ["G302"]),
      Model("g303", .diamond, [0xAAB6], ["G303"]),
      Model("g303_wireless", .diamond, [0x409E], ["G303 Shroud Edition"]),
      Model("g305", .egg, [0x4074], ["G305", "G304", "G305 Lightspeed Wireless Gaming Mouse"]),
      Model("g402", .fusion, [0xAAB4], ["G402"]),
      Model("g403_hero", .hero, [0xAAF2], ["G403 Hero"]),
      Model("g403_wireless", .hero, [0x405D], ["G403"]),
      Model("g502_core", .proteus, [0xC07D], ["G502"]),
      Model("g502_wireless", .proteus, [0x407F], ["G502 Lightspeed"]),
      Model("g603", .hero, [0x406C], ["G603"]),
      Model("g604", .multi, [0x4085], ["G604 Lightspeed", "G604"]),
      Model("g703", .hero, [0x4070], ["G703"]),
      Model("g703_hero", .hero, [0x4086], ["G703 Lightspeed"]),
      Model("g900", .ambidextrous, [0x4053], ["G900"]),
      Model("g903", .ambidextrous, [0x4067], ["G903"]),
      Model("g903_hero", .ambidextrous, [0x4087], ["G903 Lightspeed"]),
      Model("mx518", .classic, [0xC08E], ["MX518"]),
      Model("pro_mouse", .egg, [0xC085], ["PRO Gaming Mouse"]),
      Model("pro_mouse_hero", .egg, [0xAAE7], ["PRO Hero"]),
      Model("pro_wireless_mouse", .pro, [0x4079], ["PRO Wireless"]),
      Model("g304x", .egg, [0x40BC, 0xC0A7, 0xABE5], ["G304 X LIGHTSPEED"]),
      Model("g305_x", .egg, [0x40BB, 0xC0A4, 0xB046, 0xAB37], ["G305 X SUPERLIGHT"]),
      Model("g309", .mini, [0x40B1, 0xB03C], ["G309 LIGHTSPEED", "G309"]),
      Model("g403_wired", .hero, [0xC083], ["G403"]),
      Model("g502_hero", .proteus, [0xC08B, 0xAAE6], ["G502 HERO"]),
      Model("g502x", .lightspeed, [0xC099], ["G502 X"]),
      Model("g502x_lightspeed", .lightspeed, [0xC098, 0x409F], ["G502 X LIGHTSPEED"]),
      Model("g502x_plus", .lightspeed, [0xC095, 0x4099], ["G502 X PLUS"]),
      Model("g502x_wl", .lightspeed, [0xC09E, 0x40B2, 0xABD2], ["G502 X PLUS MILLENNIUM FALCON™"]),
      Model("g600", .mmo, [0xC24A], ["G600"]),
      Model("g602", .multi, [0xC537], ["G602"]),
      Model("g705", .aurora, [0xC096, 0xB02E, 0xAB10, 0x409D], ["G705"]),
      Model("pro_2_wireless_mouse", .pro, [0xC09A, 0x40A8, 0xAB1B], ["PRO 2 LIGHTSPEED"]),
      Model(
        "pro_x_2_compact_wireless_mouse", .pro, [0x40B7, 0xC09F, 0xAB35], ["PRO X SUPERLIGHT 2c"]),
      Model(
        "pro_x_2_superstrike_wireless_mouse", .pro, [0x40BD, 0xC0A8, 0xAB39], ["PRO X2 SUPERSTRIKE"]
      ),
      Model("pro_x_2_wireless_mouse", .pro, [0xC09B, 0x40A9, 0xAB1C], ["PRO X SUPERLIGHT 2"]),
      Model("pro_x_r_wireless_mouse", .dex, [0x40B8, 0xC0A0, 0xAB36], ["PRO X SUPERLIGHT 2 DEX"]),
      Model("pro_x_wireless_mouse", .pro, [0xC094, 0x4093, 0xAB00], ["PRO X SUPERLIGHT"]),
    ]

    private static func normalized(_ name: String) -> String {
      name.lowercased().filter { $0.isLetter || $0.isNumber }
    }
    private static let byName = models.flatMap { model in
      model.aliases.map { (normalized($0), model.shell) }
    }.sorted { $0.0.count > $1.0.count }

    static func resolve(name: String, product: Int) -> MouseShell {
      let key = normalized(name)
      if let match = byName.first(where: { $0.0 == key }) { return match.1 }
      if let model = models.first(where: { $0.ids.contains(product) }) { return model.shell }
      let clean = key.replacingOccurrences(of: "logitech", with: "").replacingOccurrences(
        of: "logi", with: "")
      return byName.first { alias, _ in
        guard clean.hasPrefix(alias) else { return false }
        let suffix = clean.dropFirst(alias.count)
        return [
          "", "mouse", "formac", "forbusiness", "gamingmouse", "wirelessmouse",
          "wirelessgamingmouse", "lightweightwirelessgamingmouse", "bluetooth", "left", "right",
          "l",
        ].contains(String(suffix))
      }?.1 ?? .generic
    }

    var masterStyle: Bool { [.master, .master2, .master3, .master4].contains(self) }
    var ball: Bool { [.blueBall, .ergoBall, .ergo].contains(self) }
    var upright: Bool { self == .vertical || self == .lift }
    var gaming: Bool {
      switch self {
      case .egg, .diamond, .fusion, .hero, .proteus, .lightspeed, .multi, .ambidextrous,
        .classic, .mini, .mmo, .aurora, .pro, .dex:
        true
      default: false
      }
    }
    var hasTopKey: Bool {
      ![
        .basic, .silent, .comfort, .pebble, .signature550, .signature650, .grip, .blueBall,
        .ergoBall, .pro, .dex, .generic,
      ].contains(self)
    }
    var sideKeys: Bool {
      ![.basic, .silent, .comfort, .compact, .pop, .pebble, .signature550, .signature520].contains(
        self)
    }

    /// Drawing and hit testing share the same 200 × 280 coordinate space.
    func point(_ slot: LogiButtonSlot) -> CGPoint {
      let axis: CGFloat =
        ball ? 130 : upright ? 137 : masterStyle || self == .performance ? 119 : 100
      let side: CGFloat
      if ball {
        side = 86
      } else if upright {
        side = 73
      } else if masterStyle {
        side = 55
      } else if self == .performance {
        side = 52
      } else if [.signature650, .signature750, .grip, .classic].contains(self) {
        side = 48
      } else {
        side = 35
      }
      switch slot {
      case .middle: return CGPoint(x: axis, y: 61)
      case .modeShift: return CGPoint(x: axis, y: self == .master4 ? 119 : 105)
      case .thumbWheel: return CGPoint(x: side, y: 95)
      case .forward: return CGPoint(x: side, y: ball ? 52 : masterStyle ? 124 : 103)
      case .back: return CGPoint(x: side, y: ball ? 78 : masterStyle ? 149 : 131)
      case .haptic: return CGPoint(x: 34, y: 183)
      case .tiltLeft: return CGPoint(x: axis - 24, y: 61)
      case .tiltRight: return CGPoint(x: axis + 24, y: 61)
      case .gesture: return CGPoint(x: self == .master4 ? 55 : 39, y: self == .master4 ? 211 : 187)
      }
    }
  }
#endif
