import SwiftUI
import CoreLocation

public struct PreFlightPlantingSheet: View {
    let route: SavedRoute
    let flowerSettings: MultiFlowerSettings
    let onStartRoute: () -> Void

    @Environment(\.dismiss) var dismiss
    @ObservedObject var station = FlowerStationManager.shared
    @ObservedObject var session = AutoFarmSession.shared

    @State private var selectedPointIndex: Int = -1
    @State private var planterNickname: String = ""
    @State private var selectedDurationHours: Double = 23.0
    @State private var isHiddenCountdown: Bool = false
    @State private var optionalRemark: String = ""
    @State private var customHoursText: String = "23"

    // 觀測站登入表單狀態
    @State private var isLoginSectionExpanded: Bool = false

    @State private var isSubmittingOccupy: Bool = false
    @State private var occupyError: String? = nil

    public init(route: SavedRoute, flowerSettings: MultiFlowerSettings, onStartRoute: @escaping () -> Void) {
        self.route = route
        self.flowerSettings = flowerSettings
        self.onStartRoute = onStartRoute
    }

    public var body: some View {
        NavigationView {
            Form {
                // 1. 路線與配對資訊
                Section(header: Text("【\(route.name)】共 \(route.nodes.count) 個航點")) {
                    HStack {
                        Image(systemName: "camera.macro")
                            .foregroundColor(.pink)
                        Text("巡航模式")
                        Spacer()
                        Text("繞圈種花模式")
                            .foregroundColor(.secondary)
                    }

                    if station.isStationLoggedIn {
                        HStack {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundColor(.green)
                            Text("觀測站帳號")
                            Spacer()
                            Text(station.stationDisplayName.isEmpty ? station.stationEmail : station.stationDisplayName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.primary)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                Text("尚未連結觀測站帳號")
                                    .font(.system(size: 13, weight: .semibold))
                                Spacer()
                                Button(action: { isLoginSectionExpanded.toggle() }) {
                                    Text(isLoginSectionExpanded ? "收合" : "點此登入")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.blue)
                                }
                            }

                            if isLoginSectionExpanded {
                                StationInlineLoginForm {
                                    self.isLoginSectionExpanded = false
                                    if self.planterNickname.isEmpty || self.planterNickname == "花友" {
                                        self.planterNickname = self.station.stationDisplayName
                                    }
                                    self.station.fetchFlowerPoints()
                                }
                                .padding(.top, 4)
                            }
                        }
                    }
                }

                // 2. 自動匹配目標花田
                Section(header: Text("目標花田配對 (卡位對象)")) {
                    if station.allPoints.isEmpty {
                        if station.isSyncing {
                            HStack {
                                ProgressView()
                                Spacer().frame(width: 8)
                                Text("正在載入觀測站花田點位...")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(station.stationAuthError ?? "尚未載入觀測站花田清單")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                Button("重新載入花田清單") {
                                    station.fetchFlowerPoints()
                                }
                                .font(.system(size: 13, weight: .semibold))
                            }
                        }
                    } else {
                        Picker("選擇目標花田", selection: $selectedPointIndex) {
                            Text("未指定 / 不卡位").tag(-1)
                            ForEach(station.allPoints) { pt in
                                HStack {
                                    Text("[\(pt.index)] \(pt.name)")
                                    if pt.isCounting {
                                        Text("（倒數中）").foregroundColor(.red)
                                    } else if pt.isOccupiedPreSlot {
                                        Text("（\(pt.planter.isEmpty ? "他人" : pt.planter) 卡位中）").foregroundColor(.orange)
                                    } else {
                                        Text("（空閒）").foregroundColor(.green)
                                    }
                                }
                                .tag(pt.index)
                            }
                        }
                        .pickerStyle(.menu)

                        if selectedPointIndex >= 0, let target = station.allPoints.first(where: { $0.index == selectedPointIndex }) {
                            HStack {
                                Text("花苞狀態")
                                Spacer()
                                if target.isCounting {
                                    Text("已在倒數中 (剩餘 \(target.remainingFormatted))")
                                        .foregroundColor(.red)
                                } else if target.isOccupiedPreSlot {
                                    Text("已有其他花友卡位 (\(target.planter.isEmpty ? "他人" : target.planter))")
                                        .foregroundColor(.orange)
                                } else {
                                    Text("空閒無人卡位 (可安全鎖定)")
                                        .foregroundColor(.green)
                                }
                            }
                            .font(.system(size: 12))
                        }
                    }
                }

                // 3. 卡位與倒數參數設定
                if selectedPointIndex >= 0 {
                    Section(header: Text("觀測站卡位與開花倒數設定")) {
                        // 種花者暱稱
                        HStack {
                            Text("種花者帳號")
                                .font(.system(size: 14))
                            Spacer()
                            TextField("輸入種花者姓名", text: $planterNickname)
                                .font(.system(size: 14, weight: .bold))
                                .multilineTextAlignment(.trailing)
                                .foregroundColor(.blue)
                        }

                        // 倒數時長與隱藏倒數設定 (與地圖端共用記憶)
                        StationCountdownConfigRows(
                            selectedDurationHours: $selectedDurationHours,
                            customHoursText: $customHoursText,
                            isHiddenCountdown: $isHiddenCountdown
                        )

                        // 備註輸入
                        HStack {
                            Text("預約備註")
                                .font(.system(size: 14))
                            Spacer()
                            TextField("選填，例如：預計明天開", text: $optionalRemark)
                                .font(.system(size: 14))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }

                if let err = occupyError {
                    Section {
                        Text(err)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.red)
                    }
                }

                // 4. 操作動作按鈕群
                Section {
                    // 主按鈕：確認啟動並立即卡位
                    if selectedPointIndex >= 0 {
                        Button(action: handleConfirmAndOccupy) {
                            HStack {
                                Spacer()
                                if isSubmittingOccupy {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                } else {
                                    Image(systemName: "lock.shield.fill")
                                }
                                Text(isSubmittingOccupy ? "正在卡位..." : "確認啟動並立即卡位")
                                    .fontWeight(.bold)
                                Spacer()
                            }
                        }
                        .foregroundColor(.white)
                        .listRowBackground(Color.green)
                        .disabled(isSubmittingOccupy)
                    }

                    // 僅本地種花按鈕
                    Button(action: handleLocalOnly) {
                        HStack {
                            Spacer()
                            Image(systemName: "play.circle")
                            Text("僅本地種花 (不連動觀測站)")
                                .fontWeight(.medium)
                            Spacer()
                        }
                    }
                    .foregroundColor(.blue)

                    Button("取消") {
                        dismiss()
                    }
                    .foregroundColor(.secondary)
                }
            }
            .navigationTitle("花田觀測站連動設定")
            .navigationBarItems(trailing: Button("關閉") { dismiss() })
            .onAppear(perform: setupInitialData)
        }
    }

    private func setupInitialData() {
        let pref = StationCountdownPreference.load()
        self.selectedDurationHours = pref.durationPreset
        self.customHoursText = pref.customHoursText
        self.isHiddenCountdown = pref.isHiddenCountdown

        // 自動帶入種花者名稱
        if !station.stationDisplayName.isEmpty {
            self.planterNickname = station.stationDisplayName
        } else if !session.loggedInUsername.isEmpty {
            self.planterNickname = session.loggedInUsername
        } else {
            self.planterNickname = "花友"
        }

        // 自動比對目標花苞；未匹配時保留 -1（不自動亂指第一朵）
        let firstCoord: CLLocationCoordinate2D? = route.nodes.first.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) }
        if let match = station.findMatchingFlower(for: route.name, firstPointCoord: firstCoord) {
            self.selectedPointIndex = match.index
        } else {
            self.selectedPointIndex = -1
        }
    }

    private func handleConfirmAndOccupy() {
        guard selectedPointIndex >= 0 else {
            handleLocalOnly()
            return
        }

        guard let duration = StationCountdownPreference.resolveDurationHours(preset: selectedDurationHours, customText: customHoursText) else {
            occupyError = "請輸入有效的自訂小時數 (須大於 0 且不超過 168)"
            return
        }
        StationCountdownPreference.save(
            durationPreset: selectedDurationHours,
            customHoursText: customHoursText,
            isHiddenCountdown: isHiddenCountdown
        )

        let target = station.allPoints.first(where: { $0.index == selectedPointIndex })
        let pName = target?.name ?? "花田 #\(selectedPointIndex)"

        isSubmittingOccupy = true
        occupyError = nil

        station.occupySpot(
            pointIndex: selectedPointIndex,
            pointName: pName,
            planterNickname: planterNickname.isEmpty ? "花友" : planterNickname,
            durationHours: duration,
            isHidden: isHiddenCountdown,
            remark: optionalRemark,
            boundRouteName: route.name
        ) { success, msg in
            self.isSubmittingOccupy = false
            if success {
                dismiss()
                onStartRoute()
                let durStr = duration.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(duration))h" : "\(duration)h"
                let hideNote = isHiddenCountdown ? "・隱藏倒數" : ""
                session.showToast("已鎖定觀測站【\(pName)】(\(durStr)\(hideNote))，第二圈自動倒數")
            } else {
                self.occupyError = msg
            }
        }
    }

    private func handleLocalOnly() {
        dismiss()
        onStartRoute()
    }
}
