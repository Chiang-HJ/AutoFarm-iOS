import SwiftUI
import UIKit

// MARK: - 觀測站帳號登入共用元件 (SettingsSheet / PreFlightPlantingSheet / StationQuickSlotSheet)
public struct StationInlineLoginForm: View {
    @ObservedObject private var station = FlowerStationManager.shared
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var isLoading: Bool = false
    @State private var errorMessage: String? = nil

    public var buttonTitle: String
    public var onSuccess: (() -> Void)?

    public init(buttonTitle: String = "登入並綁定花田觀測站", onSuccess: (() -> Void)? = nil) {
        self.buttonTitle = buttonTitle
        self.onSuccess = onSuccess
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("觀測站登入 Email", text: $email)
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .keyboardType(.emailAddress)

            SecureField("觀測站密碼", text: $password)
                .textFieldStyle(RoundedBorderTextFieldStyle())

            if let msg = errorMessage {
                Text(msg)
                    .font(.caption2)
                    .foregroundColor(.red)
            }

            Button(action: submit) {
                HStack(spacing: 6) {
                    if isLoading { ProgressView() }
                    Text(isLoading ? "連線驗證中..." : buttonTitle)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Color.blue)
                .foregroundColor(.white)
                .cornerRadius(8)
            }
            .disabled(isLoading)
        }
    }

    private func submit() {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            errorMessage = "請輸入 Email 與密碼"
            return
        }
        isLoading = true
        errorMessage = nil
        station.loginToStation(email: trimmedEmail, pass: password) { success, res in
            self.isLoading = false
            if success {
                self.errorMessage = nil
                self.onSuccess?()
            } else {
                self.errorMessage = res
            }
        }
    }
}

// MARK: - 統一收果直徑設定鍵 (RouteModeConfigSheet & FruitNoticeViews 共用)
public enum FruitDistancePreference {
    public static let key = "cfg_fruitWalkDistance"
    private static let legacyKey = "AutoFarm_FruitWalkDistance"

    public static func load() -> Double {
        let ud = UserDefaults.standard
        let current = ud.double(forKey: key)
        if current > 0 {
            return min(max(current, 20.0), 300.0)
        }
        let legacy = ud.double(forKey: legacyKey)
        if legacy > 0 {
            let clamped = min(max(legacy, 20.0), 300.0)
            ud.set(clamped, forKey: key)
            ud.removeObject(forKey: legacyKey)
            return clamped
        }
        return 80.0
    }

    public static func save(_ distance: Double) {
        let clamped = min(max(distance, 20.0), 300.0)
        UserDefaults.standard.set(clamped, forKey: key)
    }
}

// MARK: - 原生分享表單封裝
public struct ActivityView: UIViewControllerRepresentable {
    public let activityItems: [Any]
    public let applicationActivities: [UIActivity]?

    public init(activityItems: [Any], applicationActivities: [UIActivity]? = nil) {
        self.activityItems = activityItems
        self.applicationActivities = applicationActivities
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: applicationActivities)
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 歷史項目圖示與色彩共用輔助
public enum HistoryVisuals {
    public static func icon(for item: LocationHistoryItem) -> String {
        switch item.type {
        case .teleport: return "location.fill"
        case .linearRoute: return "point.topleft.down.curvedto.point.bottomright.up"
        case .flowerRoute: return "camera.macro"
        case .fruitRoute: return "figure.walk"
        case .concentricRoute: return "circle.circle"
        }
    }

    public static func color(for item: LocationHistoryItem) -> Color {
        switch item.type {
        case .teleport: return .blue
        case .linearRoute: return .purple
        case .flowerRoute: return .orange
        case .fruitRoute: return .green
        case .concentricRoute: return .indigo
        }
    }
}

// MARK: - 共用貼上座標匯入路線 Sheet
public struct PasteRouteImportSheet: View {
    @ObservedObject private var db = SavedDatabaseStore.shared
    @ObservedObject private var session = AutoFarmSession.shared
    @Binding var isPresented: Bool

    @State private var routeName: String = ""
    @State private var routeTag: String = ""
    @State private var coordinatesText: String = ""

    public init(isPresented: Binding<Bool>) {
        self._isPresented = isPresented
    }

