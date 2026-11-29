import SwiftUI

public struct SettingsSheet: View {
    @ObservedObject var session = AutoFarmSession.shared
    @ObservedObject var pairService = PairOnDeviceService.shared
    @ObservedObject var pairingStore = PairingStore.shared
    @ObservedObject var certManager = CertificateCountdownManager.shared
    @ObservedObject var station = FlowerStationManager.shared
    @ObservedObject var volumeMgr = VolumeButtonManager.shared
    @Environment(\.dismiss) var dismiss

    @State private var isTesting: Bool = false
    @State private var testResultText: String? = nil
    @State private var isSuccess: Bool = false
    @State private var isShowingFilePicker: Bool = false
    @State private var importStatusMessage: String? = nil

    // 花田觀測站設定
    @State private var stationEmailInput: String = ""
    @State private var stationPassInput: String = ""
    @State private var isStationLoggingIn: Bool = false
    @State private var stationLoginMsg: String? = nil
    @State private var isDeleteAccountAlertPresented: Bool = false

    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy/MM/dd HH:mm"
        return df
    }()

    public init() {}

    public var body: some View {
        NavigationView {
            Form {
                Section(header: Text("IPA 簽名憑證狀態 (7 天自動倒數)")) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("免費開發者簽名有效期")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            if let exp = certManager.expirationDate {
                                Text("預計到期: \(dateFormatter.string(from: exp))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }

                        Spacer()

                        HStack(spacing: 5) {
                            Circle()
                                .fill(certManager.statusColor)
                                .frame(width: 8, height: 8)
                            Text(certManager.displayString)
                                .font(.subheadline)
                                .fontWeight(.bold)
                                .foregroundColor(certManager.statusColor)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(certManager.statusColor.opacity(0.12))
                        .cornerRadius(8)
                    }

                    Text("重新簽名覆蓋安裝後，倒數將自動重置為 7 天。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Section(header: Text("手機免電腦配對認證 (解決 Connection Reset 54)")) {
                    VStack(alignment: .leading, spacing: 12) {
                        switch pairService.phase {
                        case .idle:
                            if pairingStore.hasPairingFile {
                                HStack {
                                    Image(systemName: "checkmark.seal.fill")
                                        .foregroundColor(.green)
                                    Text("已載入合法信任憑證 (RPPairing)")
                                        .font(.subheadline)
                                        .fontWeight(.semibold)
                                        .foregroundColor(.green)
                                }
                            } else {
                                HStack {
                                    Image(systemName: "exclamationmark.circle.fill")
                                        .foregroundColor(.orange)
                                    Text("尚未載入配對憑證（請點下方「剪貼簿貼上憑證」）")
                                        .font(.subheadline)
                                        .fontWeight(.semibold)
                                        .foregroundColor(.orange)
                                }
                            }

                            Button(action: {
                                pairService.start(pairingStore: pairingStore)
                            }) {
                                HStack {
                                    Image(systemName: "key.fill")
                                    Text(pairingStore.hasPairingFile ? "重新進行手機配對" : "開始手機免電腦配對")
                                        .fontWeight(.bold)
                                }
                            }

                            Divider()

                            VStack(alignment: .leading, spacing: 6) {
                                Text("或使用電腦生成的 RPPairing 憑證 (iOS 18 推薦)：")
                                    .font(.caption)
                                    .foregroundColor(.secondary)

                                HStack {
                                    Button(action: pastePairingFromClipboard) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "doc.on.clipboard")
                                            Text("剪貼簿貼上憑證")
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .font(.footnote)

                                    Spacer()

                                    Button(action: { isShowingFilePicker = true }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "folder")
                                            Text("匯入配對檔案")
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .font(.footnote)
                                }

                                if let msg = importStatusMessage {
                                    Text(msg)
                                        .font(.caption2)
                                        .foregroundColor(msg.contains("成功") ? .green : .red)
                                        .padding(.top, 2)
                                }
                            }

                        case .advertising:
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    ProgressView()
                                        .padding(.trailing, 4)
                                    Text("正在區域網路廣播等候 iPhone 連線...")
                                        .font(.headline)
                                        .foregroundColor(.orange)
                                }

                                Text("重要提醒：請不要停在此畫面等待！\n請立刻切換至 iPhone「設定 → 隱私權與安全性 → 開發者模式」，在下方配對裝置點選【AutoFarm】並輸入手機密碼。點選後 6 位數碼才會即時生成！")
                                    .font(.caption)
                                    .foregroundColor(.orange)
                                    .padding(8)
                                    .background(Color.orange.opacity(0.12))
                                    .cornerRadius(8)

                                Button("取消配對廣播") {
                                    pairService.resetToIdle()
                                }
                                .font(.footnote)
                                .foregroundColor(.red)
                            }

                        case .deviceConnected:
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    ProgressView()
                                    Text("已偵測到 iPhone 開發者連線，正在生成驗證碼...")
                                        .font(.subheadline)
                                        .foregroundColor(.blue)
                                }
                            }

                        case .awaitingPIN(let pin):
                            VStack(spacing: 6) {
                                Text("請在 iPhone 彈出的「配對要求」中輸入：")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.primary)

                                Text(pin)
                                    .font(.system(size: 38, weight: .heavy, design: .monospaced))
                                    .foregroundColor(.blue)
                                    .tracking(8)

                                Text("（頂部橫幅通知亦已送達此驗證碼）")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.blue.opacity(0.1))
                            .cornerRadius(12)

                        case .succeeded:
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.green)
                                    Text("手機免電腦配對成功！")
                                        .font(.headline)
                                        .foregroundColor(.green)
                                }

                                Text("已成功在設備本機建立 RPPairing 信任證書。請開啟 LocalDevVPN 並點擊下方【測試通道握手】。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)

                                Button("重新配對") {
                                    pairService.resetToIdle()
                                }
                                .font(.footnote)
                            }

                        case .failed(let err):
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundColor(.red)
                                    Text("配對未完成")
                                        .font(.headline)
                                        .foregroundColor(.red)
                                }

                                Text(err)
                                    .font(.caption)
                                    .foregroundColor(.secondary)

                                Button("重試配對") {
                                    pairService.acknowledgeFailure()
                                }
                                .font(.footnote)
                            }
                        }

                        Divider()

                        Text("配對流程指引：\n• iOS 17 免電腦：點擊【開始手機免電腦配對】，切換到「設定 → 開發者模式」點選 AutoFarm 並輸入解鎖密碼，再填入彈出的 6 位數碼即可。\n• iOS 18 或若開發者模式僅顯示配對裝置：請在電腦上執行 idevice_pair.exe 產出 RPPairing 憑證，並在此點擊【剪貼簿貼上憑證】即可一次搞定！")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Section(header: Text("本機迴圈通道 (LocalDevVPN)")) {
                    HStack {
                        Text("Tunnel IP")
                        Spacer()
                        TextField("10.7.1.1", text: $session.deviceIP)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 120)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Button(action: runHandshakeTest) {
                            HStack {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                Text(isTesting ? "正在建立連線握手..." : "測試通道握手 (準備連線)")
                                    .fontWeight(.bold)
                                Spacer()
                                if isTesting {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isTesting)

                        if let res = testResultText {
                            Text(res)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(isSuccess ? .green : .red)
                                .padding(.vertical, 4)
                        }
                    }

                    Text("4G 行動網路免 Wi-Fi 巡航 SOP（通道驗收秘訣）：\n1. 確認 LocalDevVPN 已連線 (Connect)。\n2. 下拉手機控制中心，暫時點一下關閉「行動數據」（或連著 Wi-Fi）。\n3. 點擊上方【測試通道握手 (準備連線)】。\n4. 握手成功後，立刻開回行動數據，即可全程使用 4G 行動網路正常巡航打怪！")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("免越獄使用說明")) {
                    Text("1. iPhone 必須開啟「開發者模式」（設定 → 隱私權與安全性 → 最下方開發者模式）。\n2. 連接 LocalDevVPN (10.7.1.1) 本機迴圈。\n3. 通道握手完成後，即可隨時在單機獨立修改系統定位與巡航。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("花田觀測站 (cc123pikmin.vercel.app)")) {
                    if station.isStationLoggedIn {
                        HStack {
                            Text("連動狀態")
                            Spacer()
                            Text(" 已綁定連線")
                                .font(.subheadline)
                                .foregroundColor(.green)
                        }

                        HStack {
                            Text("觀測站稱呼")
                            Spacer()
                            Text(station.stationDisplayName.isEmpty ? station.stationEmail : station.stationDisplayName)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                        }

                        HStack {
                            Text("綁定帳號")
                            Spacer()
                            Text(station.stationEmail)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Button(action: {
                            station.logoutStation()
                        }) {
                            Text("解除觀測站綁定")
                                .foregroundColor(.orange)
                                .font(.subheadline)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("綁定觀測站後，繞圈種花可一鍵前置卡位與第二圈自動倒數。")
                                .font(.caption2)
                                .foregroundColor(.secondary)

                            TextField("觀測站登入 Email", text: $stationEmailInput)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .autocapitalization(.none)
                                .keyboardType(.emailAddress)

                            SecureField("觀測站密碼", text: $stationPassInput)
                                .textFieldStyle(RoundedBorderTextFieldStyle())

                            if let msg = stationLoginMsg {
                                Text(msg)
                                    .font(.caption2)
                                    .foregroundColor(.red)
                            }

                            Button(action: {
                                guard !stationEmailInput.isEmpty, !stationPassInput.isEmpty else {
                                    stationLoginMsg = "請輸入 Email 與密碼"
                                    return
                                }
                                isStationLoggingIn = true
                                stationLoginMsg = nil
                                station.loginToStation(email: stationEmailInput, pass: stationPassInput) { success, res in
                                    self.isStationLoggingIn = false
                                    if !success {
                                        self.stationLoginMsg = res
                                    }
                                }
                            }) {
                                HStack {
                                    if isStationLoggingIn { ProgressView() }
                                    Text(isStationLoggingIn ? "連線中..." : "登入並綁定花田觀測站")
                                        .font(.subheadline)
                                        .fontWeight(.semibold)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.blue)
                                .foregroundColor(.white)
                                .cornerRadius(8)
                            }
                            .disabled(isStationLoggingIn)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section(header: Text("操作與介面設定")) {
                    Toggle(isOn: $session.isJoystickVisible) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("顯示螢幕虛擬方向盤/搖桿")
                                .font(.system(size: 14, weight: .medium))
                            Text("關閉後隱藏主畫面上的方向盤及展開按鈕，釋放地圖視野")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section(header: Text("實體音量按鍵自訂控制")) {
                    Toggle(isOn: $volumeMgr.isEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("啟用實體音量鍵控制")
                                .font(.system(size: 14, weight: .medium))
                            Text("使用側邊實體按鍵控制巡航動作，並抑制系統音量提示遮擋畫面")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    if volumeMgr.isEnabled {
                        Picker(selection: $volumeMgr.volumeUpAction, label: HStack {
                            Image(systemName: "plus.circle.fill")
                                .foregroundColor(.blue)
                            Text("音量鍵 (+) 功能")
                                .font(.system(size: 14))
                        }) {
                            ForEach(VolumeKeyAction.allCases) { action in
                                Text(action.title).tag(action)
                            }
                        }

                        Picker(selection: $volumeMgr.volumeDownAction, label: HStack {
                            Image(systemName: "minus.circle.fill")
                                .foregroundColor(.orange)
                            Text("音量鍵 (-) 功能")
                                .font(.system(size: 14))
                        }) {
                            ForEach(VolumeKeyAction.allCases) { action in
                                Text(action.title).tag(action)
                            }
                        }
                    }
                }

                Section(header: Text("帳號管理")) {
                    HStack {
                        Text("目前登入帳號")
                        Spacer()
                        Text(session.loggedInUsername.isEmpty ? "使用者" : session.loggedInUsername)
                            .foregroundColor(.secondary)
                    }

                    Button(action: {
                        dismiss()
                        session.logout()
                    }) {
                        HStack {
                            Spacer()
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                            Text("登出此帳號")
                                .fontWeight(.bold)
                            Spacer()
                        }
                    }
                    .foregroundColor(.orange)

                    HoldToConfirmButton(
                        title: "長按以確認刪除此帳號",
                        icon: "trash.fill",
                        color: .red,
                        duration: 1.0
                    ) {
                        dismiss()
                        session.deleteAccount()
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("連線設定")
            .navigationBarItems(trailing: Button("完成") { dismiss() })
            .alert("確定要刪除此帳號嗎？", isPresented: $isDeleteAccountAlertPresented) {
                Button("刪除帳號", role: .destructive) {
                    dismiss()
                    session.deleteAccount()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("此動作將從本機清空此帳號的所有憑證與登入狀態。")
            }
            .fileImporter(
                isPresented: $isShowingFilePicker,
                allowedContentTypes: PairingStore.supportedTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        try pairingStore.importPairing(from: url)
                        importStatusMessage = "成功匯入 RPPairing 憑證！"
                    } catch {
                        importStatusMessage = "匯入失敗: \(error.localizedDescription)"
                    }
                case .failure(let err):
                    importStatusMessage = "選取檔案失敗: \(err.localizedDescription)"
                }
            }
        }
    }

    private func pastePairingFromClipboard() {
        do {
            try pairingStore.importPairingFromClipboard()
            importStatusMessage = "已成功從剪貼簿匯入 RPPairing 憑證！"
        } catch {
            importStatusMessage = "貼上失敗: \(error.localizedDescription)"
        }
    }

    private func runHandshakeTest() {
        isTesting = true
        testResultText = nil

        let lat = session.currentLat
        let lng = session.currentLng
        let pPath = session.pairingFilePath.isEmpty ? PairingStore.shared.pairingPath : session.pairingFilePath
        let devIP = session.deviceIP

        DispatchQueue.global(qos: .userInitiated).async {
            let result = LocationEngine.set(
                latitude: lat,
                longitude: lng,
                pairingPath: pPath,
                deviceIP: devIP
            )

            DispatchQueue.main.async {
                self.isTesting = false
                switch result {
                case .success:
                    self.isSuccess = true
                    self.testResultText = "通道握手成功！底層調試服務已就緒，可開回行動數據開始巡航。"
                    session.hasTestedHandshake = true
                    session.isSimulatingLocation = true
                    session.ensureEngineRunning()
                case .failure(let err):
                    self.isSuccess = false
                    let detailed = LocationEngine.lastDetailedError
                    let reason = detailed.isEmpty ? err.localizedDescription : detailed
                    self.testResultText = "握手未成功: \(reason)"
                    session.hasTestedHandshake = false
                    session.isSimulatingLocation = false
                }
            }
        }
    }
}
