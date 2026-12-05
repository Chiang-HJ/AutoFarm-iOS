import Foundation
import CoreLocation
import Combine
import SwiftUI
import UIKit
import UserNotifications

public struct HandshakeAlertInfo: Identifiable {
    public let id = UUID()
    public let title: String
    public let message: String
    public let actionName: String

    public init(title: String, message: String, actionName: String) {
        self.title = title
        self.message = message
        self.actionName = actionName
    }
}

public final class AutoFarmSession: ObservableObject {
    public static let shared = AutoFarmSession()

    private static let kDeviceIPKey = "AutoFarm_DeviceIP"
    private static let kSpeedKmhKey = "AutoFarm_SpeedKmh"
    private static let kShowJoystickKey = "AutoFarm_ShowVirtualJoystick"

    // Handshake Alert State
    @Published public var handshakeAlertInfo: HandshakeAlertInfo? = nil
    @Published public var isToastError: Bool = false

    // MARK: - Published State (Main Thread Owned)
    @Published public var currentLat: Double = 25.033964
    @Published public var currentLng: Double = 121.564468
    @Published public var isSimulatingLocation: Bool = false {
        didSet {
            let val = isSimulatingLocation
            engineQueue.async { self.engineIsSimulating = val }
        }
    }
    @Published public var isRoutePaused: Bool = true {
        didSet {
            let val = isRoutePaused
            engineQueue.async { self.engineIsPaused = val }
            refreshKeepAliveAccuracy()
        }
    }

    @Published public var activeRouteId: UUID? = nil
    @Published public var activeRouteName: String = "無路線"
    @Published public var routePoints: [RouteNode] = []
    @Published public var originalBasePoints: [RouteNode] = []
    @Published public var currentRouteIndex: Int = 0
    @Published public var routeLoopTarget: Int = 0 // 0 = 無限
    @Published public var routeCurrentLoop: Int = 0
    @Published public var cooldownRemainingSec: Int = 0
    @Published public var speedKmh: Double = {
        let saved = UserDefaults.standard.double(forKey: kSpeedKmhKey)
        return saved > 0 ? min(max(saved, 1.0), 100.0) : 18.0
    }() {
        didSet {
            let clamped = min(max(speedKmh, 1.0), 100.0)
            if clamped != speedKmh {
                speedKmh = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.kSpeedKmhKey)
            controlLock.lock()
            lockedSpeedKmh = clamped
            controlLock.unlock()
        }
    }

    @Published public var cameraCenterTrigger: Int = 0
    @Published public var cameraRouteBoundsTrigger: Int = 0

    @Published public var executionMode: Int = 0 // 0: 直線, 1: 種花, 2: 果實, 3: 同心圓
    @Published public var loopMode: LoopMode = .closedLoop
    @Published public var fruitWalkDistance: Double = 80.0
    @Published public var flowerSettings: MultiFlowerSettings = MultiFlowerSettings.loadSaved()

    @Published public var etaString: String = "--:--"
    @Published public var toastMessage: String? = nil

    // Joystick
    @Published public var isJoystickEnabled: Bool = false
    @Published public var joystickAngle: Double = 0.0 {
        didSet {
            let val = joystickAngle
            controlLock.lock()
            lockedJoyAngle = val
            controlLock.unlock()
        }
    }
    @Published public var joystickIntensity: Double = 0.0 {
        didSet {
            let wasMoving = lockedJoyIntensity > 0
            let val = joystickIntensity
            controlLock.lock()
            lockedJoyIntensity = val
            controlLock.unlock()
            if (val > 0) != wasMoving {
                refreshKeepAliveAccuracy()
            }
        }
    }
    @Published public var isJoystickLocked: Bool = false

    // 是否顯示虛擬方向盤/搖桿 (使用者設定開關，預設為 true，持久化至 UserDefaults)
    @Published public var isJoystickVisible: Bool = {
        if UserDefaults.standard.object(forKey: AutoFarmSession.kShowJoystickKey) != nil {
            return UserDefaults.standard.bool(forKey: AutoFarmSession.kShowJoystickKey)
        }
        return true
    }() {
        didSet {
            UserDefaults.standard.set(isJoystickVisible, forKey: AutoFarmSession.kShowJoystickKey)
        }
    }

    // 本次啟動以來是否已成功測試/驗證過通道握手
    @Published public var hasTestedHandshake: Bool = false

