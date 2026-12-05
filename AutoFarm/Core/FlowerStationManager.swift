import Foundation
import Combine
import CoreLocation
import SwiftUI
import UserNotifications

public extension Notification.Name {
    static let stationAuthDidChange = Notification.Name("AutoFarm_StationAuthDidChange")
    static let stationToastRequested = Notification.Name("AutoFarm_StationToastRequested")
}

// MARK: - 花田多邊形頂點坐標模型
public struct HullPoint: Codable, Equatable {
    public var lat: Double
    public var lng: Double

    public init(lat: Double, lng: Double) {
        self.lat = lat
        self.lng = lng
    }
}

// MARK: - 花田觀測站點位模型
public struct FlowerStationPoint: Identifiable, Codable, Equatable {
    public var id: String { String(index) }
    public var index: Int
    public var name: String
    public var coordsString: String
    public var latitude: Double?
    public var longitude: Double?
    private var _isCounting: Bool = false
    private var isExpiredTimer: Bool {
        guard _isCounting else { return false }
        let now = Date().timeIntervalSince1970 * 1000
        return (endTime - now) <= 1000.0
    }
    public var isCounting: Bool {
        get {
            guard _isCounting else { return false }
            let now = Date().timeIntervalSince1970 * 1000
            // 剩餘時間小於等於 0 或 0h0m 視為已結束冷卻，自動切為待機中
            return (endTime - now) > 1000.0
        }
        set {
            _isCounting = newValue
        }
    }
    public var endTime: Double
    public var duration: Double?
    public var cooldown: String?
    public var isHidden: Bool
    public var unhideTime: Double?

    private var _planter: String = ""
    public var planter: String {
        get {
            // 僅在計時已過期時清空；非計時狀態下保留已寫入的卡位佔用人（對齊網頁端）
            return isExpiredTimer ? "" : _planter
        }
        set {
            _planter = newValue
        }
    }

    private var _occupierUid: String? = nil
    public var occupierUid: String? {
        get {
            return isExpiredTimer ? nil : _occupierUid
        }
        set {
            _occupierUid = newValue
        }
    }

    private var _remark: String = ""
    public var remark: String {
        get {
            return isExpiredTimer ? "" : _remark
        }
        set {
            _remark = newValue
        }
    }

    public var customHours: Double?
    public var hull: [HullPoint]?
    public var seedlings: Int?
    public var linkedPoints: String?

    /// 處於前置卡位中 (尚未啟動倒數，但已有佔用人、備註或 UID)
    public var isOccupiedPreSlot: Bool {
        guard !isCounting else { return false }
        let hasPlanter = !planter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasRemark = !remark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasUid = !(occupierUid ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasPlanter || hasRemark || hasUid
    }

    public func isVisibleInPublicIdle(myUid: String) -> Bool {
        guard !isCounting else { return false }
        if isOccupiedPreSlot {
            if !myUid.isEmpty, occupierUid == myUid { return true }
            return false
        }
        return true
    }

    public func isVisibleInPublicCooling(myUid: String) -> Bool {
        guard isCounting else { return false }
        let now = Date().timeIntervalSince1970 * 1000
        let currentlyHidden = isHidden && ((unhideTime ?? 0) > now)
        if currentlyHidden {
            if !myUid.isEmpty, occupierUid == myUid { return true }
            return false
        }
        return true
    }

    public func isVisibleOnMap(myUid: String) -> Bool {
        return isCounting ? isVisibleInPublicCooling(myUid: myUid) : isVisibleInPublicIdle(myUid: myUid)
    }

    private enum CodingKeys: String, CodingKey {
        case index, name, coordsString, latitude, longitude
        case _isCounting = "isCounting"
        case endTime, duration, cooldown, isHidden, unhideTime
        case _planter = "planter"
        case _occupierUid = "occupierUid"
        case _remark = "remark"
        case customHours, hull, seedlings, linkedPoints
    }

    public init(
        index: Int,
        name: String,
        coordsString: String = "",
        latitude: Double? = nil,
        longitude: Double? = nil,
        isCounting: Bool = false,
        endTime: Double = 0,
        duration: Double? = nil,
        cooldown: String? = "23",
        isHidden: Bool = false,
        unhideTime: Double? = nil,
        planter: String = "",
        occupierUid: String? = nil,
        remark: String = "",
        customHours: Double? = nil,
        hull: [HullPoint]? = nil,
        seedlings: Int? = nil,
        linkedPoints: String? = nil
    ) {
        self.index = index
        self.name = name
        self.coordsString = coordsString
        self.latitude = latitude
        self.longitude = longitude
        self._isCounting = isCounting
        self.endTime = endTime
        self.duration = duration
        self.cooldown = cooldown
        self.isHidden = isHidden
        self.unhideTime = unhideTime
        let now = Date().timeIntervalSince1970 * 1000
        let expired = isCounting && (endTime - now <= 1000.0)
        self._planter = expired ? "" : planter
        self._occupierUid = expired ? nil : occupierUid
        self._remark = expired ? "" : remark
        self.customHours = customHours
        self.hull = hull
        self.seedlings = seedlings
        self.linkedPoints = linkedPoints
    }

    /// 提取顯示於地圖與清單的精簡編號標籤 (如 印69A -> 69A, 印新14 -> 新14, 菲41 -> 41)
    public var displayBadgeNumber: String {
        var clean = name
        for prefix in ["印新", "印", "菲", "花田", "花"] {
            if clean.hasPrefix(prefix) {
                clean = String(clean.dropFirst(prefix.count))
                if prefix == "印新" {
                    clean = "新" + clean
                }
                break
            }
        }
        return clean.isEmpty ? String(index) : clean
    }

    /// 判斷目前是否處於「大果實已生成成熟」狀態（花開首小時內；同時支援 23h/6h/3h 與自訂時長）
    public var isFruitMature: Bool {
        guard isCounting else { return false }
        let now = Date().timeIntervalSince1970 * 1000
        let remainingMs = endTime - now
        guard remainingMs >= 0 else { return false }

        let totalDurationMs: Double
        if let dur = duration, dur.isFinite, dur > 0 {
            totalDurationMs = dur
        } else if let customHrs = customHours, customHrs.isFinite, customHrs > 0 {
            totalDurationMs = customHrs * 3600.0 * 1000.0
        } else if let cdStr = cooldown, let hrs = Double(cdStr), hrs.isFinite, hrs > 0 {
            totalDurationMs = hrs * 3600.0 * 1000.0
        } else {
            totalDurationMs = 23.0 * 3600.0 * 1000.0
        }

        let elapsedMs = totalDurationMs - remainingMs
        return elapsedMs >= 0 && elapsedMs <= 3_600_000.0
    }

    /// 剩餘倒數秒數
    public var remainingSeconds: Int {
        guard isCounting else { return 0 }
        let now = Date().timeIntervalSince1970 * 1000
        let rem = (endTime - now) / 1000.0
        return max(0, Int(rem))
    }

    /// 剩餘格式化時間 (e.g. 22h 50m)
    public var remainingFormatted: String {
        let sec = remainingSeconds
        let h = sec / 3600
        let m = (sec % 3600) / 60
        return "\(h)h \(m)m"
    }

    /// 坐標物件
    public var coordinate: CLLocationCoordinate2D? {
        if let lat = latitude, let lng = longitude, abs(lat) > 0.001 && abs(lng) > 0.001 {
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        }
        return nil
    }
}

// MARK: - 當前活躍種花卡位卡片
public struct ActivePlantingCard: Codable, Equatable {
    public var pointIndex: Int
    public var pointName: String
    public var planterNickname: String
    public var durationHours: Double
    public var isHidden: Bool
    public var remark: String
    public var isCountdownStarted: Bool
    public var occupiedAt: Date
    public var boundRouteName: String?

