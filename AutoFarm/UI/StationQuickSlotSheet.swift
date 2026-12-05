import SwiftUI

/// 觀測站花田快速卡位與巡航開跑彈窗 (支援由主地圖或觀測站總覽直接調起)
public struct StationQuickSlotSheet: View {
    let point: FlowerStationPoint
    var onDismiss: () -> Void

    @ObservedObject var station = FlowerStationManager.shared
    @ObservedObject var session = AutoFarmSession.shared
    @Environment(\.dismiss) var dismiss

    @State private var inputNickname: String = ""
    @State private var inputRemark: String = ""
    @State private var selectedDurationHours: Double = 23.0
    @State private var customHoursText: String = "23"
    @State private var isHiddenCountdown: Bool = false
    @State private var flowerSettings: MultiFlowerSettings = MultiFlowerSettings.loadSaved()
    @State private var isFlowerParamsExpanded: Bool = false
    @State private var selectedRouteName: String = ""
    @State private var isSubmittingSlot: Bool = false

    public init(point: FlowerStationPoint, onDismiss: @escaping () -> Void = {}) {
        self.point = point
        self.onDismiss = onDismiss
    }

    public var body: some View {
        NavigationView {
            Form {
                if !station.isStationLoggedIn {
                    Section(header: Text("觀測站登入（卡位前須先登入）")) {
                        StationInlineLoginForm {
                            let name = station.stationDisplayName
                            self.inputNickname = !name.isEmpty ? name : station.stationEmail
                            station.fetchFlowerPoints()
                        }
                    }
                }

                Section(header: Text("花田資訊")) {
                    HStack {
                        Text("花田名稱")
                        Spacer()
                        Text(point.name).bold()
                    }
                    if let s = point.seedlings {
                        HStack {
                            Text("苗數規格")
                            Spacer()
                            Text("\(s) 苗").foregroundColor(.secondary)
                        }
                    }
                    HStack {
                        Text("目前狀態")
                        Spacer()
                        if point.isCounting {
                            Text("冷卻中 (剩餘 \(formatSeconds(point.remainingSeconds)))")
                                .bold()
                                .foregroundColor(.red)
                        } else if point.isOccupiedPreSlot {
                            Text("由 \(point.planter.isEmpty ? "他人" : point.planter) 佔用中")
                                .bold()
                                .foregroundColor(.orange)
                        } else {
                            Text("空間待命")
                                .bold()
                                .foregroundColor(.green)
                        }
                    }
                }

                Section(header: Text("卡位參數")) {
                    HStack {
                        Text("卡位暱稱")
                        TextField("輸入卡位者暱稱", text: $inputNickname)
                            .multilineTextAlignment(.trailing)
                    }

                    // 倒數時長（23h/3h/6h/自訂）與隱藏倒數開關（與資料庫端一致並自動記憶）
                    StationCountdownConfigRows(
                        selectedDurationHours: $selectedDurationHours,
                        customHoursText: $customHoursText,
                        isHiddenCountdown: $isHiddenCountdown
                    )

                    HStack {
                        Text("自訂備註")
                        TextField("如：預計下午開花 (選填)", text: $inputRemark)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Section(header: Text("推薦巡航路線（固定繞圈種花）")) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(selectedRouteName.isEmpty ? "尚未匹配到路線" : selectedRouteName)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.primary)

                            if let r = SavedDatabaseStore.shared.savedRoutes.first(where: { $0.name == selectedRouteName }) {
                                Text("共 \(r.nodes.count) 個航點・繞圈種花模式")
                                    .font(.system(size: 11))
                                    .foregroundColor(.orange)
                            }
                        }

                        Spacer()

                        Menu {
                            let matches = station.findMatchingRoutes(for: point, purpose: .plant)
                            if !matches.isEmpty {
                                Text("智慧匹配路線").font(.caption)
                                ForEach(matches) { m in
                                    Button(action: {
                                        selectedRouteName = m.route.name
                                        station.setPreferredRouteName(m.route.name, for: point.name, purpose: .plant)
                                        session.showToast("已更正並記住【\(point.name)】推薦路線為【\(m.route.name)】")
                                    }) {
                                        HStack {
                                            Text(m.route.name)
                                            if m.route.name == selectedRouteName {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                                Divider()
                            }

                            Text("全部路徑庫").font(.caption)
                            ForEach(SavedDatabaseStore.shared.savedRoutes) { r in
                                Button(action: {
                                    selectedRouteName = r.name
                                    station.setPreferredRouteName(r.name, for: point.name, purpose: .plant)
                                    session.showToast("已更正並記住【\(point.name)】推薦路線為【\(r.name)】")
                                }) {
                                    Text(r.name)
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "pencil.circle.fill")
                                Text("更正")
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.orange.opacity(0.12))
                            .cornerRadius(6)
                        }
                    }

                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isFlowerParamsExpanded.toggle()
                        }
                    }) {
                        HStack {
                            Image(systemName: "slider.horizontal.3")
                                .foregroundColor(.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("繞圈種花參數設定")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.primary)
                                Text(flowerSettings.shortSummary)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: isFlowerParamsExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                }

                if isFlowerParamsExpanded {
                    FlowerPlantingParamsSections(settings: $flowerSettings)
                }

                Section {
                    // 1. 瞬移至此
                    if let coord = point.coordinate {
                        Button(action: {
                            session.teleport(to: coord, label: point.name)
                            closeSheet()
                        }) {
                            HStack {
                                Image(systemName: "location.fill")
                                    .foregroundColor(.blue)
                                Text("瞬移至此花田中心")
                                    .foregroundColor(.primary)
                            }
                        }
                    }

                    // 2. 一鍵卡位
                    Button(action: {
                        submitSlotting(startCruise: false)
                    }) {
                        HStack {
                            Image(systemName: "person.badge.shield.checkmark.fill")
                                .foregroundColor(.green)
                            Text(isSubmittingSlot ? "正在卡位..." : "一鍵卡位 (保留花田)")
                                .foregroundColor(.green)
                                .bold()
                        }
                    }
                    .disabled(isSubmittingSlot)

                    // 3. 一鍵卡位並自動開跑巡航
                    Button(action: {
                        submitSlotting(startCruise: true)
                    }) {
                        HStack {
                            Image(systemName: "play.circle.fill")
                                .foregroundColor(.orange)
                            Text(isSubmittingSlot ? "正在處理..." : "一鍵卡位並開跑巡航")
                                .foregroundColor(.orange)
                                .bold()
                        }
                    }
                    .disabled(isSubmittingSlot)

                    // 4. 僅本地種花 (不卡位)
                    if !selectedRouteName.isEmpty {
                        Button(action: startLocalFlowerOnly) {
                            HStack {
                                Image(systemName: "play.circle")
                                    .foregroundColor(.blue)
                                Text("僅本地種花 (不連動觀測站)")
                                    .foregroundColor(.blue)
                            }
                        }
                        .disabled(isSubmittingSlot)
                    }
                }
            }
            .navigationTitle(point.name)
            .navigationBarItems(trailing: Button("關閉") { closeSheet() })
            .onChange(of: flowerSettings) { newSettings in
                MultiFlowerSettings.save(newSettings)
            }
            .onAppear {
                let name = station.stationDisplayName
                self.inputNickname = !name.isEmpty ? name : station.stationEmail
                self.inputRemark = ""
                let prefCountdown = StationCountdownPreference.load()
                self.selectedDurationHours = prefCountdown.durationPreset
                self.customHoursText = prefCountdown.customHoursText
                self.isHiddenCountdown = prefCountdown.isHiddenCountdown
                self.flowerSettings = MultiFlowerSettings.loadSaved()

                self.selectedRouteName = station.resolveBestRoute(for: point, purpose: .plant)?.name ?? ""
            }
        }
    }

    private func closeSheet() {
        onDismiss()
        dismiss()
    }

    private func startLocalFlowerOnly() {
        MultiFlowerSettings.save(flowerSettings)
        guard !selectedRouteName.isEmpty,
              let chosenRoute = SavedDatabaseStore.shared.savedRoutes.first(where: { $0.name == selectedRouteName }) else {
            session.showToast("尚未選擇有效的推薦路線", isError: true)
            return
        }
        station.setPreferredRouteName(chosenRoute.name, for: point.name, purpose: .plant)
        session.startFlowerRoute(
            name: chosenRoute.name,
            basePoints: chosenRoute.nodes,
            loops: 0,
            settings: flowerSettings
        )
        SavedDatabaseStore.shared.useRoute(name: chosenRoute.name)
        closeSheet()
    }

    private func submitSlotting(startCruise: Bool) {
        guard station.isStationLoggedIn else {
            session.showToast("請先登入花田觀測站帳號", isError: true)
            return
        }
        guard !point.isCounting else {
            session.showToast("【\(point.name)】正在倒數冷卻中，無法卡位", isError: true)
            return
        }
        if point.isOccupiedPreSlot && point.occupierUid != station.stationUid {
            session.showToast("【\(point.name)】已被 \(point.planter.isEmpty ? "他人" : point.planter) 卡位", isError: true)
            return
        }
        guard !inputNickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            session.showToast("請輸入卡位暱稱", isError: true)
            return
        }
        guard let duration = StationCountdownPreference.resolveDurationHours(preset: selectedDurationHours, customText: customHoursText) else {
            session.showToast("請輸入有效的自訂小時數 (須大於 0 且不超過 168)", isError: true)
            return
        }

        let resolvedChosenRoute: SavedRoute? = selectedRouteName.isEmpty
            ? nil
            : SavedDatabaseStore.shared.savedRoutes.first(where: { $0.name == selectedRouteName })

        if startCruise && resolvedChosenRoute == nil && point.coordinate == nil {
            session.showToast("請先在推薦巡航路線中「更正」選擇一條路線", isError: true)
            return
        }

        StationCountdownPreference.save(
            durationPreset: selectedDurationHours,
            customHoursText: customHoursText,
            isHiddenCountdown: isHiddenCountdown
        )
        MultiFlowerSettings.save(flowerSettings)

        isSubmittingSlot = true
        let nickname = inputNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let remark = inputRemark.trimmingCharacters(in: .whitespacesAndNewlines)

        station.occupySpot(
            pointIndex: point.index,
            pointName: point.name,
            planterNickname: nickname,
            durationHours: duration,
            isHidden: isHiddenCountdown,
            remark: remark,
            boundRouteName: resolvedChosenRoute?.name
        ) { success, msg in
            isSubmittingSlot = false
            if success {
                if startCruise {
                    if let chosenRoute = resolvedChosenRoute {
                        self.station.setPreferredRouteName(chosenRoute.name, for: point.name, purpose: .plant)
                        self.session.startFlowerRoute(
                            name: chosenRoute.name,
                            basePoints: chosenRoute.nodes,
                            loops: 0,
                            settings: self.flowerSettings,
                            routeId: chosenRoute.id
                        )
                    } else if let coord = point.coordinate {
                        self.session.teleport(to: coord, label: point.name)
                    }
                } else {
                    session.showToast("已成功卡位【\(point.name)】！")
                }
                closeSheet()
            } else {
                session.showToast("卡位失敗：\(msg)", isError: true)
            }
        }
    }

    private func formatSeconds(_ sec: Int) -> String {
        let h = sec / 3600
        let m = (sec % 3600) / 60
        return "\(h)時\(m)分"
    }
}
