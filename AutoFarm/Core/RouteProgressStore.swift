import Foundation
import Combine

public struct RouteProgress: Codable, Identifiable {
    public var id: String { routeId?.uuidString ?? routeName }
    public var routeId: UUID?
    public var routeName: String
    public var currentLoop: Int // 0-based
    public var loopTarget: Int  // 0 = 無限
    public var currentRouteIndex: Int
    public var totalPoints: Int
    public var savedTimestamp: Int64
    public var routePoints: [RouteNode]
    public var basePoints: [RouteNode]?
    public var executionMode: Int // 0: 直線, 1: 種花, 2: 果實, 3: 同心圓
    public var loopMode: LoopMode?
    public var flowerSettings: MultiFlowerSettings?
    public var fruitWalkDistance: Double
    public var interruptedLat: Double?
    public var interruptedLng: Double?

    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter
    }()

    public var formattedTime: String {
        let date = Date(timeIntervalSince1970: Double(savedTimestamp) / 1000.0)
        return Self.displayDateFormatter.string(from: date)
    }

    /// 統一換算為使用者視角的基準航點／花苞／果實／環節編號 (1-based) 與總數
    public var displayProgressPoint: (current: Int, total: Int) {
        guard !routePoints.isEmpty else { return (1, max(totalPoints, 1)) }
        let safeIdx = min(max(currentRouteIndex, 0), routePoints.count - 1)
        let baseCount = (basePoints?.isEmpty == false) ? basePoints!.count : totalPoints
        if executionMode == 1, let fIdx = routePoints[safeIdx].flowerIndex {
            let tot = routePoints[safeIdx].totalFlowers ?? max(baseCount, 1)
            return (min(max(fIdx, 1), max(tot, 1)), max(tot, 1))
        } else if executionMode == 2, let frIdx = routePoints[safeIdx].fruitIndex {
            let tot = routePoints[safeIdx].totalFruits ?? max(baseCount, 1)
            return (min(max(frIdx, 1), max(tot, 1)), max(tot, 1))
        } else if executionMode == 0, let bp = basePoints, !bp.isEmpty {
            if routePoints.count <= 1 { return (1, bp.count) }
            let dispIdx = (safeIdx - 1 + bp.count) % bp.count
            return (dispIdx + 1, bp.count)
        } else if executionMode == 3 {
            return (safeIdx + 1, max(routePoints.count, 1))
        }
        return (safeIdx + 1, max(routePoints.count, 1))
    }

    public init(
        routeId: UUID? = nil,
        routeName: String,
        currentLoop: Int,
        loopTarget: Int,
        currentRouteIndex: Int,
        totalPoints: Int,
        savedTimestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        routePoints: [RouteNode],
        basePoints: [RouteNode]? = nil,
        executionMode: Int = 0,
        loopMode: LoopMode? = nil,
        flowerSettings: MultiFlowerSettings? = nil,
        fruitWalkDistance: Double = 80.0,
        interruptedLat: Double? = nil,
        interruptedLng: Double? = nil
    ) {
        self.routeId = routeId
        self.routeName = routeName
        self.currentLoop = currentLoop
        self.loopTarget = loopTarget
        self.currentRouteIndex = currentRouteIndex
        self.totalPoints = totalPoints
        self.savedTimestamp = savedTimestamp
        self.routePoints = routePoints
        self.basePoints = basePoints
        self.executionMode = executionMode
        self.loopMode = loopMode
        self.flowerSettings = flowerSettings
        self.fruitWalkDistance = fruitWalkDistance
        self.interruptedLat = interruptedLat
        self.interruptedLng = interruptedLng
    }
}

public final class RouteProgressStore: ObservableObject {
    public static let shared = RouteProgressStore()

    private static let legacyUserDefaultsKey = "AutoFarm_RouteProgressStore"
    private static let legacyDocumentsFileName = "route_progress_backup.json"
    private static let storageFileName = "progress.json"

    private let cacheLock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.autofarm.routeprogress.io", qos: .utility)
    @Published public private(set) var progressMap: [String: RouteProgress] = [:]

    private init() {
        let loaded = Self.loadInitialDictAndMigrate()
        self.progressMap = loaded
    }

    private static var storageURL: URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("RouteProgress", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(storageFileName)
    }