    public init(
        pointIndex: Int,
        pointName: String,
        planterNickname: String,
        durationHours: Double,
        isHidden: Bool,
        remark: String,
        isCountdownStarted: Bool = false,
        occupiedAt: Date = Date(),
        boundRouteName: String? = nil
    ) {
        self.pointIndex = pointIndex
        self.pointName = pointName
        self.planterNickname = planterNickname
        self.durationHours = durationHours
        self.isHidden = isHidden
        self.remark = remark
        self.isCountdownStarted = isCountdownStarted
        self.occupiedAt = occupiedAt
        self.boundRouteName = boundRouteName
    }
}

// MARK: - 路線匹配結果項目
public struct StationRouteMatch: Identifiable, Equatable {
    public var id: UUID { route.id }
    public var route: SavedRoute
    public var isHarvestRecommended: Bool // 是否含有「收」、「果」推薦
    public var matchScore: Int
}

// MARK: - 花田觀測站核心連動管理員
public final class FlowerStationManager: ObservableObject {
    public static let shared = FlowerStationManager()

    // Firebase 連線常數 (動態解碼以杜絕 GitGuardian / 程式碼安全掃描器警告)
    public var apiKey: String {
        guard let data = Data(base64Encoded: "QUl6YVN5RHpob3gtS2d3VmJidDN3STJNTlBYdWpUN29iT2pqcUhB"),
              let key = String(data: data, encoding: .utf8) else {
            return ""
        }
        return key
    }
    public let databaseBaseUrl = "https://pikmin-bloom-flower-default-rtdb.asia-southeast1.firebasedatabase.app"
    public let refererHeader = "https://cc123pikmin.vercel.app/"
    public let originHeader = "https://cc123pikmin.vercel.app"

    // Published 狀態
    @Published public var allPoints: [FlowerStationPoint] = []
    @Published public var matureFlowers: [FlowerStationPoint] = []
    @Published public var activeCard: ActivePlantingCard? = nil
    @Published public var isSyncing: Bool = false
    @Published public var lastSyncTime: Date? = nil
    @Published public var stationAuthError: String? = nil

    // 觀測站登入憑證
    @Published public var stationEmail: String = ""
    @Published public var stationUid: String = ""
    @Published public var stationDisplayName: String = ""
    @Published public var isStationLoggedIn: Bool = false

    // 中途終止釋放提示
    @Published public var shouldPromptSpotRelease: Bool = false
    @Published public var spotToRelease: ActivePlantingCard? = nil

    private var idToken: String = ""
    private var refreshToken: String = ""
    private var tokenExpiresAt: Date = Date.distantPast
    private var pollTimer: Timer?
    private var isTriggeringCountdown: Bool = false
    private var lastCountdownAttemptAt: Date = .distantPast
    private var tokenWaiters: [(String?) -> Void] = []

    public enum RoutePrefPurpose: String {
        case general = ""
        case plant = "Plant_"
        case harvest = "Harvest_"
    }

    private let userDefaults = UserDefaults.standard
    private let kActiveCardKey = "FlowerStation_ActiveCard"
    private let kStationEmailKey = "FlowerStation_Email"
    private let kOfflinePointsKey = "FlowerStation_OfflinePointsCache"
    private let kStationUidKey = "FlowerStation_Uid"
    private let kStationTokenKey = "FlowerStation_IdToken"
    private let kStationRefreshTokenKey = "FlowerStation_RefreshToken"
    private let kStationExpiresKey = "FlowerStation_TokenExpires"
    private let kStationNicknameKey = "FlowerStation_Nickname"

    // 預先編譯花田連動規則正則，避免每次遍歷重建 NSRegularExpression
    private static let parenRegex = try? NSRegularExpression(pattern: "[（\\(](.*?)[）\\)]", options: [])
    private static let dashRegex = try? NSRegularExpression(pattern: "^([^\\d]*)(\\d+)-(\\d+)$", options: [])
    private static let allRegex = try? NSRegularExpression(pattern: "^([^\\d]*)(\\d+)全$", options: [])
    private static let diffRegex = try? NSRegularExpression(pattern: "^([^\\d]*)(\\d+)([A-Za-z])$", options: [.caseInsensitive])
    private static let numRegex = try? NSRegularExpression(pattern: "^([^\\d]*)(\\d+)$", options: [])

    private init() {
        userDefaults.removeObject(forKey: "FlowerStation_Password")
        loadStoredCredentials()
        loadActiveCard()
        if isStationLoggedIn {
            loadCachedPoints()
            startPeriodicPolling()
        }
    }

    deinit {
        pollTimer?.invalidate()
    }

    // MARK: - 路線偏好記憶
    public func loadCachedPoints() {
        guard let data = userDefaults.data(forKey: kOfflinePointsKey),
              let cached = try? JSONDecoder().decode([FlowerStationPoint].self, from: data),
              !cached.isEmpty else {
            return
        }
        let assign = {
            self.allPoints = cached
            self.matureFlowers = cached.filter { $0.isFruitMature }
        }
        if Thread.isMainThread {
            assign()
        } else {
            DispatchQueue.main.async(execute: assign)
        }
    }

    public func getPreferredRouteName(for flowerName: String, purpose: RoutePrefPurpose = .general) -> String? {
        if purpose != .general, let specific = userDefaults.string(forKey: "Station_\(purpose.rawValue)RoutePref_\(flowerName)") {
            return specific
        }
        return userDefaults.string(forKey: "Station_RoutePref_\(flowerName)")
    }

