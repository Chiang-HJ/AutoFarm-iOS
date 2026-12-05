import SwiftUI

public struct RouteModeConfigSheet: View {
    let route: SavedRoute
    let onStart: (Int, LoopMode, Int, MultiFlowerSettings, Double) -> Void
    @Environment(\.dismiss) var dismiss

    // 0: 直線, 1: 種花 (預設), 2: 果實
    @State private var selectedMode: Int = 1

    // 直線參數
    @State private var linearLoopMode: LoopMode = .closedLoop
    @State private var linearLoops: Int = 0

    // 種花參數 (與地圖端共用同一持久化結構)
    @State private var flowerSettings: MultiFlowerSettings = MultiFlowerSettings.loadSaved()

    // 果實參數
    @State private var fruitWalkDistance: Double = 80.0
    @State private var fruitLoops: Int = 0

    // 花田觀測站前置設定
    @State private var isPreFlightPlantingPresented: Bool = false
    @State private var pendingFlowerConfig: MultiFlowerSettings? = nil

    public init(route: SavedRoute, onStart: @escaping (Int, LoopMode, Int, MultiFlowerSettings, Double) -> Void) {
        self.route = route
        self.onStart = onStart
    }

    public var body: some View {
        NavigationView {
            Form {
                Section(header: Text("【\(route.name)】共 \(route.nodes.count) 個航點")) {
                    Picker("巡航模式", selection: $selectedMode) {
                        Text("直線循跡").tag(0)
                        Text("繞圈種花").tag(1)
                        Text("跳收果實").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 4)
                }

                if selectedMode == 0 {
                    linearSection
                } else if selectedMode == 1 {
                    FlowerPlantingParamsSections(settings: $flowerSettings)
                } else {
                    fruitSection
                }

                Section {
                    Button(action: confirmAndStart) {
                        HStack {
                            Spacer()
                            Image(systemName: "play.fill")
                            Text("確認啟動此路線")
                                .fontWeight(.bold)
                            Spacer()
                        }
                    }
                    .foregroundColor(.white)
                    .listRowBackground(Color.blue)
                }
            }
            .navigationTitle("模式參數設定")
            .navigationBarItems(leading: Button("取消") { dismiss() })
            .onAppear(perform: loadSavedPreferences)
            .onChange(of: flowerSettings) { newSettings in
                MultiFlowerSettings.save(newSettings)
            }
            .sheet(isPresented: $isPreFlightPlantingPresented) {
                let flowerCfg = pendingFlowerConfig ?? flowerSettings
                PreFlightPlantingSheet(route: route, flowerSettings: flowerCfg) {
                    onStart(1, linearLoopMode, 0, flowerCfg, fruitWalkDistance)
                    dismiss()
                }
            }
        }
    }

    // MARK: - 直線巡航設定
    private var linearSection: some View {
        Group {
            Section(header: Text("終點處理模式")) {
                Picker("路線循環方式", selection: $linearLoopMode) {
                    Text("閉合路線 (原速返航)").tag(LoopMode.closedLoop)
                    Text("跳回起點 (瞬移下一輪)").tag(LoopMode.teleportToStart)
                }
            }

            Section(header: Text("循環圈數 (0 為無限循環)")) {
                Stepper(value: $linearLoops, in: 0...99) {
                    HStack {
                        Text("目標輪數")
                        Spacer()
                        Text(linearLoops == 0 ? "無限循環 (∞)" : "\(linearLoops) 輪")
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - 跳收果實設定
    private var fruitSection: some View {
        Group {
            Section(header: Text("果實直徑採集距離")) {
                HStack {
                    Text("南北直徑行走")
                    Spacer()
                    TextField("80", value: $fruitWalkDistance, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("公尺")
                        .foregroundColor(.secondary)
                }
                Text("說明：角色將瞬移至每顆果實南端 40m 處，依時速向北步行 80m 直徑穿過果實中心完成採集。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("循環圈數 (0 為無限循環)")) {
                Stepper(value: $fruitLoops, in: 0...99) {
                    HStack {
                        Text("目標輪數")
                        Spacer()
                        Text(fruitLoops == 0 ? "無限循環 (∞)" : "\(fruitLoops) 輪")
                            .foregroundColor(.secondary)
                    }
                }
            }

            Section(header: Text("防封鎖短距冷卻")) {
                Text("系統自動套用皮克敏短距離冷卻階梯 (0~7秒)，跳點之間自動倒數防風控。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - 儲存並出發
    private func confirmAndStart() {
        let clampedDist = min(max(fruitWalkDistance, 20.0), 300.0)
        fruitWalkDistance = clampedDist
        savePreferences()

        let flowerConfig = flowerSettings

        if selectedMode == 1 {
            // 繞圈種花：開啟花田觀測站連動與卡位前置設定
            self.pendingFlowerConfig = flowerConfig
            self.isPreFlightPlantingPresented = true
            return
        }

        let targetLoops = (selectedMode == 0) ? linearLoops : (selectedMode == 1 ? 0 : fruitLoops)
        onStart(selectedMode, linearLoopMode, targetLoops, flowerConfig, clampedDist)
        dismiss()
    }

    // MARK: - 記憶偏好設定 (UserDefaults)
    private func savePreferences() {
        let ud = UserDefaults.standard
        ud.set(selectedMode, forKey: "cfg_selectedMode")
        ud.set(linearLoopMode == .closedLoop ? 1 : 0, forKey: "cfg_linearLoopMode")
        ud.set(linearLoops, forKey: "cfg_linearLoops")
        FruitDistancePreference.save(fruitWalkDistance)
        ud.set(fruitLoops, forKey: "cfg_fruitLoops")
        MultiFlowerSettings.save(flowerSettings)
    }

    private func loadSavedPreferences() {
        let ud = UserDefaults.standard
        if ud.object(forKey: "cfg_selectedMode") != nil {
            selectedMode = ud.integer(forKey: "cfg_selectedMode")
            linearLoopMode = ud.integer(forKey: "cfg_linearLoopMode") == 1 ? .closedLoop : .teleportToStart
            linearLoops = ud.integer(forKey: "cfg_linearLoops")
            fruitWalkDistance = FruitDistancePreference.load()
            fruitLoops = ud.integer(forKey: "cfg_fruitLoops")
        } else {
            selectedMode = 1
            fruitWalkDistance = FruitDistancePreference.load()
        }
        flowerSettings = MultiFlowerSettings.loadSaved()
    }
}