    private static var legacyDocumentsURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(legacyDocumentsFileName)
    }

    private static func storageKey(for progress: RouteProgress) -> String {
        progress.routeId?.uuidString ?? progress.routeName
    }

    public static func saveProgress(_ progress: RouteProgress) {
        shared.save(progress)
    }

    public static func getProgress(for routeName: String, routeId: UUID? = nil) -> RouteProgress? {
        shared.get(routeName: routeName, routeId: routeId)
    }

    public static func clearProgress(for routeName: String, routeId: UUID? = nil) {
        shared.clear(routeName: routeName, routeId: routeId)
    }

    public static func clearProgress(for progress: RouteProgress) {
        shared.clear(routeName: progress.routeName, routeId: progress.routeId)
    }

    public static func clearAll() {
        shared.clearAllEntries()
    }

    public static func hasProgress(for routeName: String, routeId: UUID? = nil) -> Bool {
        shared.get(routeName: routeName, routeId: routeId) != nil
    }

    public static func listAllSavedProgress() -> [RouteProgress] {
        shared.listAll()
    }

    private func save(_ progress: RouteProgress) {
        let key = Self.storageKey(for: progress)
        cacheLock.lock()
        var updated = progressMap
        if progress.routeId != nil {
            updated.removeValue(forKey: progress.routeName)
        }
        updated[key] = progress
        progressMap = updated
        cacheLock.unlock()

        persistAsync(snapshot: updated)
    }

    private func get(routeName: String, routeId: UUID?) -> RouteProgress? {
        cacheLock.lock()
        let snapshot = progressMap
        cacheLock.unlock()
        if let rid = routeId, let exact = snapshot[rid.uuidString] {
            return exact
        }
        if let byName = snapshot[routeName] {
            return byName
        }
        return snapshot.values.first(where: { $0.routeName == routeName })
    }

    private func clear(routeName: String, routeId: UUID?) {
        cacheLock.lock()
        var updated = progressMap
        if let rid = routeId {
            updated.removeValue(forKey: rid.uuidString)
        }
        updated.removeValue(forKey: routeName)
        progressMap = updated
        cacheLock.unlock()

        persistAsync(snapshot: updated)
    }

    private func clearAllEntries() {
        cacheLock.lock()
        progressMap = [:]
        cacheLock.unlock()

        persistAsync(snapshot: [:])
    }

    private func listAll() -> [RouteProgress] {
        cacheLock.lock()
        let values = Array(progressMap.values)
        cacheLock.unlock()
        return values.sorted { $0.savedTimestamp > $1.savedTimestamp }
    }

    private func persistAsync(snapshot: [String: RouteProgress]) {
        ioQueue.async {
            guard let url = Self.storageURL else { return }
            if snapshot.isEmpty {
                try? FileManager.default.removeItem(at: url)
                return
            }
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }

    private static func loadInitialDictAndMigrate() -> [String: RouteProgress] {
        // 1. 優先讀取受保護的 Application Support 儲存檔
        if let url = storageURL,
           let fileData = try? Data(contentsOf: url),
           let dict = try? JSONDecoder().decode([String: RouteProgress].self, from: fileData),
           !dict.isEmpty {
            return dict
        }

        // 2. 遷移舊版 UserDefaults 或公開 Documents 備份檔，並清除舊公開位置避免經緯度外露
        var migrated: [String: RouteProgress]? = nil
        if let udData = UserDefaults.standard.data(forKey: legacyUserDefaultsKey),
           let dict = try? JSONDecoder().decode([String: RouteProgress].self, from: udData),
           !dict.isEmpty {
            migrated = dict
        } else if let legacyDoc = legacyDocumentsURL,
                  let docData = try? Data(contentsOf: legacyDoc),
                  let dict = try? JSONDecoder().decode([String: RouteProgress].self, from: docData),
                  !dict.isEmpty {
            migrated = dict
        }

        if let migrated, let dest = storageURL, let data = try? JSONEncoder().encode(migrated) {
            try? data.write(to: dest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        UserDefaults.standard.removeObject(forKey: legacyUserDefaultsKey)
        if let legacyDoc = legacyDocumentsURL, FileManager.default.fileExists(atPath: legacyDoc.path) {
            try? FileManager.default.removeItem(at: legacyDoc)
        }
        return migrated ?? [:]
    }
}
