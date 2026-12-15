#if PREVIEW_FIXTURES
  import AppKit
  import ServiceManagement
  import UserNotifications

  @MainActor enum StartupStudy {
    private enum Failure: Error {
      case migration, selection, routing, panel, registration, refresh, revoked, unexpected
    }

    @MainActor private final class Login {
      var status: SMAppService.Status = .notRegistered
      var writes: [Bool] = []
      var notifications = 0
      var services: LaunchOptions.Services {
        .init(
          loginStatus: { self.status },
          changeLogin: { on in
            self.writes.append(on)
            self.status = on ? .requiresApproval : .notRegistered
          },
          permission: {
            self.notifications += 1
            return .denied
          },
          request: {
            self.notifications += 1
            return false
          },
          post: { _ in self.notifications += 1 })
      }
    }

    private static func expected(_ click: StatusClick) -> Host.StatusAction {
      switch click {
      case .panel: .panel
      case .menu: .menu
      case .divider: .divider
      case .wake: .wake
      case .area: .area
      case .windows: .windows
      case .mouse: .mouse
      case .paste: .paste
      case .shelf: .shelf
      }
    }

    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      // Only query the real service. Every state transition below uses the injected service.
      _ = SMAppService.mainApp.status
      let suite = "local.qiqiao.sandboxprobe.startup." + UUID().uuidString
      guard let prefs = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadUnknown) }
      defer { prefs.removePersistentDomain(forName: suite) }
      let login = Login()
      func reopen() -> Model {
        let fake = LaunchOptions(defaults: prefs, service: login.services)
        return Model(menuDefaults: prefs, launchOptions: fake)
      }
      prefs.set(true, forKey: "power.click.v1")
      let launch = LaunchOptions(defaults: prefs, service: login.services)
      let model = Model(menuDefaults: prefs, launchOptions: launch)
      guard model.launch === launch else { throw Failure.unexpected }
      guard model.statusClick == .divider else { throw Failure.migration }
      for click in StatusClick.allCases {
        model.statusClick = click
        let restored = reopen()
        guard restored.statusClick == click.menuBarChoice,
          prefs.string(forKey: StatusClick.key) == click.rawValue,
          prefs.bool(forKey: "power.click.v1") == (click == .wake)
        else {
          throw Failure.selection
        }
        for divider in [false, true] {
          func action(_ type: NSEvent.EventType?, _ flags: NSEvent.ModifierFlags = [])
            -> Host.StatusAction
          {
            Host.statusAction(
              type: type, flags: flags, divider: divider, click: restored.statusClick)
          }
          let primary: Host.StatusAction = restored.statusClick == .divider && !divider ? .setup : expected(restored.statusClick)
          guard action(.leftMouseUp) == primary, action(.rightMouseUp) == .menu,
            action(.leftMouseUp, .control) == .menu, action(nil) == .panel,
            action(.leftMouseUp, .shift) == .nextGroup,
            action(.leftMouseUp, [.option, .shift]) == (divider ? .expand : .nextGroup)
          else { throw Failure.routing }
        }
      }
      guard login.writes.isEmpty else { throw Failure.panel }

      await launch.setLogin(true)
      guard launch.login == .requiresApproval, launch.registered, login.writes == [true],
        !launch.changingLogin, launch.loginError.isEmpty
      else { throw Failure.registration }
      login.status = .enabled
      launch.refreshLogin()
      guard launch.login == .enabled, launch.registered else { throw Failure.refresh }
      login.status = .notRegistered
      launch.refreshLogin()
      guard launch.login == .notRegistered, !launch.registered, login.writes == [true]
      else { throw Failure.revoked }
      login.status = .enabled
      launch.refreshLogin()
      await launch.setLogin(false)
      guard !launch.registered, login.writes == [true, false], login.notifications == 0
      else { throw Failure.unexpected }
      print(
        "startup sandbox=1 defaults=isolated migrated=1 clicks=\(StatusClick.allCases.count) fallback=panel panel=quiet login=simulated revoked=synced system=readOnly"
      )
    }
  }
#endif