    // Tuning & Pairing (持久化 deviceIP，並隨 PairingStore 自動同步憑證路徑)
    @Published public var deviceIP: String = {
        let saved = UserDefaults.standard.string(forKey: AutoFarmSession.kDeviceIPKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? "10.7.1.1" : saved
    }() {
        didSet {
            let trimmed = deviceIP.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != deviceIP {
                deviceIP = trimmed
                return
            }
            if !trimmed.isEmpty {
                UserDefaults.standard.set(trimmed, forKey: AutoFarmSession.kDeviceIPKey)
            }
        }
    }
    @Published public var pairingFilePath: String = ""

    // Detour & Resume (方案 A: 臨時瞬移插隊記憶)
    @Published public var detourDepartureCoord: CLLocationCoordinate2D? = nil

    // Login & Auth State (以 FlowerStationManager 為單一真實來源)
    @Published public var isLoggedIn: Bool = false
    @Published public var loggedInUsername: String = ""

    private var pushFailureCount: Int = 0
    private var toastGeneration: UInt64 = 0

    // Single-flight Handshake Coalescing (Main Thread Only)
    private struct PendingHandshakeRequest {
        let actionName: String
        let targetCoord: (lat: Double, lng: Double)?
        let action: (() -> Void)?
    }
    private var isHandshakeInFlight: Bool = false
    private var pendingHandshake: PendingHandshakeRequest? = nil

    /// 供地圖與 UI 展示用的基準航點列表 (種花模式顯示花苞點，直線模式顯示航點，杜絕幾千個點)
    public var displayWaypoints: [RouteNode] {
        if !originalBasePoints.isEmpty {
            return originalBasePoints
        }
        return routePoints
    }

    /// 當前正在行進的基準航點索引 (0-based)
    public var currentDisplayIndex: Int {
        guard !routePoints.isEmpty, currentRouteIndex < routePoints.count else { return 0 }
        let maxDisp = max(displayWaypoints.count - 1, 0)
        if executionMode == 1 {
            if let flowerIdx = routePoints[currentRouteIndex].flowerIndex, flowerIdx > 0 {
                return min(max(flowerIdx - 1, 0), maxDisp)
            }
        } else if executionMode == 2 {
            if let fruitIdx = routePoints[currentRouteIndex].fruitIndex, fruitIdx > 0 {
                return min(max(fruitIdx - 1, 0), maxDisp)
            }
        } else if executionMode == 0 {
            let dispCount = max(displayWaypoints.count, 1)
            if routePoints.count <= 1 { return 0 }
            return (currentRouteIndex - 1 + dispCount) % dispCount
        }
        if !originalBasePoints.isEmpty && routePoints.count > originalBasePoints.count {
            let ratio = Double(currentRouteIndex) / Double(routePoints.count)
            return min(Int(ratio * Double(originalBasePoints.count)), max(originalBasePoints.count - 1, 0))
        }
        return min(currentRouteIndex, maxDisp)
    }

    // MARK: - Engine Queue & Synchronized State
    private var engineTimer: DispatchSourceTimer?
    private let engineQueue = DispatchQueue(label: "com.autofarm.engine.timer", qos: .userInteractive)
    private let controlLock = NSLock()
    private var lockedSpeedKmh: Double = 18.0
    private var lockedJoyAngle: Double = 0.0
    private var lockedJoyIntensity: Double = 0.0

    private var lastTickTime: TimeInterval = 0.0
    private var lastPushTime: TimeInterval = 0.0
    private var lastUiCoordDispatchTime: TimeInterval = 0.0
    private var waitAccumulatedMs: Double = 0.0
    private var lastAutoSaveTime: TimeInterval = 0.0
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    // Engine-owned immutable snapshot state (only read/mutated on `engineQueue`)
    private var engineLat: Double = 25.033964
    private var engineLng: Double = 121.564468
    private var engineRouteIndex: Int = 0
    private var engineCurrentLoop: Int = 0
    private var engineCooldownSec: Int = 0
    private var pendingLoopTeleportWaitSec: Int = 0
    private var isFinishingRoute: Bool = false

    private var engineRouteId: UUID? = nil
    private var engineRouteName: String = "無路線"
    private var enginePoints: [RouteNode] = []
    private var engineBasePoints: [RouteNode] = []
    private var engineExecutionMode: Int = 0
    private var engineLoopMode: LoopMode = .closedLoop
    private var engineLoopTarget: Int = 0
    private var engineFruitWalkDistance: Double = 80.0
    private var engineFlowerSettings: MultiFlowerSettings = MultiFlowerSettings()
    private var engineIsPaused: Bool = true
    private var engineIsSimulating: Bool = false
    private var engineEpoch: UInt64 = 1
    private var engineLocationGeneration: UInt64 = LocationEngine.generation

    // Main-thread guard epoch to drop stale `engineTick` UI dispatches after pause/jump/teleport/stop
    private var publishedEpoch: UInt64 = 1

    private static let etaDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    private func bumpAndSyncEngineState(
        lat: Double? = nil,
        lng: Double? = nil,
        routeId: UUID?? = nil,
        routeName: String? = nil,
        points: [RouteNode]? = nil,
        basePoints: [RouteNode]? = nil,
        executionMode: Int? = nil,
        loopMode: LoopMode? = nil,
        loopTarget: Int? = nil,
        fruitWalkDistance: Double? = nil,
        flowerSettings: MultiFlowerSettings? = nil,
        index: Int? = nil,
        loop: Int? = nil,
        cooldown: Int? = nil,
        paused: Bool? = nil,
        simulating: Bool? = nil,
        resetWait: Bool = false,
        finishing: Bool? = nil,
        locationGen: UInt64? = nil
    ) {
        var nextEpoch: UInt64 = 0
        engineQueue.sync {
            self.engineEpoch &+= 1
            nextEpoch = self.engineEpoch
            if let lat { self.engineLat = lat }
            if let lng { self.engineLng = lng }
            if let routeId { self.engineRouteId = routeId }
            if let routeName { self.engineRouteName = routeName }
            if let points { self.enginePoints = points }
            if let basePoints { self.engineBasePoints = basePoints }
            if let executionMode { self.engineExecutionMode = executionMode }
            if let loopMode { self.engineLoopMode = loopMode }
            if let loopTarget { self.engineLoopTarget = loopTarget }
            if let fruitWalkDistance { self.engineFruitWalkDistance = fruitWalkDistance }
            if let flowerSettings { self.engineFlowerSettings = flowerSettings }
            if let index { self.engineRouteIndex = index }
            if let loop { self.engineCurrentLoop = loop }
            if let cooldown {
                self.engineCooldownSec = cooldown
                self.pendingLoopTeleportWaitSec = 0
            }
            if let paused { self.engineIsPaused = paused }
            if let simulating { self.engineIsSimulating = simulating }
            if resetWait {
                self.waitAccumulatedMs = 0.0
                self.pendingLoopTeleportWaitSec = 0
            }
            if let finishing { self.isFinishingRoute = finishing }
            if let locationGen { self.engineLocationGeneration = locationGen }
            self.lastTickTime = Date().timeIntervalSinceReferenceDate
        }
        if Thread.isMainThread {
            self.publishedEpoch = nextEpoch
        }
    }

    /// 發送靜音本機通知橫幅 (即使在皮克敏介面也能看見上下點切換提示)
    public func postWaypointNotification(from: Int, to: Int, total: Int, label: String = "航點") {
        let content = UNMutableNotificationContent()
        content.title = "AutoFarm 巡航控制"
        content.body = "成功切換：第 \(from) ➔ 第 \(to) \(label) (共 \(total) \(label))"
        content.sound = nil
        let request = UNNotificationRequest(
            identifier: "autofarm_waypoint_switch",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private init() {
        self.lockedSpeedKmh = self.speedKmh
        self.engineLat = self.currentLat
        self.engineLng = self.currentLng

        // 清理已移除的舊版全域刪除帳號殘留 key
        for legacyKey in ["com.autofarm.user_auth", "station_user_email", "station_user_pwd", "AutoFarm_IsLoggedIn", "AutoFarm_LoggedInUser"] {
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }

        if let defaultPairing = PairingStore.availablePairings().first {
            self.pairingFilePath = defaultPairing.path
        } else {
            self.pairingFilePath = PairingStore.shared.pairingPath
        }

        syncAuthFromStation(stopIfLoggedOut: false)
        setupLifecycleObservers()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        engineTimer?.cancel()
        engineTimer = nil
    }

    private func setupLifecycleObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillTerminate),
            name: UIApplication.willTerminateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePairingDidUpdate(_:)),
            name: .pairingDidUpdate,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStationAuthDidChange),
            name: .stationAuthDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStationToastRequested(_:)),
            name: .stationToastRequested,
            object: nil
        )
    }

    @objc private func handlePairingDidUpdate(_ notification: Notification) {
        DispatchQueue.main.async {
            let updatedPath = (notification.object as? URL)?.path ?? (notification.object as? String)
            if let updatedPath, PairingStore.validatePairingFile(at: updatedPath) {
                self.pairingFilePath = updatedPath
                return
            }
            if !PairingStore.validatePairingFile(at: self.pairingFilePath) {
                self.pairingFilePath = PairingStore.availablePairings().first?.path ?? PairingStore.shared.pairingPath
            }
        }
    }

    @objc private func handleStationAuthDidChange() {
        DispatchQueue.main.async {
            self.syncAuthFromStation(stopIfLoggedOut: true)
        }
    }

    @objc private func handleStationToastRequested(_ notification: Notification) {
        if let msg = notification.object as? String, !msg.isEmpty {
            showToast(msg)
        }
    }

    private func syncAuthFromStation(stopIfLoggedOut: Bool) {
        let station = FlowerStationManager.shared
        let stationLoggedIn = station.isStationLoggedIn
        let displayName = station.stationDisplayName.isEmpty ? station.stationEmail : station.stationDisplayName

        if stationLoggedIn {
            self.isLoggedIn = true
            self.loggedInUsername = displayName
        } else {
            let wasLoggedIn = self.isLoggedIn
            self.isLoggedIn = false
            self.loggedInUsername = ""
            if stopIfLoggedOut && wasLoggedIn {
                stopRoute(keepSavedProgress: false, customToast: nil, promptSpotReleaseIfOccupied: false)
            }
        }
    }

    @objc private func handleAppDidEnterBackground() {
        autoSaveCurrentProgress()
        guard isSimulatingLocation else { return }
        startBackgroundTask()
        pushCurrentLocation()
        SilentAudioKeepAlive.shared.ensurePlaying()
    }

    @objc private func handleAppWillResignActive() {
        autoSaveCurrentProgress()
    }

    @objc private func handleAppWillTerminate() {
        autoSaveCurrentProgress()
    }

    @objc private func handleAppWillEnterForeground() {
        endBackgroundTask()
        if isSimulatingLocation {
            pushCurrentLocation()
            SilentAudioKeepAlive.shared.ensurePlaying()
        }
    }

    private func startBackgroundTask() {
        endBackgroundTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "AutoFarmEngineAnchor") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    public func backgroundTickKeepAlive() {
        let snap = engineQueue.sync { (isSim: engineIsSimulating, lat: engineLat, lng: engineLng, gen: engineLocationGeneration) }
        guard snap.isSim else { return }
        let now = Date().timeIntervalSinceReferenceDate
        controlLock.lock()
        let shouldPush = (now - lastPushTime) >= 0.8
        if shouldPush { lastPushTime = now }
        controlLock.unlock()

        if shouldPush {
            pushLocationDirect(lat: snap.lat, lng: snap.lng, generation: snap.gen)
        }
        SilentAudioKeepAlive.shared.ensurePlaying()
    }

    private func refreshKeepAliveAccuracy() {
        guard isSimulatingLocation else { return }
        controlLock.lock()
        let joyActive = lockedJoyIntensity > 0
        controlLock.unlock()
        let accuracy: KeepAliveAccuracy = (!isRoutePaused || joyActive) ? .navigation : .coarse
        BackgroundKeepAlive.shared.setAccuracy(accuracy, owner: "simulation")
    }

    private func resolvedPairingPath() -> String {
        if !pairingFilePath.isEmpty && FileManager.default.fileExists(atPath: pairingFilePath) {
            return pairingFilePath
        }
        if let firstValid = PairingStore.availablePairings().first?.path {
            DispatchQueue.main.async {
                if self.pairingFilePath != firstValid {
                    self.pairingFilePath = firstValid
                }
            }
            return firstValid
        }
        return PairingStore.shared.pairingPath
    }

    // MARK: - Auth
    public func login(username: String) {
        self.isLoggedIn = true
        self.loggedInUsername = username
        showToast("登入成功，歡迎使用 AutoFarm！")
    }

    public func logout() {
        self.isLoggedIn = false
        self.loggedInUsername = ""
        stopRoute(keepSavedProgress: false, customToast: nil, promptSpotReleaseIfOccupied: false)
        FlowerStationManager.shared.logoutStation()
        showToast("已登出帳號")
    }

    // MARK: - Route Execution Controls (共用核心啟動模板)
    private func activatePreparedRoute(
        actionName: String,
        routeId: UUID?,
        routeName: String,
        basePoints: [RouteNode],
        preparedNodes: [RouteNode],
        executionMode: Int,
        loopMode: LoopMode? = nil,
        flowerSettings: MultiFlowerSettings? = nil,
        fruitWalkDistance: Double? = nil,
        loops: Int,
        startLoop: Int,
        initialNodeIndex: Int,
        initialCoord: (lat: Double, lng: Double),
        successToast: String,
        historyRecorder: (() -> Void)? = nil,
        afterActivated: (() -> Void)? = nil
    ) {
        guard EngineMath.isValidCoordinate(lat: initialCoord.lat, lng: initialCoord.lng), !preparedNodes.isEmpty else {
            showToast("路線座標資料無效，無法啟動", isError: true)
            return
        }

        let resolvedRouteId = routeId ?? SavedDatabaseStore.shared.savedRoutes.first(where: { $0.name == routeName })?.id

        ensureHandshakeVerified(actionName: actionName, targetCoord: initialCoord) { [weak self] in
            guard let self = self else { return }
            let clampedLoop = max(startLoop, 0)
            let clampedNodeIdx = min(max(initialNodeIndex, 0), max(preparedNodes.count - 1, 0))
            let effectiveLoopMode = loopMode ?? self.loopMode
            let effectiveFlowerSettings = flowerSettings ?? self.flowerSettings
            let effectiveFruitDist = fruitWalkDistance ?? self.fruitWalkDistance

            self.activeRouteId = resolvedRouteId
            self.activeRouteName = routeName
            self.originalBasePoints = basePoints
            self.routePoints = preparedNodes
            self.executionMode = executionMode
            if let loopMode { self.loopMode = loopMode }
            if let flowerSettings { self.flowerSettings = flowerSettings }
            if let fruitWalkDistance { self.fruitWalkDistance = fruitWalkDistance }
            self.routeLoopTarget = loops
            self.routeCurrentLoop = clampedLoop
            self.currentRouteIndex = clampedNodeIdx
            self.currentLat = initialCoord.lat
            self.currentLng = initialCoord.lng
            self.cooldownRemainingSec = 0
            self.detourDepartureCoord = nil

            let gen = LocationEngine.generation
            self.bumpAndSyncEngineState(
                lat: initialCoord.lat,
                lng: initialCoord.lng,
                routeId: resolvedRouteId,
                routeName: routeName,
                points: preparedNodes,
                basePoints: basePoints,
                executionMode: executionMode,
                loopMode: effectiveLoopMode,
                loopTarget: loops,
                fruitWalkDistance: effectiveFruitDist,
                flowerSettings: effectiveFlowerSettings,
                index: clampedNodeIdx,
                loop: clampedLoop,
                cooldown: 0,
                paused: false,
                simulating: true,
                resetWait: true,
                finishing: false,
                locationGen: gen
            )
            self.isRoutePaused = false
            self.isSimulatingLocation = true

            self.pushLocationDirect(lat: initialCoord.lat, lng: initialCoord.lng, generation: gen)
            self.ensureEngineRunning()
            afterActivated?()
            historyRecorder?()
            self.autoSaveCurrentProgress()
            self.showToast(successToast)
        }
    }

    /// 啟動直線巡航
    public func startLinearRoute(
        name: String,
        basePoints: [RouteNode],
        loops: Int,
        mode: LoopMode,
        startLoop: Int = 0,
        startIndex: Int = 0,
        routeId: UUID? = nil
    ) {
        let validBase = basePoints.filter { $0.isValidCoordinate }
        guard !validBase.isEmpty else {
            showToast("找不到有效的路線座標", isError: true)
            return
        }
        let preparedNodes = LinearPatrolEngine.prepareRouteNodes(basePoints: validBase, mode: mode)
        guard !preparedNodes.isEmpty else { return }
        let validStart = min(max(startIndex, 0), max(validBase.count - 1, 0))
        let firstCoord = (preparedNodes[validStart].lat, preparedNodes[validStart].lng)
        let initialTargetIdx = preparedNodes.count > 1 ? ((validStart + 1) < preparedNodes.count ? (validStart + 1) : 0) : 0

        activatePreparedRoute(
            actionName: "直線巡航",
            routeId: routeId,
            routeName: name,
            basePoints: validBase,
            preparedNodes: preparedNodes,
            executionMode: 0,
            loopMode: mode,
            loops: loops,
            startLoop: startLoop,
            initialNodeIndex: initialTargetIdx,
            initialCoord: firstCoord,
            successToast: "已開始路線【\(name)】",
            historyRecorder: {
                SavedDatabaseStore.shared.useRoute(name: name)
                SavedDatabaseStore.shared.addLinearRouteHistory(name: name, basePoints: validBase, loops: loops, mode: mode)
            }
        )
    }

    /// 啟動多花點雙圈種花
    public func startFlowerRoute(
        name: String,
        basePoints: [RouteNode],
        loops: Int,
        settings: MultiFlowerSettings,
        startLoop: Int = 0,
        startIndex: Int = 0,
        routeId: UUID? = nil
    ) {
        let validBase = basePoints.filter { $0.isValidCoordinate }
        guard !validBase.isEmpty else {
            showToast("找不到有效的花點座標", isError: true)
            return
        }
        let preparedNodes = FlowerPlantingEngine.generateMultiFlowerNodes(basePoints: validBase, settings: settings)
        guard !preparedNodes.isEmpty else { return }
        let validIndex = min(max(startIndex, 0), preparedNodes.count - 1)
        let firstCoord = (preparedNodes[validIndex].lat, preparedNodes[validIndex].lng)

        activatePreparedRoute(
            actionName: "繞圈種花",
            routeId: routeId,
            routeName: name,
            basePoints: validBase,
            preparedNodes: preparedNodes,
            executionMode: 1,
            flowerSettings: settings,
            loops: loops,
            startLoop: startLoop,
            initialNodeIndex: validIndex,
            initialCoord: firstCoord,
            successToast: "已啟動繞圈種花 (\(preparedNodes.count) 點)",
            historyRecorder: {
                SavedDatabaseStore.shared.useRoute(name: name)
                SavedDatabaseStore.shared.addFlowerRouteHistory(name: name, basePoints: validBase, loops: loops, settings: settings)
            }
        )
    }

    /// 啟動跳收果實
    public func startFruitRoute(
        name: String,
        basePoints: [RouteNode],
        loops: Int,
        walkDistance: Double = 80.0,
        startLoop: Int = 0,
        startIndex: Int = 0,
        routeId: UUID? = nil
    ) {
        let validBase = basePoints.filter { $0.isValidCoordinate }
        guard !validBase.isEmpty else {
            showToast("找不到有效的果實花點座標", isError: true)
            return
        }
        let safeWalk = min(max(walkDistance, 20.0), 300.0)
        let preparedNodes = FruitHarvestEngine.prepareFruitNodes(basePoints: validBase, walkDistanceMeters: safeWalk)
        guard !preparedNodes.isEmpty else { return }
        let validIndex = min(max(startIndex, 0), preparedNodes.count - 1)
        let firstCoord = (preparedNodes[validIndex].lat, preparedNodes[validIndex].lng)

        activatePreparedRoute(
            actionName: "跳收果實",
            routeId: routeId,
            routeName: name,
            basePoints: validBase,
            preparedNodes: preparedNodes,
            executionMode: 2,
            fruitWalkDistance: safeWalk,
            loops: loops,
            startLoop: startLoop,
            initialNodeIndex: validIndex,
            initialCoord: firstCoord,
            successToast: "已啟動跳收果實模式",
            historyRecorder: {
                SavedDatabaseStore.shared.useRoute(name: name)
                SavedDatabaseStore.shared.addFruitRouteHistory(name: name, basePoints: validBase, loops: loops, walkDistance: safeWalk)
            }
        )
    }

    /// 啟動獨立同心圓種花
    public func startConcentricFlower(centerLat: Double, centerLng: Double, radius: Double, step: Double, mode: ConcentricMode) {
        guard EngineMath.isValidCoordinate(lat: centerLat, lng: centerLng) else {
            showToast("花苞中心座標無效", isError: true)
            return
        }
        let nodes = FlowerPlantingEngine.generateConcentricRoute(
            centerLat: centerLat,
            centerLng: centerLng,
            targetRadiusM: radius,
            stepWidthM: step,
            mode: mode
        )
        guard !nodes.isEmpty else { return }
        let firstCoord = (nodes[0].lat, nodes[0].lng)

        activatePreparedRoute(
            actionName: "同心圓種花",
            routeId: nil,
            routeName: "同心圓種花",
            basePoints: [RouteNode(lat: centerLat, lng: centerLng, label: "花苞中心")],
            preparedNodes: nodes,
            executionMode: 3,
            loops: 0,
            startLoop: 0,
            initialNodeIndex: 0,
            initialCoord: firstCoord,
            successToast: "已啟動同心圓種花 (\(nodes.count) 點，無限循環)",
            historyRecorder: {
                SavedDatabaseStore.shared.addConcentricRouteHistory(centerLat: centerLat, centerLng: centerLng, radius: radius, step: step, mode: mode)
            }
        )
    }

    /// 執行指定歷史紀錄項目 (支援單點瞬移、直線循跡、繞圈種花、跳收果實、同心圓)
    public func executeHistoryItem(_ item: LocationHistoryItem) {
        switch item.type {
        case .teleport:
            teleport(to: item.latitude, lng: item.longitude, label: item.title)
        case .linearRoute:
            if let pts = item.routeNodes, !pts.isEmpty {
                startLinearRoute(name: item.title, basePoints: pts, loops: item.loops, mode: item.loopMode)
            } else {
                teleport(to: item.latitude, lng: item.longitude, label: item.title)
            }
        case .flowerRoute:
            if let pts = item.routeNodes, !pts.isEmpty {
                startFlowerRoute(name: item.title, basePoints: pts, loops: item.loops, settings: item.flowerSettings ?? MultiFlowerSettings())
            } else {
                teleport(to: item.latitude, lng: item.longitude, label: item.title)
            }
        case .fruitRoute:
            if let pts = item.routeNodes, !pts.isEmpty {
                startFruitRoute(name: item.title, basePoints: pts, loops: item.loops, walkDistance: item.fruitWalkDistance)
            } else {
                teleport(to: item.latitude, lng: item.longitude, label: item.title)
            }
        case .concentricRoute:
            startConcentricFlower(
                centerLat: item.latitude,
                centerLng: item.longitude,
                radius: item.concentricRadius,
                step: item.concentricStep,
                mode: item.concentricMode
            )
        }
    }

    /// 暫停 / 繼續切換 (方案 A: 若有臨時瞬移插隊，按繼續自動瞬移回離開點接續巡航)
    public func toggleRoutePause() {
        if self.isRoutePaused {
            let resumeTarget: (lat: Double, lng: Double)? = detourDepartureCoord.map { ($0.latitude, $0.longitude) }
                ?? (routePoints.indices.contains(currentRouteIndex) ? (routePoints[currentRouteIndex].lat, routePoints[currentRouteIndex].lng) : nil)
            ensureHandshakeVerified(actionName: "繼續巡航", targetCoord: resumeTarget) { [weak self] in
                guard let self = self else { return }
                let departure = self.detourDepartureCoord
                let gen = LocationEngine.generation

                self.bumpAndSyncEngineState(
                    lat: departure?.latitude,
                    lng: departure?.longitude,
                    paused: false,
                    simulating: true,
                    finishing: false,
                    locationGen: gen
                )
                self.isRoutePaused = false
                self.isSimulatingLocation = true

                if let departure = departure {
                    self.currentLat = departure.latitude
                    self.currentLng = departure.longitude
                    self.detourDepartureCoord = nil
                    self.pushLocationDirect(lat: departure.latitude, lng: departure.longitude, generation: gen)
                    self.showToast("已返回離開點，繼續巡航路線")
                } else {
                    self.showToast("路線繼續執行")
                }
                self.ensureEngineRunning()
            }
        } else {
            self.bumpAndSyncEngineState(
                cooldown: 0,
                paused: true,
                resetWait: true
            )
            self.isRoutePaused = true
            self.cooldownRemainingSec = 0
            autoSaveCurrentProgress()
            showToast("路線已暫停")
        }
    }

    /// 跳至上一航點 / 上一朵花
    public func prevRoutePoint() {
        guard !routePoints.isEmpty else { return }
        if !displayWaypoints.isEmpty && executionMode != 3 {
            let total = displayWaypoints.count
            let oldIdx = currentDisplayIndex
            let prevDisplayIdx = (oldIdx - 1 + total) % total
            let unitLabel = (executionMode == 1) ? "朵花" : "航點"
            jumpToWaypoint(
                index: prevDisplayIdx,
                showDefaultToast: false,
                customSuccessToast: "已跳至第 \(prevDisplayIdx + 1) / \(total) \(unitLabel)",
                notifyFromDisplayIndex: oldIdx,
                notifyLabel: unitLabel
            )
        } else {
            let total = routePoints.count
            let oldIdx = currentRouteIndex
            let targetIdx = (currentRouteIndex - 1 + total) % total
            jumpToConcentricNode(index: targetIdx, fromIndex: oldIdx)
        }
    }

    /// 跳至下一航點 / 下一朵花
    public func nextRoutePoint() {
        guard !routePoints.isEmpty else { return }
        if !displayWaypoints.isEmpty && executionMode != 3 {
            let total = displayWaypoints.count
            let oldIdx = currentDisplayIndex
            let nextDisplayIdx = (oldIdx + 1) % total
            let unitLabel = (executionMode == 1) ? "朵花" : "航點"
            jumpToWaypoint(
                index: nextDisplayIdx,
                showDefaultToast: false,
                customSuccessToast: "已跳至第 \(nextDisplayIdx + 1) / \(total) \(unitLabel)",
                notifyFromDisplayIndex: oldIdx,
                notifyLabel: unitLabel
            )
        } else {
            let total = routePoints.count
            let oldIdx = currentRouteIndex
            let targetIdx = (currentRouteIndex + 1) % total
            jumpToConcentricNode(index: targetIdx, fromIndex: oldIdx)
        }
    }

    private func jumpToConcentricNode(index targetIdx: Int, fromIndex oldIdx: Int) {
        guard routePoints.indices.contains(targetIdx) else { return }
        let node = routePoints[targetIdx]
        let total = routePoints.count
        ensureHandshakeVerified(actionName: "切換同心圓點位", targetCoord: (node.lat, node.lng)) { [weak self] in
            guard let self = self, self.routePoints.indices.contains(targetIdx) else { return }
            let gen = LocationEngine.generation
            self.bumpAndSyncEngineState(
                lat: node.lat,
                lng: node.lng,
                index: targetIdx,
                cooldown: node.waitTimeSec,
                paused: false,
                simulating: true,
                resetWait: true,
                finishing: false,
                locationGen: gen
            )
            self.currentRouteIndex = targetIdx
            self.currentLat = node.lat
            self.currentLng = node.lng
            self.cooldownRemainingSec = node.waitTimeSec
            self.isRoutePaused = false
            self.isSimulatingLocation = true
            self.pushLocationDirect(lat: node.lat, lng: node.lng, generation: gen)
            self.ensureEngineRunning()
            self.autoSaveCurrentProgress()
            self.showToast("已手動跳至第 \(targetIdx + 1) 點")
            self.postWaypointNotification(from: oldIdx + 1, to: targetIdx + 1, total: total, label: "航點")
        }
    }

    /// 調整巡航速度 (+ / - delta)
    public func adjustSpeed(by delta: Double) {
        let newSpeed = max(1.0, min(100.0, speedKmh + delta))
        self.speedKmh = newSpeed
        showToast("巡航速度已調整為 \(String(format: "%.1f", newSpeed)) km/h")
    }

    /// 切換暫停與繼續
    public func togglePauseResume() {
        toggleRoutePause()
    }

    /// 直接輸入點位數字跳點 (1-indexed)
    public func jumpToPoint(displayIndex: Int) {
        jumpToWaypoint(index: displayIndex - 1)
    }

    /// 依顯示索引解析實際路線節點與座標 (保留種花當前內外圈、避免閉合路線整數截斷)
    private func resolveTargetWaypoint(validIdx: Int) -> (nodeIdx: Int, lat: Double, lng: Double) {
        var targetLat = self.currentLat
        var targetLng = self.currentLng
        var targetNodeIdx = min(max(self.currentRouteIndex, 0), max(self.routePoints.count - 1, 0))

        if self.executionMode == 1 {
            let targetFlowerNum = validIdx + 1
            let currentPass = (self.routePoints.indices.contains(self.currentRouteIndex) ? self.routePoints[self.currentRouteIndex].lapIndex : nil) ?? 1
            if let nodeIdx = self.routePoints.firstIndex(where: { $0.flowerIndex == targetFlowerNum && ($0.lapIndex ?? 1) == currentPass })
                ?? self.routePoints.firstIndex(where: { $0.flowerIndex == targetFlowerNum }) {
                targetNodeIdx = nodeIdx
                targetLat = self.routePoints[nodeIdx].lat
                targetLng = self.routePoints[nodeIdx].lng
            } else if validIdx < self.displayWaypoints.count {
                let node = self.displayWaypoints[validIdx]
                targetLat = node.lat
                targetLng = node.lng
            }
        } else if self.executionMode == 2 {
            let targetFruitNum = validIdx + 1
            if let nodeIdx = self.routePoints.firstIndex(where: { $0.fruitIndex == targetFruitNum }) {
                targetNodeIdx = nodeIdx
                targetLat = self.routePoints[nodeIdx].lat
                targetLng = self.routePoints[nodeIdx].lng
            } else if validIdx < self.displayWaypoints.count {
                let node = self.displayWaypoints[validIdx]
                targetLat = node.lat
                targetLng = node.lng
            }
        } else if self.executionMode == 0 {
            let safeIdx = min(max(validIdx, 0), max(self.routePoints.count - 1, 0))
            let startNode = self.displayWaypoints.indices.contains(validIdx)
                ? self.displayWaypoints[validIdx]
                : (self.routePoints.indices.contains(safeIdx) ? self.routePoints[safeIdx] : nil)
            if let s = startNode {
                targetLat = s.lat
                targetLng = s.lng
            }
            if self.routePoints.count <= 1 {
                targetNodeIdx = 0
            } else if validIdx + 1 < self.routePoints.count {
                targetNodeIdx = validIdx + 1
            } else if self.loopMode == .closedLoop {
                targetNodeIdx = 0
            } else {
                targetNodeIdx = self.routePoints.count - 1
            }
        } else if validIdx < self.routePoints.count {
            targetNodeIdx = validIdx
            targetLat = self.routePoints[validIdx].lat
            targetLng = self.routePoints[validIdx].lng
        } else if validIdx < self.displayWaypoints.count {
            let node = self.displayWaypoints[validIdx]
            targetLat = node.lat
            targetLng = node.lng
        }
        return (targetNodeIdx, targetLat, targetLng)
    }

    /// 跳轉至指定基準航點開始運行 (點擊數字球、上下點或輸入跳點時觸發；所有成功提示僅在握手確認後顯示)
    public func jumpToWaypoint(
        index: Int,
        showDefaultToast: Bool = true,
        customSuccessToast: String? = nil,
        notifyFromDisplayIndex: Int? = nil,
        notifyLabel: String = "航點"
    ) {
        guard !self.routePoints.isEmpty else { return }
        let totalCount = max(self.displayWaypoints.count, 1)
        let validIdx = min(max(index, 0), totalCount - 1)
        let resolvedPreview = resolveTargetWaypoint(validIdx: validIdx)

        ensureHandshakeVerified(actionName: "跳點巡航", targetCoord: (resolvedPreview.lat, resolvedPreview.lng)) { [weak self] in
            guard let self = self, !self.routePoints.isEmpty else { return }
            let finalIdx = min(max(index, 0), max(self.displayWaypoints.count - 1, 0))
            let resolved = self.resolveTargetWaypoint(validIdx: finalIdx)
            let gen = LocationEngine.generation

            self.bumpAndSyncEngineState(
                lat: resolved.lat,
                lng: resolved.lng,
                index: resolved.nodeIdx,
                cooldown: 0,
                paused: false,
                simulating: true,
                resetWait: true,
                finishing: false,
                locationGen: gen
            )

            self.currentLat = resolved.lat
            self.currentLng = resolved.lng
            self.currentRouteIndex = resolved.nodeIdx
            self.cooldownRemainingSec = 0
            self.detourDepartureCoord = nil
            self.isRoutePaused = false
            self.isSimulatingLocation = true

            self.pushLocationDirect(lat: resolved.lat, lng: resolved.lng, generation: gen)
            self.ensureEngineRunning()
            self.autoSaveCurrentProgress()

            if let custom = customSuccessToast {
                self.showToast(custom)
            } else if showDefaultToast {
                self.showToast("已從第 \(finalIdx + 1) 個航點開始巡航")
            }
            if let oldDisplay = notifyFromDisplayIndex {
                self.postWaypointNotification(from: oldDisplay + 1, to: finalIdx + 1, total: totalCount, label: notifyLabel)
            }
        }
    }

    /// 刪除指定索引的航點 (地圖點擊數字球刪除點位)
    public func removeWaypoint(at index: Int) {
        guard index >= 0 else { return }

        if executionMode == 3 {
            guard routePoints.indices.contains(index) else { return }
            routePoints.remove(at: index)
            if routePoints.isEmpty {
                stopRoute(keepSavedProgress: false, customToast: "已刪除最後一個航點，路線已停止")
                return
            }
            currentRouteIndex = min(currentRouteIndex, routePoints.count - 1)
            bumpAndSyncEngineState(
                points: routePoints,
                index: currentRouteIndex,
                cooldown: 0,
                resetWait: true
            )
            autoSaveCurrentProgress()
            cameraRouteBoundsTrigger += 1
            showToast("已刪除第 \(index + 1) 個點位")
            return
        }

        if !originalBasePoints.isEmpty && index < originalBasePoints.count {
            let oldDisplayIdx = currentDisplayIndex
            let removed = originalBasePoints.remove(at: index)

            if originalBasePoints.isEmpty {
                stopRoute(keepSavedProgress: false, customToast: "已刪除最後一個航點【\(removed.label ?? "點位 1")】，路線已停止")
                return
            }

            let rebuilt: [RouteNode]
            if executionMode == 0 {
                rebuilt = LinearPatrolEngine.prepareRouteNodes(basePoints: originalBasePoints, mode: loopMode)
            } else if executionMode == 1 {
                rebuilt = FlowerPlantingEngine.generateMultiFlowerNodes(basePoints: originalBasePoints, settings: flowerSettings)
            } else if executionMode == 2 {
                rebuilt = FruitHarvestEngine.prepareFruitNodes(basePoints: originalBasePoints, walkDistanceMeters: fruitWalkDistance)
            } else {
                rebuilt = originalBasePoints
            }

            guard !rebuilt.isEmpty else {
                stopRoute(keepSavedProgress: false, customToast: "無剩餘可執行點位，路線已停止")
                return
            }

            self.routePoints = rebuilt
            let newDispTarget: Int
            if index < oldDisplayIdx {
                newDispTarget = max(oldDisplayIdx - 1, 0)
            } else {
                newDispTarget = min(oldDisplayIdx, max(originalBasePoints.count - 1, 0))
            }

            let resolved = resolveTargetWaypoint(validIdx: newDispTarget)
            self.currentRouteIndex = resolved.nodeIdx

            bumpAndSyncEngineState(
                points: rebuilt,
                basePoints: originalBasePoints,
                index: resolved.nodeIdx,
                cooldown: 0,
                resetWait: true
            )

            autoSaveCurrentProgress()
            self.cameraRouteBoundsTrigger += 1
            showToast("已刪除航點【\(removed.label ?? "點位 \(index + 1)")】")
        } else if index < routePoints.count {
            routePoints.remove(at: index)
            if routePoints.isEmpty {
                stopRoute(keepSavedProgress: false, customToast: "已刪除最後一個航點，路線已停止")
                return
            }
            if currentRouteIndex > index {
                currentRouteIndex -= 1
            }
            currentRouteIndex = min(max(currentRouteIndex, 0), routePoints.count - 1)
            bumpAndSyncEngineState(
                points: routePoints,
                index: currentRouteIndex,
                cooldown: 0,
                resetWait: true
            )
            autoSaveCurrentProgress()
            self.cameraRouteBoundsTrigger += 1
            showToast("已刪除第 \(index + 1) 個航點")
        }
    }

    /// 自動即時保存當前巡航進度快照 (防止 App 意外退出、閃退遺失最新進度)
    public func autoSaveCurrentProgress() {
        guard !routePoints.isEmpty, !activeRouteName.isEmpty, activeRouteName != "無路線" else { return }
        let coords = engineQueue.sync { (lat: engineLat, lng: engineLng) }
        let saveLat = EngineMath.isValidCoordinate(lat: coords.lat, lng: coords.lng) ? coords.lat : currentLat
        let saveLng = EngineMath.isValidCoordinate(lat: coords.lat, lng: coords.lng) ? coords.lng : currentLng

        let progress = RouteProgress(
            routeId: activeRouteId,
            routeName: activeRouteName,
            currentLoop: routeCurrentLoop,
            loopTarget: routeLoopTarget,
            currentRouteIndex: currentRouteIndex,
            totalPoints: originalBasePoints.isEmpty ? routePoints.count : originalBasePoints.count,
            savedTimestamp: Int64(Date().timeIntervalSince1970 * 1000),
            routePoints: routePoints,
            basePoints: originalBasePoints,
            executionMode: executionMode,
            loopMode: loopMode,
            flowerSettings: flowerSettings,
            fruitWalkDistance: fruitWalkDistance,
            interruptedLat: saveLat,
            interruptedLng: saveLng
        )
        RouteProgressStore.saveProgress(progress)
    }

    /// 平滑移動地圖相機至當前虛擬定位
    public func centerCameraOnCurrentLocation() {
        self.cameraCenterTrigger += 1
        showToast("視角已置中至目前定位")
    }

    /// 平滑縮放地圖相機至完整路線全覽
    public func fitCameraToRouteBounds() {
        self.cameraRouteBoundsTrigger += 1
        showToast("視角已縮放至路線全覽")
    }

    /// 定位到路線幾何中心 (算術平均中心，點擊自動暫停路線並瞬移)
    public func centerOnRoute() {
        let pts = !originalBasePoints.isEmpty ? originalBasePoints : routePoints
        guard let center = EngineMath.calculateAverageCenter(points: pts) else {
            showToast("當前無有效路線點位")
            return
        }

        ensureHandshakeVerified(actionName: "路線幾何中心", targetCoord: (center.lat, center.lng)) { [weak self] in
            guard let self = self else { return }
            let gen = LocationEngine.generation
            self.isRoutePaused = true
            self.isSimulatingLocation = true
            self.bumpAndSyncEngineState(
                lat: center.lat,
                lng: center.lng,
                paused: true,
                simulating: true,
                resetWait: true,
                locationGen: gen
            )
            self.currentLat = center.lat
            self.currentLng = center.lng
            self.pushLocationDirect(lat: center.lat, lng: center.lng, generation: gen)
            self.ensureEngineRunning()
            self.showToast("已定位至【\(self.activeRouteName)】幾何中心 (已暫停路線)")
        }
    }

    /// 暫存路徑進度
    public func saveProgress() {
        guard !routePoints.isEmpty else {
            showToast("當前無運行中路線")
            return
        }
        let coords = engineQueue.sync { (lat: engineLat, lng: engineLng) }
        let saveLat = EngineMath.isValidCoordinate(lat: coords.lat, lng: coords.lng) ? coords.lat : currentLat
        let saveLng = EngineMath.isValidCoordinate(lat: coords.lat, lng: coords.lng) ? coords.lng : currentLng

        let progress = RouteProgress(
            routeId: activeRouteId,
            routeName: activeRouteName.isEmpty ? "自訂路線" : activeRouteName,
            currentLoop: routeCurrentLoop,
            loopTarget: routeLoopTarget,
            currentRouteIndex: currentRouteIndex,
            totalPoints: originalBasePoints.isEmpty ? routePoints.count : originalBasePoints.count,
            savedTimestamp: Int64(Date().timeIntervalSince1970 * 1000),
            routePoints: routePoints,
            basePoints: originalBasePoints,
            executionMode: executionMode,
            loopMode: loopMode,
            flowerSettings: flowerSettings,
            fruitWalkDistance: fruitWalkDistance,
            interruptedLat: saveLat,
            interruptedLng: saveLng
        )
        RouteProgressStore.saveProgress(progress)
        let dp = progress.displayProgressPoint
        showToast("已暫存【\(progress.routeName)】進度：第 \(progress.currentLoop + 1) 圈 第 \(dp.current)/\(dp.total) 點")
        stopRoute(keepSavedProgress: true, customToast: nil)
    }

    /// 恢復暫存進度 (僅在握手確認成功後清除該筆暫存並切換路線)
    public func resumeProgress(_ progress: RouteProgress) {
        let validNodes = progress.routePoints.filter { $0.isValidCoordinate }
        guard !validNodes.isEmpty else {
            showToast("暫存路線不含有效座標，已略過", isError: true)
            RouteProgressStore.clearProgress(for: progress)
            return
        }

        let validIndexPreview = min(max(progress.currentRouteIndex, 0), validNodes.count - 1)
        let candidateLat = progress.interruptedLat ?? validNodes[validIndexPreview].lat
        let candidateLng = progress.interruptedLng ?? validNodes[validIndexPreview].lng
        let resumeLat = EngineMath.isValidCoordinate(lat: candidateLat, lng: candidateLng) ? candidateLat : validNodes[validIndexPreview].lat
        let resumeLng = EngineMath.isValidCoordinate(lat: candidateLat, lng: candidateLng) ? candidateLng : validNodes[validIndexPreview].lng
        let restoredBase = (progress.basePoints ?? []).filter { $0.isValidCoordinate }

        activatePreparedRoute(
            actionName: "接續進度",
            routeId: progress.routeId,
            routeName: progress.routeName,
            basePoints: restoredBase,
            preparedNodes: validNodes,
            executionMode: progress.executionMode,
            loopMode: progress.loopMode,
            flowerSettings: progress.flowerSettings,
            fruitWalkDistance: progress.fruitWalkDistance,
            loops: progress.loopTarget,
            startLoop: progress.currentLoop,
            initialNodeIndex: validIndexPreview,
            initialCoord: (resumeLat, resumeLng),
            successToast: "已接續【\(progress.routeName)】中斷處進度 (第 \(progress.currentLoop + 1) 圈)",
            afterActivated: {
                RouteProgressStore.clearProgress(for: progress)
            }
        )
    }

    /// 停止路線 (僅停止自動行進，不解除虛擬定位，角色維持在當前座標；僅清除本路線暫存以免誤刪其他路線備份)
    public func stopRoute(
        keepSavedProgress: Bool = false,
        customToast: String? = "已停止路線 (維持當前虛擬位置)",
        promptSpotReleaseIfOccupied: Bool = true
    ) {
        if promptSpotReleaseIfOccupied, let card = FlowerStationManager.shared.activeCard, !card.isCountdownStarted {
            DispatchQueue.main.async {
                FlowerStationManager.shared.spotToRelease = card
                FlowerStationManager.shared.shouldPromptSpotRelease = true
            }
        }

        if !keepSavedProgress && !activeRouteName.isEmpty && activeRouteName != "無路線" {
            RouteProgressStore.clearProgress(for: activeRouteName, routeId: activeRouteId)
        }

        self.activeRouteId = nil
        self.routePoints = []
        self.originalBasePoints = []
        self.currentRouteIndex = 0
        self.activeRouteName = "無路線"
        self.cooldownRemainingSec = 0
        self.etaString = "--:--"
        self.detourDepartureCoord = nil

        self.bumpAndSyncEngineState(
            routeId: .some(nil),
            routeName: "無路線",
            points: [],
            basePoints: [],
            index: 0,
            loop: 0,
            cooldown: 0,
            paused: true,
            resetWait: true,
            finishing: false
        )
        self.isRoutePaused = true

        if let msg = customToast, !msg.isEmpty {
            showToast(msg)
        }
    }

    /// 停止虛擬定位模擬 (非同步停止 DVT 與清除 locationd，絕不阻塞主執行緒，並如實回報清除結果)
    public func stopMocking() {
        let pPath = resolvedPairingPath()
        let devIP = deviceIP

        stopRoute(keepSavedProgress: false, customToast: nil)
        engineTimer?.cancel()
        engineTimer = nil

        SilentAudioKeepAlive.shared.stop(owner: "simulation")
        BackgroundKeepAlive.shared.stop(owner: "simulation")
        endBackgroundTask()

        self.bumpAndSyncEngineState(paused: true, simulating: false, resetWait: true, finishing: false)
        self.isSimulatingLocation = false
        self.hasTestedHandshake = false
        self.isRoutePaused = true
        self.pushFailureCount = 0

        showToast("正在還原系統真實定位...")

        LocationEngine.clearAsync(pairingPath: pPath, deviceIP: devIP) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success:
                    RealLocationWatcher.shared.requestRealLocation { [weak self] coord in
                        guard let self = self else { return }
                        self.bumpAndSyncEngineState(lat: coord.latitude, lng: coord.longitude, index: 0, loop: 0, cooldown: 0)
                        self.currentLat = coord.latitude
                        self.currentLng = coord.longitude
                        self.centerCameraOnCurrentLocation()
                    }
                    self.showToast("已停止虛擬定位，回到現實座標！")
                case .failure(let err):
                    self.showToast("已停止巡航，但清除系統虛擬定位失敗：\(err.localizedDescription)", isError: true)
                }
            }
        }
    }

    /// 手動瞬移至指定座標 (方案 A: 支援掛起插隊，自動記錄中斷點與瞬移歷史，按繼續自動返回接續)
    public func teleport(to coord: CLLocationCoordinate2D, label: String = "") {
        teleport(to: coord.latitude, lng: coord.longitude, label: label)
    }

    public func teleport(to lat: Double, lng: Double, label: String = "") {
        guard EngineMath.isValidCoordinate(lat: lat, lng: lng) else {
            showToast("座標格式或範圍無效", isError: true)
            return
        }

        ensureHandshakeVerified(actionName: "瞬移定位", targetCoord: (lat, lng)) { [weak self] in
            guard let self = self else { return }
            if !self.routePoints.isEmpty {
                if self.detourDepartureCoord == nil {
                    self.detourDepartureCoord = CLLocationCoordinate2D(latitude: self.currentLat, longitude: self.currentLng)
                }
            }
            self.isRoutePaused = true
            self.isSimulatingLocation = true

            let gen = LocationEngine.generation
            self.bumpAndSyncEngineState(
                lat: lat,
                lng: lng,
                cooldown: 0,
                paused: true,
                simulating: true,
                resetWait: true,
                locationGen: gen
            )
            self.cooldownRemainingSec = 0
            self.currentLat = lat
            self.currentLng = lng

            self.controlLock.lock()
            self.lastPushTime = Date().timeIntervalSinceReferenceDate
            self.controlLock.unlock()

            self.pushLocationDirect(lat: lat, lng: lng, generation: gen)
            self.ensureEngineRunning()

            let pointLabel = label.isEmpty ? "自訂座標" : label
            SavedDatabaseStore.shared.addTeleportHistory(lat: lat, lng: lng, label: pointLabel)
            if let match = SavedDatabaseStore.shared.savedLocations.first(where: { abs($0.latitude - lat) < 0.0001 && abs($0.longitude - lng) < 0.0001 }) {
                SavedDatabaseStore.shared.useLocation(id: match.id)
            }

            if self.detourDepartureCoord != nil {
                self.showToast("已瞬移至【\(pointLabel)】(路線已暫停，按繼續自動返回原位接續)")
            } else {
                self.showToast("已瞬移至 \(String(format: "%.5f", lat)), \(String(format: "%.5f", lng))")
            }
        }
    }

    /// 從任意包含座標的文字中自動萃取有效經緯度 (共用 EngineMath)
    public static func extractCoordinates(from text: String) -> (lat: Double, lng: Double)? {
        return EngineMath.extractFirstCoordinatePair(from: text, allowEastAsiaHeuristic: true)
    }

    // MARK: - Low-Level Loop & DVT Push

    public func ensureEngineRunning() {
        SilentAudioKeepAlive.shared.start(owner: "simulation")
        controlLock.lock()
        let joyActive = lockedJoyIntensity > 0
        controlLock.unlock()
        let initAcc: KeepAliveAccuracy = (!isRoutePaused || joyActive) ? .navigation : .coarse
        BackgroundKeepAlive.shared.start(owner: "simulation", accuracy: initAcc) { [weak self] in
            self?.backgroundTickKeepAlive()
        }

        if engineTimer == nil {
            engineQueue.sync {
                self.lastTickTime = Date().timeIntervalSinceReferenceDate
            }
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: engineQueue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(10))
            timer.setEventHandler { [weak self] in
                self?.engineTick()
            }
            timer.resume()
            self.engineTimer = timer
        }
    }

    private func engineTick() {
        let now = Date().timeIntervalSinceReferenceDate
        let deltaSec = min(max(now - lastTickTime, 0.0), 1.0)
        lastTickTime = now

        controlLock.lock()
        let speedSnap = lockedSpeedKmh
        let joyIntensity = lockedJoyIntensity
        let joyAngle = lockedJoyAngle
        controlLock.unlock()

        let epochSnap = engineEpoch
        let pointsSnapshot = enginePoints
        let routeNameSnap = engineRouteName
        let modeSnapshot = engineExecutionMode
        let loopModeSnapshot = engineLoopMode
        let loopTargetSnapshot = engineLoopTarget
        let pausedSnapshot = engineIsPaused
        let simSnapshot = engineIsSimulating
        let locGenSnap = engineLocationGeneration

        var isMoving = false
        var nextLat = engineLat
        var nextLng = engineLng
        var nextCooldown = engineCooldownSec
        var nextIndex = engineRouteIndex
        var nextLoop = engineCurrentLoop
        var shouldPause = pausedSnapshot
        var updatedWaitAccumMs = waitAccumulatedMs
        var didCompleteFiniteRoute = false
        var shouldCheckLoop2Trigger = false
        var startedLoopBanner: Int? = nil

        let stepDistMeters = (speedSnap / 3.6) * deltaSec

        // 1. 處理手動虛擬方向盤
        if joyIntensity > 0 {
            let moveDist = stepDistMeters * joyIntensity
            let dest = EngineMath.moveLocation(lat: nextLat, lng: nextLng, distanceMeters: moveDist, bearingDegrees: joyAngle)
            if EngineMath.isValidCoordinate(lat: dest.lat, lng: dest.lng) {
                nextLat = dest.lat
                nextLng = dest.lng
                isMoving = true
            }
        }
        // 2. 處理自動路線循跡
        else if !pointsSnapshot.isEmpty && !pausedSnapshot && !isFinishingRoute {
            if pendingLoopTeleportWaitSec > 0 {
                let first = pointsSnapshot[0]
                nextLat = first.lat
                nextLng = first.lng
                let targetWaitMs = Double(pendingLoopTeleportWaitSec * 1000)
                if updatedWaitAccumMs < targetWaitMs {
                    let remaining = Int(ceil((targetWaitMs - updatedWaitAccumMs) / 1000.0))
                    nextCooldown = max(remaining, 1)
                    updatedWaitAccumMs += (deltaSec * 1000.0)
                } else {
                    pendingLoopTeleportWaitSec = 0
                    updatedWaitAccumMs = 0.0
                    nextCooldown = 0
                    nextIndex = pointsSnapshot.count > 1 ? 1 : 0
                }
            } else if nextIndex >= pointsSnapshot.count {
                nextIndex = max(0, pointsSnapshot.count - 1)
                shouldPause = true
            } else {
                let target = pointsSnapshot[nextIndex]
                if modeSnapshot == 1 && target.lapIndex == 2 {
                    shouldCheckLoop2Trigger = true
                }

                var arrivedCurrentNode = false
                if target.isTeleport {
                    if nextLat != target.lat || nextLng != target.lng {
                        isMoving = true
                    }
                    nextLat = target.lat
                    nextLng = target.lng
                    arrivedCurrentNode = true
                } else {
                    let distToTarget = EngineMath.getDistance(lat1: nextLat, lon1: nextLng, lat2: target.lat, lon2: target.lng)
                    if !distToTarget.isFinite || distToTarget <= stepDistMeters {
                        nextLat = target.lat
                        nextLng = target.lng
                        arrivedCurrentNode = true
                    } else {
                        nextCooldown = 0
                        let bearing = EngineMath.getBearing(lat1: nextLat, lon1: nextLng, lat2: target.lat, lon2: target.lng)
                        let dest = EngineMath.moveLocation(lat: nextLat, lng: nextLng, distanceMeters: stepDistMeters, bearingDegrees: bearing)
                        if EngineMath.isValidCoordinate(lat: dest.lat, lng: dest.lng) {
                            nextLat = dest.lat
                            nextLng = dest.lng
                        }
                        isMoving = true
                    }
                }

                if arrivedCurrentNode {
                    let targetWaitMs = Double(target.waitTimeSec * 1000)
                    if targetWaitMs > 0 && updatedWaitAccumMs < targetWaitMs {
                        let remaining = Int(ceil((targetWaitMs - updatedWaitAccumMs) / 1000.0))
                        nextCooldown = max(remaining, 1)
                        updatedWaitAccumMs += (deltaSec * 1000.0)
                    } else {
                        nextCooldown = 0
                        updatedWaitAccumMs = 0.0
                        if nextIndex + 1 < pointsSnapshot.count {
                            nextIndex += 1
                        } else {
                            let shouldLoop = (loopTargetSnapshot == 0) || (nextLoop < loopTargetSnapshot - 1)
                            if shouldLoop {
                                nextLoop += 1
                                if modeSnapshot == 1 && nextLoop == 1 {
                                    shouldCheckLoop2Trigger = true
                                }
                                let first = pointsSnapshot[0]
                                if modeSnapshot == 2 {
                                    let cdSec = FruitHarvestEngine.calculateLoopCooldown(
                                        lastCoord: (nextLat, nextLng),
                                        firstCoord: (first.lat, first.lng)
                                    )
                                    nextLat = first.lat
                                    nextLng = first.lng
                                    isMoving = true
                                    if cdSec > 0 {
                                        nextIndex = 0
                                        pendingLoopTeleportWaitSec = cdSec
                                        nextCooldown = cdSec
                                        updatedWaitAccumMs = 0.0
                                    } else {
                                        nextIndex = pointsSnapshot.count > 1 ? 1 : 0
                                    }
                                } else if modeSnapshot == 0 && loopModeSnapshot == .teleportToStart {
                                    nextLat = first.lat
                                    nextLng = first.lng
                                    isMoving = true
                                    if first.waitTimeSec > 0 {
                                        nextIndex = 0
                                        pendingLoopTeleportWaitSec = first.waitTimeSec
                                        nextCooldown = first.waitTimeSec
                                        updatedWaitAccumMs = 0.0
                                    } else {
                                        nextIndex = pointsSnapshot.count > 1 ? 1 : 0
                                    }
                                } else if modeSnapshot == 0 && loopModeSnapshot == .closedLoop && pointsSnapshot.count > 1 {
                                    let distToFirst = EngineMath.getDistance(lat1: nextLat, lon1: nextLng, lat2: first.lat, lon2: first.lng)
                                    nextIndex = (distToFirst <= stepDistMeters) ? 1 : 0
                                } else {
                                    nextIndex = 0
                                }
                                startedLoopBanner = nextLoop + 1
                            } else {
                                shouldPause = true
                                engineIsPaused = true
                                isFinishingRoute = true
                                didCompleteFiniteRoute = true
                            }
                        }
                    }
                }
            }
        }

        let indexOrLoopChanged = (nextIndex != self.engineRouteIndex) || (nextLoop != self.engineCurrentLoop)
        self.engineLat = nextLat
        self.engineLng = nextLng
        self.engineRouteIndex = nextIndex
        self.engineCurrentLoop = nextLoop
        self.engineCooldownSec = nextCooldown
        self.waitAccumulatedMs = updatedWaitAccumMs

        if shouldCheckLoop2Trigger || startedLoopBanner != nil {
            DispatchQueue.main.async {
                guard self.publishedEpoch == epochSnap else { return }
                if shouldCheckLoop2Trigger {
                    if let card = FlowerStationManager.shared.activeCard,
                       !card.isCountdownStarted,
                       card.boundRouteName == nil || card.boundRouteName == routeNameSnap {
                        FlowerStationManager.shared.triggerLoop2Countdown()
                    }
                }
                if let lp = startedLoopBanner {
                    self.showToast("開始第 \(lp) 圈")
                }
            }
        }

        let shouldUpdateUiCoords = (now - lastUiCoordDispatchTime >= 0.4) || indexOrLoopChanged || didCompleteFiniteRoute
        if shouldUpdateUiCoords {
            lastUiCoordDispatchTime = now
            let estimatedRemSec: Double? = !pointsSnapshot.isEmpty ? Self.estimateRemainingSeconds(
                points: pointsSnapshot,
                currentIndex: nextIndex,
                currentLat: nextLat,
                currentLng: nextLng,
                speedKmh: speedSnap,
                currentLoop: nextLoop,
                loopTarget: loopTargetSnapshot,
                waitAccumMs: updatedWaitAccumMs,
                extraWaitSec: pendingLoopTeleportWaitSec
            ) : nil

            DispatchQueue.main.async {
                guard self.publishedEpoch == epochSnap else { return }
                if didCompleteFiniteRoute {
                    self.stopRoute(keepSavedProgress: false, customToast: "已完成所有目標圈數！")
                    return
                }
                if self.isRoutePaused && !isMoving {
                    return
                }
                if self.currentLat != nextLat { self.currentLat = nextLat }
                if self.currentLng != nextLng { self.currentLng = nextLng }
                if self.cooldownRemainingSec != nextCooldown { self.cooldownRemainingSec = nextCooldown }
                if self.currentRouteIndex != nextIndex { self.currentRouteIndex = nextIndex }
                if self.routeCurrentLoop != nextLoop { self.routeCurrentLoop = nextLoop }
                if let rem = estimatedRemSec {
                    let etaText = Self.etaDateFormatter.string(from: Date().addingTimeInterval(rem))
                    if self.etaString != etaText { self.etaString = etaText }
                } else if self.etaString != "--:--" {
                    self.etaString = "--:--"
                }
                if self.isRoutePaused != shouldPause {
                    self.isRoutePaused = shouldPause
                }
            }
        }

        if isMoving {
            controlLock.lock()
            lastPushTime = now
            controlLock.unlock()
            pushLocationDirect(lat: nextLat, lng: nextLng, generation: locGenSnap)
        } else if simSnapshot {
            controlLock.lock()
            let needHeartbeat = (now - lastPushTime) >= 1.0
            if needHeartbeat { lastPushTime = now }
            controlLock.unlock()
            if needHeartbeat {
                pushLocationDirect(lat: nextLat, lng: nextLng, generation: locGenSnap)
            }
        }

        if !didCompleteFiniteRoute && !pointsSnapshot.isEmpty && !pausedSnapshot && (now - lastAutoSaveTime >= 1.5) {
            lastAutoSaveTime = now
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.publishedEpoch == epochSnap else { return }
                self.autoSaveCurrentProgress()
            }
        }
    }

    private static func estimateRemainingSeconds(
        points: [RouteNode],
        currentIndex: Int,
        currentLat: Double,
        currentLng: Double,
        speedKmh: Double,
        currentLoop: Int,
        loopTarget: Int,
        waitAccumMs: Double,
        extraWaitSec: Int
    ) -> Double {
        guard !points.isEmpty else { return 0.0 }
        let safeSpeedMps = max(speedKmh / 3.6, 0.1)
        var remSec = 0.0

        if extraWaitSec > 0 {
            remSec += max(Double(extraWaitSec) - waitAccumMs / 1000.0, 0.0)
            for i in 1..<points.count {
                if !points[i].isTeleport {
                    remSec += EngineMath.getDistance(lat1: points[i - 1].lat, lon1: points[i - 1].lng, lat2: points[i].lat, lon2: points[i].lng) / safeSpeedMps
                }
                remSec += Double(points[i].waitTimeSec)
            }
        } else {
            let safeIdx = min(max(currentIndex, 0), points.count - 1)
            let curTarget = points[safeIdx]
            if curTarget.isTeleport {
                remSec += max(Double(curTarget.waitTimeSec) - waitAccumMs / 1000.0, 0.0)
            } else {
                let dist = EngineMath.getDistance(lat1: currentLat, lon1: currentLng, lat2: curTarget.lat, lon2: curTarget.lng)
                if dist <= 0.5 {
                    remSec += max(Double(curTarget.waitTimeSec) - waitAccumMs / 1000.0, 0.0)
                } else {
                    remSec += (dist / safeSpeedMps) + Double(curTarget.waitTimeSec)
                }
            }
            if safeIdx + 1 < points.count {
                for i in (safeIdx + 1)..<points.count {
                    if !points[i].isTeleport {
                        remSec += EngineMath.getDistance(lat1: points[i - 1].lat, lon1: points[i - 1].lng, lat2: points[i].lat, lon2: points[i].lng) / safeSpeedMps
                    }
                    remSec += Double(points[i].waitTimeSec)
                }
            }
        }

        if loopTarget > 1 && currentLoop < loopTarget - 1 {
            var fullLapSec = Double(points[0].waitTimeSec)
            for i in 1..<points.count {
                if !points[i].isTeleport {
                    fullLapSec += EngineMath.getDistance(lat1: points[i - 1].lat, lon1: points[i - 1].lng, lat2: points[i].lat, lon2: points[i].lng) / safeSpeedMps
                }
                fullLapSec += Double(points[i].waitTimeSec)
            }
            remSec += Double(loopTarget - 1 - currentLoop) * fullLapSec
        }

        return max(remSec, 0.0)
    }

    private func pushCurrentLocation(lat: Double? = nil, lng: Double? = nil) {
        let targetLat = lat ?? currentLat
        let targetLng = lng ?? currentLng
        let gen = engineQueue.sync { engineLocationGeneration }
        pushLocationDirect(lat: targetLat, lng: targetLng, generation: gen)
    }

    private func pushLocationDirect(lat: Double, lng: Double, generation: UInt64) {
        guard EngineMath.isValidCoordinate(lat: lat, lng: lng) else { return }
        let pPath = resolvedPairingPath()
        let devIP = deviceIP

        LocationEngine.submitMovePush(
            latitude: lat,
            longitude: lng,
            pairingPath: pPath,
            deviceIP: devIP,
            generation: generation
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let outcome):
                    self.pushFailureCount = 0
                    if !outcome.resolvedDeviceIP.isEmpty && outcome.resolvedDeviceIP != self.deviceIP {
                        self.deviceIP = outcome.resolvedDeviceIP
                    }
                    if !self.hasTestedHandshake {
                        self.hasTestedHandshake = true
                    }
                    if !self.isSimulatingLocation {
                        self.isSimulatingLocation = true
                    }
                case .failure(let err):
                    if case .cancelled = err { return }
                    self.pushFailureCount += 1
                    if self.pushFailureCount == 15 || (self.pushFailureCount > 15 && self.pushFailureCount % 30 == 0) {
                        if self.isSimulatingLocation {
                            self.isSimulatingLocation = false
                        }
                        self.showToast("通道暫時中斷 (\(err.localizedDescription))，正在嘗試重連...", isError: true)
                    }
                }
            }
        }
    }

    /// 檢查通道握手狀態（具備 single-flight 併發防重入；永遠保留最後一次使用者意圖，絕不同時發出多條握手測試）。
    public func ensureHandshakeVerified(actionName: String = "定位", targetCoord: (lat: Double, lng: Double)? = nil, action: @escaping () -> Void) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.ensureHandshakeVerified(actionName: actionName, targetCoord: targetCoord, action: action)
            }
            return
        }

        if hasTestedHandshake {
            action()
            return
        }

        let req = PendingHandshakeRequest(actionName: actionName, targetCoord: targetCoord, action: action)
        if isHandshakeInFlight {
            pendingHandshake = req
            showToast("通道握手進行中，完成後將執行【\(actionName)】...")
            return
        }

        runHandshakeProbe(request: req, showReadyBanner: false)
    }

    /// 握手並準備連線 (用於設定頁「測試通道握手」，或搖桿初始化)
    public func prepareConnection() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.prepareConnection()
            }
            return
        }

        let req = PendingHandshakeRequest(actionName: "測試通道握手", targetCoord: nil, action: nil)
        if isHandshakeInFlight {
            pendingHandshake = req
            showToast("通道握手正在進行中，請稍候...")
            return
        }

        runHandshakeProbe(request: req, showReadyBanner: true)
    }

    /// 設定頁專用的通道握手測試（經由 AutoFarmSession 統一單飛狀態機，確保同步 generation 與 lastPushTime）
    public func runHandshakeTestFromSettings(completion: @escaping (Bool, String) -> Void) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.runHandshakeTestFromSettings(completion: completion)
            }
            return
        }

        if isHandshakeInFlight {
            completion(false, "通道握手正在進行中，請稍候再試。")
            return
        }

        isHandshakeInFlight = true
        let lat = currentLat
        let lng = currentLng
        let pPath = resolvedPairingPath()
        let devIP = deviceIP

        LocationEngine.setAndVerify(
            latitude: lat,
            longitude: lng,
            pairingPath: pPath,
            deviceIP: devIP
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else {
                    completion(false, "工作階段已釋放")
                    return
                }
                let deferredReq = self.pendingHandshake
                self.pendingHandshake = nil
                self.isHandshakeInFlight = false

                switch result {
                case .success(let outcome):
                    if !outcome.resolvedDeviceIP.isEmpty && outcome.resolvedDeviceIP != self.deviceIP {
                        self.deviceIP = outcome.resolvedDeviceIP
                    }
                    let latestGen = LocationEngine.generation
                    self.hasTestedHandshake = true
                    self.isSimulatingLocation = true
                    self.pushFailureCount = 0

                    self.controlLock.lock()
                    self.lastPushTime = Date().timeIntervalSinceReferenceDate
                    self.controlLock.unlock()

                    self.bumpAndSyncEngineState(
                        lat: lat,
                        lng: lng,
                        simulating: true,
                        locationGen: latestGen
                    )
                    self.ensureEngineRunning()
                    completion(true, "通道握手成功 (\(self.deviceIP))！底層調試服務已就緒，可開回行動數據開始巡航。")
                    deferredReq?.action?()
                case .failure(let err):
                    if case .cancelled = err {
                        completion(false, "通道握手已中止，請再試一次。")
                        return
                    }
                    self.hasTestedHandshake = false
                    self.isSimulatingLocation = false
                    self.bumpAndSyncEngineState(simulating: false)
                    completion(false, "握手未成功: \(err.localizedDescription)")
                }
            }
        }
    }

    private func runHandshakeProbe(request: PendingHandshakeRequest, showReadyBanner: Bool) {
        isHandshakeInFlight = true
        pendingHandshake = request
        showToast(showReadyBanner ? "正在建立調試通道握手..." : "正在進行通道握手預檢...")

        let pPath = resolvedPairingPath()
        let probeLat = request.targetCoord?.lat ?? currentLat
        let probeLng = request.targetCoord?.lng ?? currentLng
        let devIP = deviceIP

        LocationEngine.setAndVerify(
            latitude: probeLat,
            longitude: probeLng,
            pairingPath: pPath,
            deviceIP: devIP
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let latestReq = self.pendingHandshake ?? request
                self.pendingHandshake = nil
                self.isHandshakeInFlight = false

                switch result {
                case .success(let outcome):
                    if !outcome.resolvedDeviceIP.isEmpty && outcome.resolvedDeviceIP != self.deviceIP {
                        self.deviceIP = outcome.resolvedDeviceIP
                    }
                    let latestGen = LocationEngine.generation
                    self.hasTestedHandshake = true
                    self.isSimulatingLocation = true
                    self.pushFailureCount = 0

                    self.controlLock.lock()
                    self.lastPushTime = Date().timeIntervalSinceReferenceDate
                    self.controlLock.unlock()

                    if let tc = latestReq.targetCoord {
                        self.currentLat = tc.lat
                        self.currentLng = tc.lng
                        self.bumpAndSyncEngineState(
                            lat: tc.lat,
                            lng: tc.lng,
                            simulating: true,
                            locationGen: latestGen
                        )
                    } else {
                        self.bumpAndSyncEngineState(
                            simulating: true,
                            locationGen: latestGen
                        )
                    }

                    if let pendingAction = latestReq.action {
                        self.showToast("通道握手成功，已建立定位連線！")
                        pendingAction()
                    } else {
                        self.ensureEngineRunning()
                        self.showToast("通道握手成功！可開回行動數據開始巡航")
                    }

                case .failure(let err):
                    if case .cancelled = err {
                        self.showToast("通道操作已中止")
                        return
                    }
                    self.hasTestedHandshake = false
                    self.isSimulatingLocation = false
                    let reason = err.localizedDescription

                    if showReadyBanner && latestReq.action == nil {
                        self.showToast("連線未就緒: \(reason)", isError: true)
                    } else {
                        self.showToast("通道尚未握手或連線失敗！", isError: true)
                        let alertMsg = """
在執行【\(latestReq.actionName)】前檢測到調試通道尚未建立連線。

可能原因與排查方式：
1. 請確認 LocalDevVPN (10.7.1.1 / 10.7.0.1) 是否已連線。
2. 4G 免 Wi-Fi SOP：請下拉手機控制中心先暫時關閉「行動數據」，至設定中點擊【測試通道握手】，成功後再開回行動數據。
3. 請至「設定」確認已載入有效的 RPPairing 配對憑證。

診斷資訊：
\(reason)
"""
                        self.handshakeAlertInfo = HandshakeAlertInfo(
                            title: "⚠️ 通道尚未握手 / 連線失敗",
                            message: alertMsg,
                            actionName: latestReq.actionName
                        )
                    }
                }
            }
        }
    }

    public func showToast(_ msg: String, isError: Bool = false) {
        DispatchQueue.main.async {
            self.toastGeneration &+= 1
            let currentGen = self.toastGeneration
            self.toastMessage = msg
            self.isToastError = isError
            let duration = isError ? 4.0 : 2.5
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                if self.toastGeneration == currentGen {
                    self.toastMessage = nil
                    self.isToastError = false
                }
            }
        }
    }
}

// MARK: - 真實硬體 GPS 監聽器 (正確等候定位授權回呼，避免尚未授權前 requestLocation 直接失敗)
public final class RealLocationWatcher: NSObject, CLLocationManagerDelegate {
    public static let shared = RealLocationWatcher()
    private let manager = CLLocationManager()
    private var completions: [(CLLocationCoordinate2D) -> Void] = []

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    public func requestRealLocation(completion: @escaping (CLLocationCoordinate2D) -> Void) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.requestRealLocation(completion: completion)
            }
            return
        }

        completions.append(completion)
        let status = manager.authorizationStatus
        switch status {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            completions.removeAll()
        @unknown default:
            completions.removeAll()
        }
    }

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard !completions.isEmpty else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .denied, .restricted:
            completions.removeAll()
        default:
            break
        }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let callbacks = completions
        completions.removeAll()
        for cb in callbacks {
            cb(loc.coordinate)
        }
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        completions.removeAll()
    }
}
