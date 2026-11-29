import SwiftUI

// MARK: - 觀測站倒數時長與隱藏設定持久化記憶 (地圖與資料庫共用)
public struct StationCountdownPreference {
    public var durationPreset: Double
    public var customHoursText: String
    public var isHiddenCountdown: Bool

    private static let kPresetKey = "Station_Pref_DurationPreset"
    private static let kCustomHoursKey = "Station_Pref_CustomHoursText"
    private static let kHiddenKey = "Station_Pref_IsHiddenCountdown"

    public static func load() -> StationCountdownPreference {
        let ud = UserDefaults.standard
        let preset = ud.object(forKey: kPresetKey) != nil ? ud.double(forKey: kPresetKey) : 23.0
        let validPreset = [23.0, 3.0, 6.0, -1.0].contains(preset) ? preset : 23.0
        let customText = ud.string(forKey: kCustomHoursKey) ?? "23"
        let isHidden = ud.object(forKey: kHiddenKey) != nil ? ud.bool(forKey: kHiddenKey) : false
        return StationCountdownPreference(
            durationPreset: validPreset,
            customHoursText: customText.isEmpty ? "23" : customText,
            isHiddenCountdown: isHidden
        )
    }

    public static func save(durationPreset: Double, customHoursText: String, isHiddenCountdown: Bool) {
        let ud = UserDefaults.standard
        ud.set(durationPreset, forKey: kPresetKey)
        ud.set(customHoursText, forKey: kCustomHoursKey)
        ud.set(isHiddenCountdown, forKey: kHiddenKey)
    }

    public static func resolveDurationHours(preset: Double, customText: String) -> Double? {
        if preset == -1.0 {
            let trimmed = customText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = Double(trimmed), parsed > 0, parsed <= 168 else { return nil }
            return parsed
        }
        return preset > 0 ? preset : 23.0
    }
}

// MARK: - 共用元件 1：觀測站倒數時長與隱藏倒數開關
public struct StationCountdownConfigRows: View {
    @Binding var selectedDurationHours: Double
    @Binding var customHoursText: String
    @Binding var isHiddenCountdown: Bool

    public init(
        selectedDurationHours: Binding<Double>,
        customHoursText: Binding<String>,
        isHiddenCountdown: Binding<Bool>
    ) {
        self._selectedDurationHours = selectedDurationHours
        self._customHoursText = customHoursText
        self._isHiddenCountdown = isHiddenCountdown
    }

    public var body: some View {
        Group {
            Picker("開花倒數時長", selection: $selectedDurationHours) {
                Text("23 小時 (一般平日)").tag(23.0)
                Text("3 小時 (社群日)").tag(3.0)
                Text("6 小時 (社群週)").tag(6.0)
                Text("自訂時長").tag(-1.0)
            }
            .pickerStyle(.menu)
            .onChange(of: selectedDurationHours) { _ in persist() }

            if selectedDurationHours == -1.0 {
                HStack {
                    Text("自訂小時數")
                    Spacer()
                    TextField("例如 12.5", text: $customHoursText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: customHoursText) { _ in persist() }
                    Text("小時")
                        .foregroundColor(.secondary)
                }
            }

            Toggle(isOn: $isHiddenCountdown) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("隱藏倒數計時")
                        .font(.system(size: 14))
                    Text("開啟後於前段時間內在公眾地圖隱藏倒數")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
            .onChange(of: isHiddenCountdown) { _ in persist() }
        }
    }

    private func persist() {
        StationCountdownPreference.save(
            durationPreset: selectedDurationHours,
            customHoursText: customHoursText,
            isHiddenCountdown: isHiddenCountdown
        )
    }
}

// MARK: - 共用元件 2：繞圈種花參數設定區塊 (資料庫與地圖端完全一致)
public struct FlowerPlantingParamsSections: View {
    @Binding var settings: MultiFlowerSettings

    public init(settings: Binding<MultiFlowerSettings>) {
        self._settings = settings
    }

    public var body: some View {
        Group {
            Section(header: Text("花點間移動方式")) {
                Picker("前往下一花苞", selection: $settings.flowerTeleport) {
                    Text("瞬間傳送 (Teleport)").tag(true)
                    Text("直線步行 (Walk)").tag(false)
                }
            }

            Section(header: Text("第一圈 (Circle 1)")) {
                HStack {
                    Text("繞圈半徑")
                    Spacer()
                    TextField("28", value: $settings.circle1.radius, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("公尺")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("繞圈數")
                    Spacer()
                    TextField("1.0", value: $settings.circle1.loops, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("圈")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("出發前等待")
                    Spacer()
                    TextField("1", value: $settings.circle1.waitBeforeSec, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("秒")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("繞完後等待")
                    Spacer()
                    TextField("7", value: $settings.circle1.waitAfterSec, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("秒")
                        .foregroundColor(.secondary)
                }
            }

            Section(header: Text("第二圈 (Circle 2)")) {
                Toggle("啟用第二圈", isOn: $settings.enableCircle2)

                if settings.enableCircle2 {
                    HStack {
                        Text("繞圈半徑")
                        Spacer()
                        TextField("24", value: $settings.circle2.radius, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("公尺")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("繞圈數")
                        Spacer()
                        TextField("1.0", value: $settings.circle2.loops, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("圈")
                            .foregroundColor(.secondary)
                    }
                }
            }

            Section(header: Text("防封鎖機制")) {
                Toggle("軌跡微擾 (±0.5m 徑向擾動)", isOn: $settings.flowerJitter)
                Toggle("順逆時針交替旋轉", isOn: $settings.flowerAlternate)
            }
        }
    }
}