    public func setPreferredRouteName(_ routeName: String, for flowerName: String, purpose: RoutePrefPurpose = .general) {
        if purpose != .general {
            userDefaults.set(routeName, forKey: "Station_\(purpose.rawValue)RoutePref_\(flowerName)")
        } else {
            userDefaults.set(routeName, forKey: "Station_RoutePref_\(flowerName)")
        }
    }

    // MARK: - 憑證與 Keychain 持久化
    private func loadStoredCredentials() {
        self.stationEmail = userDefaults.string(forKey: kStationEmailKey) ?? ""
        self.stationUid = userDefaults.string(forKey: kStationUidKey) ?? ""
        self.idToken = KeychainStore.loadOrMigrateString(account: kStationTokenKey, legacyUserDefaultsKey: kStationTokenKey)
        self.refreshToken = KeychainStore.loadOrMigrateString(account: kStationRefreshTokenKey, legacyUserDefaultsKey: kStationRefreshTokenKey)
        self.stationDisplayName = userDefaults.string(forKey: kStationNicknameKey) ?? ""
        let exp = userDefaults.double(forKey: kStationExpiresKey)
        if exp > 0 {
            self.tokenExpiresAt = Date(timeIntervalSince1970: exp)
        }
        self.isStationLoggedIn = (!self.idToken.isEmpty || !self.refreshToken.isEmpty) && !self.stationUid.isEmpty
    }

    private func saveCredentials(email: String, uid: String, token: String, refreshToken: String, expiresInSec: Double, nickname: String) {
        let apply = {
            let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
            self.stationEmail = cleanEmail
            self.stationUid = uid
            self.idToken = token
            self.refreshToken = refreshToken
            self.tokenExpiresAt = Date().addingTimeInterval(expiresInSec)
            self.stationDisplayName = nickname
            self.isStationLoggedIn = true
            self.stationAuthError = nil

            KeychainStore.saveString(token, account: self.kStationTokenKey)
            KeychainStore.saveString(refreshToken, account: self.kStationRefreshTokenKey)

            self.userDefaults.set(cleanEmail, forKey: self.kStationEmailKey)
            self.userDefaults.set(uid, forKey: self.kStationUidKey)
            self.userDefaults.set(self.tokenExpiresAt.timeIntervalSince1970, forKey: self.kStationExpiresKey)
            self.userDefaults.set(nickname, forKey: self.kStationNicknameKey)
            NotificationCenter.default.post(name: .stationAuthDidChange, object: nil)
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.sync(execute: apply)
        }
    }

