import SwiftUI

struct WheelTuningMenu: View {
  @Binding var tuning: WheelTuning
  @Binding var feel: WheelFeel
  var showsSpeed = true
  var restoreAutomatic: (() -> Void)?

  private func stepLabel(_ step: Int) -> String {
    step == 0 ? "自动" : "\(step) 像素"
  }

  var body: some View {
    let duration = tuning.milliseconds(feel)
    Menu {
      Menu("最小滚动距离 · \(stepLabel(tuning.minimum))") {
        Picker("最小滚动距离", selection: $tuning.minimum) {
          ForEach([0, 4, 8, 12, 16, 24, 32, 48, 64], id: \.self) { step in
            Text(stepLabel(step)).tag(step)
          }
        }.pickerStyle(.inline)
      }
      if showsSpeed {
        Menu("滚动速度 · \(tuning.gain)%") {
          Picker("滚动速度", selection: $tuning.gain) {
            let speeds = [50, 75, 100, 125, 150, 175, 200, 250]
            ForEach(speeds.contains(tuning.gain) ? speeds : (speeds + [tuning.gain]).sorted(), id: \.self) { gain in
              Text("\(gain)%").tag(gain)
            }
          }.pickerStyle(.inline)
        }
      }
      Menu("滑动时间 · \(duration) 毫秒") {
        Picker("滑动时间", selection: $tuning.durationPercent) {
          ForEach([50, 75, 100, 125, 150, 175, 200, 250], id: \.self) { percent in
            let ms = WheelTuning(durationPercent: percent).milliseconds(feel)
            Text("\(ms) 毫秒" + (percent == 100 ? " · 默认" : "")).tag(percent)
          }
        }.pickerStyle(.inline)
      }
      Divider()
      Section("按住以下按键滚动") {
        ForEach(WheelAction.allCases, id: \.self) { action in
          Menu("\(action.rawValue) · \(tuning.keys[action].rawValue)") {
            Picker(action.rawValue, selection: $tuning.keys[action]) {
              ForEach(WheelKey.allCases, id: \.self) { key in
                let owner = tuning.keys.owner(key)
                let taken = owner != nil && owner != action
                Text(taken ? "\(key.rawValue) · \(owner?.rawValue ?? "")已用" : key.rawValue)
                  .tag(key).disabled(taken)
              }
            }.pickerStyle(.inline)
          }
        }
      }
      Divider()
      Button("恢复默认滚动设置和快捷键") {
        tuning = WheelTuning(keys: .mouseDefaults)
        feel = .standard
        restoreAutomatic?()
      }.disabled(tuning == WheelTuning(keys: .mouseDefaults) && feel == .standard && restoreAutomatic == nil)
    } label: {
      Label("高级与快捷键", systemImage: "slider.horizontal.3")
    }.clayMenu().fixedSize()
      .panelHint("微调滚动距离、滑动时间和临时快捷键")
  }
}