    public var body: some View {
        NavigationView {
            Form {
                Section(header: Text("路線基本資訊")) {
                    TextField("輸入路線名稱 (例如：大安花區巡航)", text: $routeName)
                    TextField("標籤分類 (選填，例如：大安區、刷花)", text: $routeTag)
                }

                Section(
                    header: Text("貼上座標列表 (支援多行，格式：lat,lng)"),
                    footer: Text("範例：\n25.033964, 121.564468\n25.034500, 121.565200\n支援以逗號、空格或分號分隔之經緯度座標。")
                ) {
                    TextEditor(text: $coordinatesText)
                        .frame(minHeight: 180)
                        .font(.system(size: 12, design: .monospaced))
                }

                Section {
                    Button(action: {
                        let (success, count) = db.importRouteFromPastedText(
                            name: routeName,
                            text: coordinatesText,
                            tag: routeTag
                        )
                        if success {
                            isPresented = false
                            session.showToast("已匯入 \(count) 個航點！")
                        } else {
                            session.showToast("未能解析出有效座標，請檢查格式", isError: true)
                        }
                    }) {
                        HStack {
                            Spacer()
                            Text("解析並匯入路徑庫")
                                .font(.headline)
                                .foregroundColor(.white)
                            Spacer()
                        }
                    }
                    .listRowBackground(Color.blue)
                }
            }
            .navigationTitle("貼上座標匯入")
            .navigationBarItems(leading: Button("取消") { isPresented = false })
        }
    }
}

// MARK: - 共用手動新增座標 Sheet (含完整經緯度邊界驗證與錯誤提示)
public struct AddSavedLocationSheet: View {
    @ObservedObject private var db = SavedDatabaseStore.shared
    @ObservedObject private var session = AutoFarmSession.shared
    @Binding var isPresented: Bool
    var showNoteField: Bool

    @State private var name: String = ""
    @State private var tag: String = ""
    @State private var note: String = ""
    @State private var latStr: String = ""
    @State private var lngStr: String = ""

    public init(isPresented: Binding<Bool>, showNoteField: Bool = true) {
        self._isPresented = isPresented
        self.showNoteField = showNoteField
    }

    public var body: some View {
        NavigationView {
            Form {
                Section(header: Text("座標名稱與標籤")) {
                    TextField("名稱 (例如：信義威秀大花苞)", text: $name)
                    TextField("標籤分類 (選填，例如：花苞、補給站)", text: $tag)
                    if showNoteField {
                        TextField("備忘錄筆記 (選填)", text: $note)
                    }
                }
                Section(header: Text("經緯度")) {
                    TextField("緯度 (Latitude)", text: $latStr)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("經度 (Longitude)", text: $lngStr)
                        .keyboardType(.numbersAndPunctuation)
                }
                Section {
                    Button("儲存此座標") {
                        let latClean = latStr.trimmingCharacters(in: .whitespacesAndNewlines)
                        let lngClean = lngStr.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard let lat = Double(latClean),
                              let lng = Double(lngClean),
                              EngineMath.isValidCoordinate(lat: lat, lng: lng) else {
                            session.showToast("經緯度格式或範圍無效 (緯度 -90~90，經度 -180~180)", isError: true)
                            return
                        }
                        db.addLocation(name: name, latitude: lat, longitude: lng, tag: tag, note: note)
                        isPresented = false
                        session.showToast("座標已儲存")
                    }
                }
            }
            .navigationTitle("新增座標")
            .navigationBarItems(leading: Button("取消") { isPresented = false })
            .onAppear {
                latStr = String(format: "%.6f", session.currentLat)
                lngStr = String(format: "%.6f", session.currentLng)
            }
        }
    }
}

// MARK: - 備份檔案暫存輔助 (DatabaseSheet & ControlDrawerView 共用)
public enum BackupFileStager {
    public static func stageRestoreFile(from sourceURL: URL) -> URL? {
        let isSecured = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if isSecured { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let ext = sourceURL.pathExtension.isEmpty ? "dat" : sourceURL.pathExtension
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("autofarm_restore_\(UUID().uuidString).\(ext)")
        do {
            let data = try Data(contentsOf: sourceURL)
            try data.write(to: tempURL, options: .atomic)
            return tempURL
        } catch {
            return nil
        }
    }

    public static func cleanup(_ url: inout URL?) {
        if let u = url {
            try? FileManager.default.removeItem(at: u)
            url = nil
        }
    }
}