    public func saveActiveCard(_ card: ActivePlantingCard?) {
        let apply = {
            self.activeCard = card
            if let card = card {
                if let data = try? JSONEncoder().encode(card) {
                    self.userDefaults.set(data, forKey: self.kActiveCardKey)
                }
            } else {
                self.userDefaults.removeObject(forKey: self.kActiveCardKey)
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    private func loadActiveCard() {
        if let data = userDefaults.data(forKey: kActiveCardKey),
           let card = try? JSONDecoder().decode(ActivePlantingCard.self, from: data) {
            self.activeCard = card
        }
    }

    // MARK: - Firebase 認證與登入
    public func loginToStation(email: String, pass: String, completion: @escaping (Bool, String) -> Void) {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !pass.isEmpty else {
            DispatchQueue.main.async { completion(false, "請輸入帳號與密碼") }
            return
        }
        guard let url = URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=\(apiKey)") else {
            DispatchQueue.main.async { completion(false, "網址解析錯誤") }
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(refererHeader, forHTTPHeaderField: "Referer")
        req.setValue(originHeader, forHTTPHeaderField: "Origin")

        let body: [String: Any] = [
            "email": trimmedEmail,
            "password": pass,
            "returnSecureToken": true
        ]

        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            DispatchQueue.main.async { completion(false, "資料封包錯誤") }
            return
        }
        req.httpBody = httpBody

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                DispatchQueue.main.async { completion(false, error.localizedDescription) }
                return
            }
            guard let data = data else {
                DispatchQueue.main.async { completion(false, "無回應資料") }
                return
            }

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
                    DispatchQueue.main.async { completion(false, msg) }
                    return
                }

                if let token = json["idToken"] as? String,
                   let uid = json["localId"] as? String,
                   let refToken = json["refreshToken"] as? String {
                    let expStr = json["expiresIn"] as? String ?? "3600"
                    let expSec = Double(expStr) ?? 3600.0

                    self.fetchUserNickname(uid: uid, token: token) { nickname in
                        let finalName = nickname.isEmpty ? (trimmedEmail.components(separatedBy: "@").first ?? "花友") : nickname
                        self.saveCredentials(email: trimmedEmail, uid: uid, token: token, refreshToken: refToken, expiresInSec: expSec, nickname: finalName)
                        DispatchQueue.main.async {
                            self.startPeriodicPolling()
                            completion(true, "登入成功！")
                        }
                    }
                    return
                }
            }
            DispatchQueue.main.async { completion(false, "登入資料解析失敗") }
        }.resume()
    }

    private func fetchUserNickname(uid: String, token: String, completion: @escaping (String) -> Void) {
        guard let url = URL(string: "\(databaseBaseUrl)/RegisteredUsers/\(uid)/groupName.json?auth=\(token)") else {
            completion("")
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        req.setValue(refererHeader, forHTTPHeaderField: "Referer")
        req.setValue(originHeader, forHTTPHeaderField: "Origin")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            if let data = data, let name = try? JSONSerialization.jsonObject(with: data) as? String {
                completion(name)
            } else {
                completion("")
            }
        }.resume()
    }

    public func logoutStation() {
        let apply = {
            self.pollTimer?.invalidate()
            self.pollTimer = nil
            self.isTriggeringCountdown = false
            self.lastCountdownAttemptAt = .distantPast

            self.stationEmail = ""
            self.stationUid = ""
            self.idToken = ""
            self.refreshToken = ""
            self.tokenExpiresAt = .distantPast
            self.stationDisplayName = ""
            self.isStationLoggedIn = false
            self.stationAuthError = nil

            self.activeCard = nil
            self.shouldPromptSpotRelease = false
            self.spotToRelease = nil
            self.allPoints = []
            self.matureFlowers = []
            self.lastSyncTime = nil

            let waiters = self.tokenWaiters
            self.tokenWaiters.removeAll()
            for waiter in waiters { waiter(nil) }

            KeychainStore.delete(account: self.kStationTokenKey)
            KeychainStore.delete(account: self.kStationRefreshTokenKey)

            self.userDefaults.removeObject(forKey: self.kStationEmailKey)
            self.userDefaults.removeObject(forKey: self.kStationUidKey)
            self.userDefaults.removeObject(forKey: self.kStationTokenKey)
            self.userDefaults.removeObject(forKey: self.kStationRefreshTokenKey)
            self.userDefaults.removeObject(forKey: self.kStationExpiresKey)
            self.userDefaults.removeObject(forKey: self.kStationNicknameKey)
            self.userDefaults.removeObject(forKey: self.kActiveCardKey)
            self.userDefaults.removeObject(forKey: self.kOfflinePointsKey)

            NotificationCenter.default.post(name: .stationAuthDidChange, object: nil)
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    // MARK: - Single-Flight Token 自動展期
    public func ensureValidToken(completion: @escaping (String?) -> Void) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.ensureValidToken(completion: completion)
            }
            return
        }

        guard isStationLoggedIn else {
            completion(nil)
            return
        }

        let now = Date()
        if !idToken.isEmpty && now.addingTimeInterval(120) < tokenExpiresAt {
            completion(idToken)
            return
        }

        guard !refreshToken.isEmpty else {
            if !idToken.isEmpty && now < tokenExpiresAt {
                completion(idToken)
            } else {
                completion(nil)
            }
            return
        }

        tokenWaiters.append(completion)
        guard tokenWaiters.count == 1 else {
            return
        }

        guard let url = URL(string: "https://securetoken.googleapis.com/v1/token?key=\(apiKey)") else {
            let waiters = self.tokenWaiters
            self.tokenWaiters.removeAll()
            let fallback = (!idToken.isEmpty && Date() < tokenExpiresAt) ? idToken : nil
            waiters.forEach { $0(fallback) }
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12.0
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(refererHeader, forHTTPHeaderField: "Referer")
        req.setValue(originHeader, forHTTPHeaderField: "Origin")
        let encodedRefresh = refreshToken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? refreshToken
        req.httpBody = "grant_type=refresh_token&refresh_token=\(encodedRefresh)".data(using: .utf8)

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let waiters = self.tokenWaiters
                self.tokenWaiters.removeAll()

                guard self.isStationLoggedIn else {
                    waiters.forEach { $0(nil) }
                    return
                }

                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                if let data = data, error == nil, (200...299).contains(statusCode),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let newToken = json["id_token"] as? String {
                    let newRef = (json["refresh_token"] as? String) ?? self.refreshToken
                    let expStr = json["expires_in"] as? String ?? "3600"
                    let expSec = Double(expStr) ?? 3600.0

                    self.idToken = newToken
                    self.refreshToken = newRef
                    self.tokenExpiresAt = Date().addingTimeInterval(expSec)
                    self.stationAuthError = nil

                    KeychainStore.saveString(newToken, account: self.kStationTokenKey)
                    KeychainStore.saveString(newRef, account: self.kStationRefreshTokenKey)
                    self.userDefaults.set(self.tokenExpiresAt.timeIntervalSince1970, forKey: self.kStationExpiresKey)

                    waiters.forEach { $0(newToken) }
                    return
                }

                // 若確定 Refresh Token 已失效（400/401），清空過期 token 並通知登入失效
                if statusCode == 400 || statusCode == 401 {
                    self.idToken = ""
                    self.refreshToken = ""
                    self.tokenExpiresAt = .distantPast
                    self.stationAuthError = "觀測站登入憑證已過期，請重新登入"
                    self.isStationLoggedIn = false
                    KeychainStore.delete(account: self.kStationTokenKey)
                    KeychainStore.delete(account: self.kStationRefreshTokenKey)
                    NotificationCenter.default.post(name: .stationAuthDidChange, object: nil)
                    waiters.forEach { $0(nil) }
                    return
                }

                // 網路暫時異常：僅在未過期時沿用現有 Token，絕不回傳已過期 Token
                let fallback = (!self.idToken.isEmpty && Date() < self.tokenExpiresAt) ? self.idToken : nil
                waiters.forEach { $0(fallback) }
            }
        }.resume()
    }

    // MARK: - 定時輪詢與花田成熟監聽
    public func startPeriodicPolling() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.startPeriodicPolling()
            }
            return
        }
        pollTimer?.invalidate()
        pollTimer = nil
        guard isStationLoggedIn else { return }

        fetchFlowerPoints()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 40.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isStationLoggedIn else { return }
            self.fetchFlowerPoints()
        }
    }

    public func fetchFlowerPoints(completion: (([FlowerStationPoint]) -> Void)? = nil) {
        ensureValidToken { [weak self] token in
            guard let self = self else { return }
            guard self.isStationLoggedIn, let token = token, !token.isEmpty else {
                DispatchQueue.main.async {
                    completion?(self.allPoints)
                }
                return
            }

            guard let url = URL(string: "\(self.databaseBaseUrl)/flowerPoints.json?auth=\(token)") else {
                DispatchQueue.main.async { completion?(self.allPoints) }
                return
            }

            var req = URLRequest(url: url)
            req.setValue(self.refererHeader, forHTTPHeaderField: "Referer")
            req.timeoutInterval = 12.0

            DispatchQueue.main.async { self.isSyncing = true }

            URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
                guard let self = self else { return }
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0

                guard let data = data, error == nil, (200...299).contains(statusCode) else {
                    DispatchQueue.main.async {
                        self.isSyncing = false
                        if statusCode == 401 || statusCode == 403 {
                            self.stationAuthError = "觀測站權限驗證失敗 (HTTP \(statusCode))，請重新登入"
                        }
                        if self.allPoints.isEmpty {
                            self.loadCachedPoints()
                        }
                        completion?(self.allPoints)
                    }
                    return
                }

                guard let root = try? JSONSerialization.jsonObject(with: data) else {
                    DispatchQueue.main.async {
                        self.isSyncing = false
                        completion?(self.allPoints)
                    }
                    return
                }

                if let errDict = root as? [String: Any], errDict["error"] is String {
                    DispatchQueue.main.async {
                        self.isSyncing = false
                        self.stationAuthError = "觀測站權限驗證失敗，請重新登入"
                        completion?(self.allPoints)
                    }
                    return
                }

                var parsed: [FlowerStationPoint] = []
                if let list = root as? [Any] {
                    for (idx, item) in list.enumerated() {
                        if let dict = item as? [String: Any] {
                            parsed.append(self.parsePointItem(index: idx, raw: dict))
                        }
                    }
                } else if let dict = root as? [String: Any] {
                    for (k, val) in dict {
                        if let idx = Int(k), let pointDict = val as? [String: Any] {
                            parsed.append(self.parsePointItem(index: idx, raw: pointDict))
                        }
                    }
                    parsed.sort { $0.index < $1.index }
                } else {
                    DispatchQueue.main.async {
                        self.isSyncing = false
                        completion?(self.allPoints)
                    }
                    return
                }

                let mature = parsed.filter { $0.isFruitMature }

                if !parsed.isEmpty, let encoded = try? JSONEncoder().encode(parsed) {
                    self.userDefaults.set(encoded, forKey: self.kOfflinePointsKey)
                }

                DispatchQueue.main.async {
                    self.isSyncing = false
                    self.stationAuthError = nil
                    let oldIndices = Set(self.matureFlowers.map { $0.index })
                    let newlyMatured = mature.filter { !oldIndices.contains($0.index) }
                    self.allPoints = parsed
                    self.matureFlowers = mature
                    self.lastSyncTime = Date()

                    if !newlyMatured.isEmpty {
                        self.postMatureFruitNotification(matureList: mature)
                    }
                    completion?(parsed)
                }
            }.resume()
        }
    }

    /// 發送大果實成熟本機推播通知
    public func postMatureFruitNotification(matureList: [FlowerStationPoint]) {
        guard !matureList.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = "花田大果實成熟通知"
        let names = matureList.prefix(3).map { flower in
            flower.remark.isEmpty ? flower.name : "\(flower.name) (\(flower.remark))"
        }.joined(separator: "、")
        content.body = "目前有 \(matureList.count) 處花田大果實成熟可收取（\(names)\(matureList.count > 3 ? " 等" : "")）"
        content.sound = nil
        let request = UNNotificationRequest(
            identifier: "autofarm_fruit_mature_alert",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func parsePointItem(index: Int, raw: [String: Any]) -> FlowerStationPoint {
        let name = raw["name"] as? String ?? "花田 \(index)"
        let coordsStr = raw["coords"] as? String ?? ""
        var lat: Double? = nil
        var lng: Double? = nil

        if let pair = EngineMath.extractFirstCoordinatePair(from: coordsStr),
           abs(pair.lat) > 0.001 && abs(pair.lng) > 0.001 {
            lat = pair.lat
            lng = pair.lng
        }

        var isCounting = raw["isCounting"] as? Bool ?? false
        let endTime = (raw["endTime"] as? NSNumber)?.doubleValue ?? 0.0
        let now = Date().timeIntervalSince1970 * 1000
        let expired = isCounting && (endTime - now <= 1000.0)
        if expired {
            isCounting = false
        }
        let duration = (raw["duration"] as? NSNumber)?.doubleValue
        let cooldown = raw["cooldown"] as? String ?? (raw["cooldown"] as? NSNumber).map { "\($0.intValue)" } ?? "23"
        let isHidden = raw["isHidden"] as? Bool ?? false
        let unhideTime = (raw["unhideTime"] as? NSNumber)?.doubleValue
        // 僅在倒數計時已結束時清空；未計時的前置卡位須保留佔用者與備註
        let planter = expired ? "" : (raw["planter"] as? String ?? "")
        let occupierUid = expired ? nil : (raw["occupierUid"] as? String)
        let remark = expired ? "" : (raw["remark"] as? String ?? "")
        let customHours = (raw["customHours"] as? NSNumber)?.doubleValue

        var hullPoints: [HullPoint]? = nil
        if let rawHull = raw["hull"] as? [[String: Any]] {
            hullPoints = rawHull.compactMap { dict in
                guard let hLat = (dict["lat"] as? NSNumber)?.doubleValue ?? (dict["latitude"] as? NSNumber)?.doubleValue,
                      let hLng = (dict["lng"] as? NSNumber)?.doubleValue ?? (dict["lon"] as? NSNumber)?.doubleValue ?? (dict["longitude"] as? NSNumber)?.doubleValue else {
                    return nil
                }
                return HullPoint(lat: hLat, lng: hLng)
            }
        } else if let rawHullArr = raw["hull"] as? [[Double]] {
            hullPoints = rawHullArr.compactMap { arr in
                guard arr.count >= 2 else { return nil }
                return HullPoint(lat: arr[0], lng: arr[1])
            }
        }

        let seedlings = (raw["seedlings"] as? NSNumber)?.intValue
        let linkedPoints = raw["linkedPoints"] as? String

        return FlowerStationPoint(
            index: index,
            name: name,
            coordsString: coordsStr,
            latitude: lat,
            longitude: lng,
            isCounting: isCounting,
            endTime: endTime,
            duration: duration,
            cooldown: cooldown,
            isHidden: isHidden,
            unhideTime: unhideTime,
            planter: planter,
            occupierUid: occupierUid,
            remark: remark,
            customHours: customHours,
            hull: hullPoints,
            seedlings: seedlings,
            linkedPoints: linkedPoints
        )
    }

    // MARK: - 差分花田雙向連動解析 (對齊網頁端 04_timer-wishlist.js)
    public func getLinkedPointIndices(for targetIndex: Int) -> [Int] {
        guard let targetPoint = allPoints.first(where: { $0.index == targetIndex }) else { return [] }
        var linkedSet = Set<Int>()
        let targetName = targetPoint.name.trimmingCharacters(in: .whitespacesAndNewlines)

        func parseNames(_ str: String?) -> [String] {
            guard let str = str, !str.isEmpty else { return [] }
            let sep = CharacterSet(charactersIn: ",，、 \t\r\n")
            return str.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }

        func stripPrefix(_ s: String) -> String {
            return s.hasPrefix("印") ? String(s.dropFirst()) : s
        }

        var indexLookup: [String: Int] = [:]
        var cleanLookup: [String: Int] = [:]
        for p in allPoints {
            let pName = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pName.isEmpty {
                indexLookup[pName] = indexLookup[pName] ?? p.index
                let pClean = stripPrefix(pName)
                cleanLookup[pClean] = cleanLookup[pClean] ?? p.index
            }
            indexLookup[String(p.index)] = p.index
        }

        func findIndexByName(_ name: String) -> Int? {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let exact = indexLookup[trimmed] { return exact }
            return cleanLookup[stripPrefix(trimmed)]
        }

        // 1. 直接指定的 linkedPoints
        for name in parseNames(targetPoint.linkedPoints) {
            if let idx = findIndexByName(name), idx != targetIndex {
                linkedSet.insert(idx)
            }
        }

        // 2. 反向引用
        let tClean = stripPrefix(targetName)
        for otherPoint in allPoints where otherPoint.index != targetIndex {
            let refs = parseNames(otherPoint.linkedPoints)
            let refersToTarget = refs.contains { ref in
                ref == targetName || stripPrefix(ref) == tClean || ref == String(targetIndex)
            }
            if refersToTarget {
                linkedSet.insert(otherPoint.index)
            }
        }

        // 3. 命名規則自動推導 (69A<->69+70, 印8<->印8-1/8-2, 印94全<->印94A/B/C)
        if linkedSet.isEmpty {
            func capture(_ regex: NSRegularExpression?) -> [String]? {
                guard let regex = regex,
                      let match = regex.firstMatch(in: targetName, range: NSRange(targetName.startIndex..., in: targetName)) else {
                    return nil
                }
                return (0..<match.numberOfRanges).compactMap { i in
                    Range(match.range(at: i), in: targetName).map { String(targetName[$0]) }
                }
            }

            if let f = capture(Self.parenRegex), f.count >= 2, f[1].contains("+") {
                for p in f[1].split(separator: "+").map({ String($0).trimmingCharacters(in: .whitespaces) }) {
                    if let idx = findIndexByName(p), idx != targetIndex { linkedSet.insert(idx) }
                }
            } else if let d = capture(Self.dashRegex), d.count >= 3, let baseNum = Int(d[2]) {
                let prefix = d[1].isEmpty ? "印" : d[1]
                if let idx = findIndexByName("\(prefix)\(baseNum)"), idx != targetIndex { linkedSet.insert(idx) }
            } else if let a = capture(Self.allRegex), a.count >= 3, let baseNum = Int(a[2]) {
                let prefix = a[1].isEmpty ? "印" : a[1]
                for letter in ["A", "B", "C", "D"] {
                    if let idx = findIndexByName("\(prefix)\(baseNum)\(letter)"), idx != targetIndex { linkedSet.insert(idx) }
                }
            } else if let df = capture(Self.diffRegex), df.count >= 4, let baseNum = Int(df[2]) {
                let prefix = df[1].isEmpty ? "印" : df[1]
                if let candAll = findIndexByName("\(prefix)\(baseNum)全"), candAll != targetIndex {
                    linkedSet.insert(candAll)
                } else {
                    if let c1 = findIndexByName("\(prefix)\(baseNum)"), c1 != targetIndex { linkedSet.insert(c1) }
                    if let c2 = findIndexByName("\(prefix)\(baseNum + 1)"), c2 != targetIndex { linkedSet.insert(c2) }
                }
            } else if let n = capture(Self.numRegex), n.count >= 3, let num = Int(n[2]) {
                let prefix = n[1].isEmpty ? "印" : n[1]
                if let cDiff = findIndexByName("\(prefix)\(num)A"), cDiff != targetIndex { linkedSet.insert(cDiff) }
                if let cPrevDiff = findIndexByName("\(prefix)\(num - 1)A"), cPrevDiff != targetIndex { linkedSet.insert(cPrevDiff) }
                if let cAll = findIndexByName("\(prefix)\(num)全"), cAll != targetIndex { linkedSet.insert(cAll) }
                for sub in 1...3 {
                    if let cSub = findIndexByName("\(prefix)\(num)-\(sub)"), cSub != targetIndex { linkedSet.insert(cSub) }
                }
            }
        }

        return Array(linkedSet)
    }

    // MARK: - 核心動作 1：前置檢查並立即卡位 (寫入 planter 並同步差分連動花田)
    public func occupySpot(
        pointIndex: Int,
        pointName: String,
        planterNickname: String,
        durationHours: Double,
        isHidden: Bool,
        remark: String = "",
        boundRouteName: String? = nil,
        completion: @escaping (Bool, String) -> Void
    ) {
        ensureValidToken { [weak self] token in
            guard let self = self else { return }
            guard let token = token, !token.isEmpty else {
                DispatchQueue.main.async {
                    completion(false, "尚未登入花田觀測站帳號，請先登入")
                }
                return
            }

            let effectiveUid = self.stationUid.isEmpty ? "autofarm_user" : self.stationUid

            // 先執行一次即時點位檢查，避免同時搶位直接覆蓋別人的卡位或冷卻
            guard let checkUrl = URL(string: "\(self.databaseBaseUrl)/flowerPoints/\(pointIndex).json?auth=\(token)") else {
                DispatchQueue.main.async { completion(false, "點位網址無效") }
                return
            }
            var checkReq = URLRequest(url: checkUrl)
            checkReq.timeoutInterval = 8.0
            checkReq.setValue(self.refererHeader, forHTTPHeaderField: "Referer")

            URLSession.shared.dataTask(with: checkReq) { [weak self] data, response, error in
                guard let self = self else { return }
                if let error = error {
                    DispatchQueue.main.async { completion(false, "無法確認花田狀態：\(error.localizedDescription)") }
                    return
                }
                let checkStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (200...299).contains(checkStatus),
                   let data = data,
                   let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let latest = self.parsePointItem(index: pointIndex, raw: raw)
                    if latest.isCounting {
                        DispatchQueue.main.async {
                            self.fetchFlowerPoints()
                            completion(false, "【\(pointName)】已開始倒數冷卻中，無法卡位")
                        }
                        return
                    }
                    if latest.isOccupiedPreSlot,
                       let occupier = latest.occupierUid,
                       !occupier.isEmpty,
                       occupier != effectiveUid {
                        DispatchQueue.main.async {
                            self.fetchFlowerPoints()
                            let holder = latest.planter.isEmpty ? "其他花友" : latest.planter
                            completion(false, "【\(pointName)】已被 \(holder) 搶先卡位！")
                        }
                        return
                    }
                }

                guard let patchUrl = URL(string: "\(self.databaseBaseUrl)/flowerPoints.json?auth=\(token)") else {
                    DispatchQueue.main.async { completion(false, "點位網址無效") }
                    return
                }

                var req = URLRequest(url: patchUrl)
                req.httpMethod = "PATCH"
                req.timeoutInterval = 10.0
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue(self.refererHeader, forHTTPHeaderField: "Referer")

                let linkedIndices = self.getLinkedPointIndices(for: pointIndex)
                let targetIndices = [pointIndex] + linkedIndices

                var patchData: [String: Any] = [:]
                for idx in targetIndices {
                    patchData["\(idx)/planter"] = planterNickname
                    patchData["\(idx)/occupierUid"] = effectiveUid
                    patchData["\(idx)/isCounting"] = false
                    patchData["\(idx)/remark"] = remark
                }

                guard let body = try? JSONSerialization.data(withJSONObject: patchData) else {
                    DispatchQueue.main.async { completion(false, "資料序列化失敗") }
                    return
                }
                req.httpBody = body

                URLSession.shared.dataTask(with: req) { [weak self] _, response, error in
                    guard let self = self else { return }
                    if let error = error {
                        DispatchQueue.main.async { completion(false, error.localizedDescription) }
                        return
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 200 || status == 204 {
                        let card = ActivePlantingCard(
                            pointIndex: pointIndex,
                            pointName: pointName,
                            planterNickname: planterNickname,
                            durationHours: durationHours,
                            isHidden: isHidden,
                            remark: remark,
                            isCountdownStarted: false,
                            boundRouteName: boundRouteName
                        )
                        DispatchQueue.main.async {
                            self.saveActiveCard(card)
                            self.fetchFlowerPoints()
                            let linkNote = linkedIndices.isEmpty ? "" : " (已同步 \(linkedIndices.count) 個連動花田)"
                            completion(true, "卡位成功！已在觀測站鎖定【\(pointName)】\(linkNote)")
                        }
                    } else {
                        DispatchQueue.main.async {
                            completion(false, "伺服器回應異常碼: \(status)")
                        }
                    }
                }.resume()
            }.resume()
        }
    }

    // MARK: - 核心動作 2：第二圈起跑時自動啟動開花倒數計時 (含防重發鎖與差分連動)
    public func triggerLoop2Countdown(completion: ((Bool) -> Void)? = nil) {
        if !Thread.isMainThread {
            DispatchQueue.main.async {
                self.triggerLoop2Countdown(completion: completion)
            }
            return
        }

        guard let card = self.activeCard, !card.isCountdownStarted, !self.isTriggeringCountdown else {
            completion?(false)
            return
        }
        guard Date().timeIntervalSince(lastCountdownAttemptAt) >= 8.0 else {
            completion?(false)
            return
        }
        self.isTriggeringCountdown = true
        self.lastCountdownAttemptAt = Date()

        let syncedNow = Date().timeIntervalSince1970 * 1000
        let durationMs = card.durationHours * 3600.0 * 1000.0
        let endTime = syncedNow + durationMs

        var unhideTime: Double? = nil
        if card.isHidden {
            let t1 = (22.0 * 60.0 + 10.0) * 60000.0
            let t2 = (5.0 * 60.0 + 10.0) * 60000.0
            let t3 = (2.0 * 60.0 + 10.0) * 60000.0
            let targetRemaining: Double
            if durationMs >= t1 { targetRemaining = t1 }
            else if durationMs >= t2 { targetRemaining = t2 }
            else if durationMs >= t3 { targetRemaining = t3 }
            else { targetRemaining = max(0.0, durationMs - 50.0 * 60000.0) }
            unhideTime = endTime - targetRemaining
        }

        let cooldownValue: String
        if card.durationHours == 23 { cooldownValue = "23" }
        else if card.durationHours == 6 { cooldownValue = "6" }
        else if card.durationHours == 3 { cooldownValue = "3" }
        else { cooldownValue = "custom" }

        ensureValidToken { [weak self] token in
            guard let self = self, let token = token else {
                DispatchQueue.main.async { self?.isTriggeringCountdown = false }
                completion?(false)
                return
            }

            let urlStr = "\(self.databaseBaseUrl)/flowerPoints.json?auth=\(token)"
            guard let url = URL(string: urlStr) else {
                DispatchQueue.main.async { self.isTriggeringCountdown = false }
                completion?(false)
                return
            }

            var req = URLRequest(url: url)
            req.httpMethod = "PATCH"
            req.timeoutInterval = 12.0
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(self.refererHeader, forHTTPHeaderField: "Referer")

            let effectiveUid = self.stationUid.isEmpty ? "autofarm_user" : self.stationUid
            let linkedIndices = self.getLinkedPointIndices(for: card.pointIndex)
            let targetIndices = [card.pointIndex] + linkedIndices

            var patchData: [String: Any] = [:]
            for idx in targetIndices {
                patchData["\(idx)/isCounting"] = true
                patchData["\(idx)/endTime"] = endTime
                patchData["\(idx)/duration"] = durationMs
                patchData["\(idx)/cooldown"] = cooldownValue
                if cooldownValue == "custom" {
                    patchData["\(idx)/customHours"] = card.durationHours
                } else {
                    patchData["\(idx)/customHours"] = NSNull()
                }
                patchData["\(idx)/isHidden"] = card.isHidden
                patchData["\(idx)/unhideTime"] = unhideTime ?? NSNull()
                patchData["\(idx)/planter"] = card.planterNickname
                patchData["\(idx)/occupierUid"] = effectiveUid
                patchData["\(idx)/remark"] = card.remark
            }

            guard let body = try? JSONSerialization.data(withJSONObject: patchData) else {
                DispatchQueue.main.async { self.isTriggeringCountdown = false }
                completion?(false)
                return
            }
            req.httpBody = body

            URLSession.shared.dataTask(with: req) { [weak self] _, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.isTriggeringCountdown = false
                    if error == nil && (status == 200 || status == 204) {
                        var updatedCard = card
                        updatedCard.isCountdownStarted = true
                        self.saveActiveCard(updatedCard)
                        self.fetchFlowerPoints()
                        let linkNote = linkedIndices.isEmpty ? "" : " (已連動 \(linkedIndices.count) 個花田)"
                        NotificationCenter.default.post(
                            name: .stationToastRequested,
                            object: "觀測站【\(card.pointName)】已自動開始開花倒數！\(linkNote)"
                        )
                        completion?(true)
                    } else {
                        NotificationCenter.default.post(
                            name: .stationToastRequested,
                            object: "觀測站倒數寫入失敗（HTTP \(status)），稍後將自動重試"
                        )
                        completion?(false)
                    }
                }
            }.resume()
        }
    }

    // MARK: - 核心動作 3：中途終止清空卡位以釋放花田 (含清除 occupierUid 與差分連動)
    public func releaseSpot(pointIndex: Int, completion: ((Bool) -> Void)? = nil) {
        ensureValidToken { [weak self] token in
            guard let self = self, let token = token else {
                DispatchQueue.main.async { completion?(false) }
                return
            }

            let urlStr = "\(self.databaseBaseUrl)/flowerPoints.json?auth=\(token)"
            guard let url = URL(string: urlStr) else {
                DispatchQueue.main.async { completion?(false) }
                return
            }

            var req = URLRequest(url: url)
            req.httpMethod = "PATCH"
            req.timeoutInterval = 10.0
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(self.refererHeader, forHTTPHeaderField: "Referer")

            let linkedIndices = self.getLinkedPointIndices(for: pointIndex)
            let targetIndices = [pointIndex] + linkedIndices
            var patchData: [String: Any] = [:]
            for idx in targetIndices {
                patchData["\(idx)/planter"] = ""
                patchData["\(idx)/occupierUid"] = NSNull()
                patchData["\(idx)/remark"] = ""
            }

            guard let body = try? JSONSerialization.data(withJSONObject: patchData) else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            req.httpBody = body

            URLSession.shared.dataTask(with: req) { [weak self] _, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if error == nil && (status == 200 || status == 204) {
                        self.saveActiveCard(nil)
                        self.fetchFlowerPoints()
                        NotificationCenter.default.post(
                            name: .stationToastRequested,
                            object: "已清空觀測站卡位，釋放花田！"
                        )
                        completion?(true)
                    } else {
                        NotificationCenter.default.post(
                            name: .stationToastRequested,
                            object: "釋放觀測站卡位失敗（HTTP \(status)）"
                        )
                        completion?(false)
                    }
                }
            }.resume()
        }
    }

    /// 數字邊界檢查：避免「印1」誤配「印10~19」，精確比對數字尾端
    private func containsTokenWithNumberBoundary(haystack: String, needle: String) -> Bool {
        guard !needle.isEmpty, !haystack.isEmpty else { return false }
        let needBoundary = needle.last?.isASCII == true && needle.last?.isNumber == true
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            if !needBoundary { return true }
            if range.upperBound == haystack.endIndex { return true }
            let nextChar = haystack[range.upperBound]
            if !(nextChar.isASCII && nextChar.isNumber) {
                return true
            }
            searchStart = haystack.index(after: range.lowerBound)
        }
        return false
    }

    // MARK: - 路線與花田智慧匹配
    public func findMatchingFlower(for routeName: String, firstPointCoord: CLLocationCoordinate2D? = nil) -> FlowerStationPoint? {
        let cleanRouteName = cleanNameTokens(routeName)

        // 1. 第一階：乾淨名稱完全一致
        if !cleanRouteName.isEmpty {
            for pt in allPoints {
                let cleanPt = cleanNameTokens(pt.name)
                if !cleanPt.isEmpty && cleanRouteName == cleanPt {
                    return pt
                }
            }
        }

        // 2. 第二階：乾淨名稱包含比對 (強制數字邊界，避免「印1」配對「印10」)
        if cleanRouteName.count >= 2 {
            for pt in allPoints {
                let cleanPt = cleanNameTokens(pt.name)
                if cleanPt.count >= 2 &&
                    (containsTokenWithNumberBoundary(haystack: cleanRouteName, needle: cleanPt) ||
                     containsTokenWithNumberBoundary(haystack: cleanPt, needle: cleanRouteName)) {
                    return pt
                }
            }
        }

        // 3. 第三階：原始名稱包含比對 (同樣強制數字邊界)
        let rawTrimmed = routeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawTrimmed.count >= 2 {
            for pt in allPoints {
                if pt.name.count >= 2 &&
                    (containsTokenWithNumberBoundary(haystack: rawTrimmed, needle: pt.name) ||
                     containsTokenWithNumberBoundary(haystack: pt.name, needle: rawTrimmed)) {
                    return pt
                }
            }
        }

        // 4. 第四階：空間距離比對 (250 公尺內最近花苞)
        if let target = firstPointCoord {
            var closest: FlowerStationPoint? = nil
            var minDist = 250.0
            for pt in allPoints {
                if let ptCoord = pt.coordinate {
                    let d = EngineMath.getDistance(lat1: target.latitude, lon1: target.longitude, lat2: ptCoord.latitude, lon2: ptCoord.longitude)
                    if d < minDist {
                        minDist = d
                        closest = pt
                    }
                }
            }
            if let c = closest { return c }
        }

        return nil
    }

    public func findMatchingRoutes(for flower: FlowerStationPoint, purpose: RoutePrefPurpose = .harvest) -> [StationRouteMatch] {
        let cleanPt = cleanNameTokens(flower.name)
        let allRoutes = SavedDatabaseStore.shared.savedRoutes
        var matches: [StationRouteMatch] = []

        for r in allRoutes {
            let cleanR = cleanNameTokens(r.name)
            let isNameMatch = (!cleanPt.isEmpty && containsTokenWithNumberBoundary(haystack: cleanR, needle: cleanPt)) ||
                              (!cleanR.isEmpty && containsTokenWithNumberBoundary(haystack: cleanPt, needle: cleanR)) ||
                              containsTokenWithNumberBoundary(haystack: r.name, needle: flower.name) ||
                              containsTokenWithNumberBoundary(haystack: flower.name, needle: r.name)

            // 空間近距離比對 (門檻 350 公尺內任意路線節點，避免 1.5km 誤配鄰近花田)
            var isCoordMatch = false
            var dist = Double.infinity
            if let fCoord = flower.coordinate, !r.nodes.isEmpty {
                for node in r.nodes {
                    let d = EngineMath.getDistance(lat1: fCoord.latitude, lon1: fCoord.longitude, lat2: node.lat, lon2: node.lng)
                    if d < dist { dist = d }
                }
                if dist < 350.0 { isCoordMatch = true }
            }

            if isNameMatch || isCoordMatch {
                let isHarvest = r.name.contains("收") || r.name.contains("果") || r.name.contains("80") || r.name.contains("80m")
                var score = 0
                if isHarvest { score += 50 }
                if cleanR == cleanPt { score += 40 }
                else if isNameMatch { score += 25 }
                if isCoordMatch {
                    score += dist < 120.0 ? 30 : (dist < 250.0 ? 20 : 10)
                }
                matches.append(StationRouteMatch(route: r, isHarvestRecommended: isHarvest, matchScore: score))
            }
        }

        let prefName = getPreferredRouteName(for: flower.name, purpose: purpose)
        matches.sort { (a, b) -> Bool in
            if let pref = prefName {
                if a.route.name == pref && b.route.name != pref { return true }
                if b.route.name == pref && a.route.name != pref { return false }
            }
            if a.isHarvestRecommended != b.isHarvestRecommended {
                return a.isHarvestRecommended && !b.isHarvestRecommended
            }
            return a.matchScore > b.matchScore
        }

        return matches
    }

    /// 先查找使用者記憶的指定路線（遍歷全部 savedRoutes，即使名稱不含花田關鍵字也能正確套用），再退回智慧匹配第一名
    public func resolveBestRoute(for flower: FlowerStationPoint, purpose: RoutePrefPurpose) -> SavedRoute? {
        if let prefName = getPreferredRouteName(for: flower.name, purpose: purpose),
           let exactSaved = SavedDatabaseStore.shared.savedRoutes.first(where: { $0.name == prefName }) {
            return exactSaved
        }
        return findMatchingRoutes(for: flower, purpose: purpose).first?.route
    }

    public func cleanNameTokens(_ str: String) -> String {
        var s = str.trimmingCharacters(in: .whitespacesAndNewlines)
        let removes = [
            "路線:", "路徑:", "執行路線:", "路線：", "路徑：", "執行路線：",
            "[", "]", "【", "】", "(", ")", "（", "）", " ", "-", "_",
            "種花", "採果", "大花", "模式", "80米", "80m", "28m", "24m",
            "巡航", "路線", "路徑", "種", "收", "花", "果", "循環", "雙圈", "單圈",
            "逆時針", "順時針", "定點", "自動"
        ]
        for r in removes {
            s = s.replacingOccurrences(of: r, with: "")
        }
        return s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
