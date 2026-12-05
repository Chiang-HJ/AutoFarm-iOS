import Foundation
import Combine
import CoreLocation

public enum DatabaseSortMode: String, CaseIterable, Identifiable {
    case recentlyUsed = "最近使用"
    case nameAsc = "名稱 A → Z"
    case nameDesc = "名稱 Z → A"
    case timeDesc = "加入時間 (新→舊)"
    case timeAsc = "加入時間 (舊→新)"
    case pinFirst = "置頂優先"

    public var id: String { rawValue }
}

private protocol SortableDatabaseEntry {
    var name: String { get }
    var isPinned: Bool { get }
    var createdAt: Date { get }
    var lastUsedAt: Date? { get }
}

public struct SavedLocation: Identifiable, Codable, Equatable, SortableDatabaseEntry {
    public var id: UUID = UUID()
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var isPinned: Bool = false
    public var tag: String = ""
    public var note: String = ""
    public var createdAt: Date = Date()
    public var lastUsedAt: Date? = nil

    public init(
        id: UUID = UUID(),
        name: String,
        latitude: Double,
        longitude: Double,
        isPinned: Bool = false,
        tag: String = "",
        note: String = "",
        createdAt: Date = Date(),
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.isPinned = isPinned
        self.tag = tag
        self.note = note
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? "自訂座標"
        let rawLat = try container.decodeIfPresent(Double.self, forKey: .latitude) ?? 25.033964
        let rawLng = try container.decodeIfPresent(Double.self, forKey: .longitude) ?? 121.564468
        let valid = EngineMath.validateAndNormalizeCoordinates(first: rawLat, second: rawLng)
        self.latitude = valid?.lat ?? 25.033964
        self.longitude = valid?.lng ?? 121.564468
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.tag = try container.decodeIfPresent(String.self, forKey: .tag) ?? ""
        self.note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }
}

public struct SavedRoute: Identifiable, Codable, Equatable, SortableDatabaseEntry {
    public var id: UUID = UUID()
    public var name: String
    public var nodes: [RouteNode]
    public var isPinned: Bool = false
    public var tag: String = ""
    public var note: String = ""
    public var createdAt: Date = Date()
    public var lastUsedAt: Date? = nil

    public init(
        id: UUID = UUID(),
        name: String,
        nodes: [RouteNode],
        isPinned: Bool = false,
        tag: String = "",
        note: String = "",
        createdAt: Date = Date(),
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.nodes = nodes
        self.isPinned = isPinned
        self.tag = tag
        self.note = note
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? "自訂路線"
        let decodedNodes = (try? container.decodeIfPresent([RouteNode].self, forKey: .nodes)) ?? []
        self.nodes = decodedNodes.filter { $0.isValidCoordinate }
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.tag = try container.decodeIfPresent(String.self, forKey: .tag) ?? ""
        self.note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }
}

public enum HistoryActionType: String, Codable {
    case teleport = "單點瞬移"
    case linearRoute = "直線巡航"
    case flowerRoute = "繞圈種花"
    case fruitRoute = "跳收果實"
    case concentricRoute = "同心圓種花"
}

public struct LocationHistoryItem: Identifiable, Codable, Equatable {
    public var id: UUID = UUID()
    public var type: HistoryActionType
    public var title: String
    public var latitude: Double
    public var longitude: Double
    public var routeNodes: [RouteNode]?
    public var loops: Int = 0
    public var loopMode: LoopMode = .closedLoop
    public var flowerSettings: MultiFlowerSettings?
    public var fruitWalkDistance: Double = 80.0
    public var concentricRadius: Double = 30.0
    public var concentricStep: Double = 10.0
    public var concentricMode: ConcentricMode = .multiRing
    public var timestamp: Date = Date()

    private static let displayDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM/dd HH:mm:ss"
        return df
    }()

    public var formattedTime: String {
        Self.displayDateFormatter.string(from: timestamp)
    }

    public static func == (lhs: LocationHistoryItem, rhs: LocationHistoryItem) -> Bool {
        lhs.id == rhs.id
    }

    public init(
        id: UUID = UUID(),
        type: HistoryActionType,
        title: String,
        latitude: Double,
        longitude: Double,
        routeNodes: [RouteNode]? = nil,
        loops: Int = 0,
        loopMode: LoopMode = .closedLoop,
        flowerSettings: MultiFlowerSettings? = nil,
        fruitWalkDistance: Double = 80.0,
        concentricRadius: Double = 30.0,
        concentricStep: Double = 10.0,
        concentricMode: ConcentricMode = .multiRing,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.latitude = latitude
        self.longitude = longitude
        self.routeNodes = routeNodes
        self.loops = loops
        self.loopMode = loopMode
        self.flowerSettings = flowerSettings
        self.fruitWalkDistance = fruitWalkDistance
        self.concentricRadius = concentricRadius
        self.concentricStep = concentricStep
        self.concentricMode = concentricMode
        self.timestamp = timestamp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.type = try container.decodeIfPresent(HistoryActionType.self, forKey: .type) ?? .teleport
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? "歷史定位"
        self.latitude = try container.decodeIfPresent(Double.self, forKey: .latitude) ?? 25.033964
        self.longitude = try container.decodeIfPresent(Double.self, forKey: .longitude) ?? 121.564468
        self.routeNodes = try container.decodeIfPresent([RouteNode].self, forKey: .routeNodes)
        self.loops = try container.decodeIfPresent(Int.self, forKey: .loops) ?? 0
        self.loopMode = try container.decodeIfPresent(LoopMode.self, forKey: .loopMode) ?? .closedLoop
        self.flowerSettings = try container.decodeIfPresent(MultiFlowerSettings.self, forKey: .flowerSettings)
        self.fruitWalkDistance = try container.decodeIfPresent(Double.self, forKey: .fruitWalkDistance) ?? 80.0
        self.concentricRadius = try container.decodeIfPresent(Double.self, forKey: .concentricRadius) ?? 30.0
        self.concentricStep = try container.decodeIfPresent(Double.self, forKey: .concentricStep) ?? 10.0
        self.concentricMode = try container.decodeIfPresent(ConcentricMode.self, forKey: .concentricMode) ?? .multiRing
        self.timestamp = try container.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
    }
}

public struct DatabaseBackupPayload: Codable {
    public var version: Int = 1
    public var exportDate: Date = Date()
    public var savedLocations: [SavedLocation] = []
    public var savedRoutes: [SavedRoute] = []
    public var locationHistory: [LocationHistoryItem] = []
    public var bookmarks: [String: String]? = nil

    public init(
        version: Int = 1,
        exportDate: Date = Date(),
        savedLocations: [SavedLocation],
        savedRoutes: [SavedRoute],
        locationHistory: [LocationHistoryItem],
        bookmarks: [String: String]? = nil
    ) {
        self.version = version
        self.exportDate = exportDate
        self.savedLocations = savedLocations
        self.savedRoutes = savedRoutes
        self.locationHistory = locationHistory
        self.bookmarks = bookmarks
    }
}

public final class SavedDatabaseStore: ObservableObject {
    public static let shared = SavedDatabaseStore()

    @Published public var savedLocations: [SavedLocation] = []
    @Published public var savedRoutes: [SavedRoute] = []
    @Published public var locationHistory: [LocationHistoryItem] = []

    private let legacyLocationsKey = "com.autofarm.saved_locations"
    private let legacyRoutesKey = "com.autofarm.saved_routes"
    private let legacyHistoryV2Key = "com.autofarm.location_history_v2"
    private let legacyHistoryV1Key = "com.autofarm.teleport_history"
    private let hasEverInitializedKey = "com.autofarm.has_initialized_defaults_v2"
    private let ioQueue = DispatchQueue(label: "com.autofarm.database.io", qos: .utility)

    private static let backupFileDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        return df
    }()

    private static let gpxCommentRegex = try? NSRegularExpression(pattern: "<!--[\\s\\S]*?-->", options: [])
    private static let rteRegex = try? NSRegularExpression(pattern: "<rte\\b[^>]*>([\\s\\S]*?)</rte>", options: .caseInsensitive)
    private static let trkRegex = try? NSRegularExpression(pattern: "<trk\\b[^>]*>([\\s\\S]*?)</trk>", options: .caseInsensitive)
    private static let nameRegex = try? NSRegularExpression(pattern: "<name\\b[^>]*>([\\s\\S]*?)</name>", options: .caseInsensitive)
    private static let latRegex = try? NSRegularExpression(pattern: "\\blat=[\"']([^\"']+)[\"']", options: .caseInsensitive)
    private static let lonRegex = try? NSRegularExpression(pattern: "\\b(?:lon|lng)=[\"']([^\"']+)[\"']", options: .caseInsensitive)

    public func filteredLocations(query: String = "", sortMode: DatabaseSortMode = .pinFirst) -> [SavedLocation] {
        var list = savedLocations
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.name.lowercased().contains(q) ||
                $0.tag.lowercased().contains(q) ||
                $0.note.lowercased().contains(q) ||
                String(format: "%.5f", $0.latitude).contains(q) ||
                String(format: "%.5f", $0.longitude).contains(q)
            }
        }
        return sortEntries(list, mode: sortMode)
    }

    public func filteredRoutes(query: String = "", sortMode: DatabaseSortMode = .pinFirst) -> [SavedRoute] {
        var list = savedRoutes
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.name.lowercased().contains(q) ||
                $0.tag.lowercased().contains(q) ||
                $0.note.lowercased().contains(q)
            }
        }
        return sortEntries(list, mode: sortMode)
    }

    private func sortEntries<T: SortableDatabaseEntry>(_ items: [T], mode: DatabaseSortMode) -> [T] {
        items.sorted { a, b in
            switch mode {
            case .recentlyUsed:
                let aUsed = a.lastUsedAt != nil
                let bUsed = b.lastUsedAt != nil
                if aUsed != bUsed { return aUsed && !bUsed }
                if let aTime = a.lastUsedAt, let bTime = b.lastUsedAt { return aTime > bTime }
                return a.createdAt > b.createdAt
            case .pinFirst:
                if a.isPinned != b.isPinned { return a.isPinned && !b.isPinned }
                return a.createdAt > b.createdAt
            case .nameAsc:
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .nameDesc:
                return a.name.localizedStandardCompare(b.name) == .orderedDescending
            case .timeDesc:
                return a.createdAt > b.createdAt
            case .timeAsc:
                return a.createdAt < b.createdAt
            }
        }
    }

    private init() {
        loadData()
    }

    // MARK: - 座標庫管理
    public func addLocation(name: String, latitude: Double, longitude: Double, tag: String = "", note: String = "") {
        guard let coords = EngineMath.validateAndNormalizeCoordinates(first: latitude, second: longitude) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "未命名座標 \(savedLocations.count + 1)" : trimmed
        let loc = SavedLocation(name: finalName, latitude: coords.lat, longitude: coords.lng, tag: tag, note: note)
        savedLocations.insert(loc, at: 0)
        saveLocations()
    }

    public func deleteLocation(id: UUID) {
        savedLocations.removeAll { $0.id == id }
        saveLocations()
    }

    public func togglePinLocation(id: UUID) {
        updateLocation(id: id) { $0.isPinned.toggle() }
    }

    public func updateLocationTag(id: UUID, tag: String) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        updateLocation(id: id) { $0.tag = clean }
    }

    public func updateLocationNote(id: UUID, note: String) {
        let clean = note.trimmingCharacters(in: .whitespacesAndNewlines)
        updateLocation(id: id) { $0.note = clean }
    }

    public func renameLocation(id: UUID, newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        updateLocation(id: id) { $0.name = clean }
    }

    public func useLocation(id: UUID) {
        updateLocation(id: id) { $0.lastUsedAt = Date() }
    }

    private func updateLocation(id: UUID, _ mutate: (inout SavedLocation) -> Void) {
        guard let idx = savedLocations.firstIndex(where: { $0.id == id }) else { return }
        mutate(&savedLocations[idx])
        saveLocations()
    }

    // MARK: - 路徑庫管理
    public func saveRoute(name: String, nodes: [RouteNode], tag: String = "", note: String = "", skipPersist: Bool = false) {
        let validNodes = nodes.filter { $0.isValidCoordinate }
        guard !validNodes.isEmpty else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "未命名路線 \(savedRoutes.count + 1)" : trimmed
        let r = SavedRoute(name: finalName, nodes: validNodes, tag: tag, note: note)
        savedRoutes.insert(r, at: 0)
        if !skipPersist {
            saveRoutes()
        }
    }

    public func deleteRoute(id: UUID) {
        if let target = savedRoutes.first(where: { $0.id == id }) {
            RouteProgressStore.clearProgress(for: target.name, routeId: target.id)
        }
        savedRoutes.removeAll { $0.id == id }
        saveRoutes()
    }

    public func togglePinRoute(id: UUID) {
        updateRouteField(id: id) { $0.isPinned.toggle() }
    }

    public func updateRouteTag(id: UUID, tag: String) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        updateRouteField(id: id) { $0.tag = clean }
    }

    public func updateRouteNote(id: UUID, note: String) {
        let clean = note.trimmingCharacters(in: .whitespacesAndNewlines)
        updateRouteField(id: id) { $0.note = clean }
    }

    public func renameRoute(id: UUID, newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        updateRouteField(id: id) { $0.name = clean }
    }

    public func useRoute(name: String) {
        if let idx = savedRoutes.firstIndex(where: { $0.name == name }) {
            savedRoutes[idx].lastUsedAt = Date()
            saveRoutes()
        }
    }

    public func updateRoute(id: UUID, name: String, nodes: [RouteNode], tag: String, note: String) {
        let validNodes = nodes.filter { $0.isValidCoordinate }
        guard !validNodes.isEmpty else { return }
        updateRouteField(id: id) { route in
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                route.name = trimmedName
            }
            route.nodes = validNodes
            route.tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            route.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func updateRouteField(id: UUID, _ mutate: (inout SavedRoute) -> Void) {
        guard let idx = savedRoutes.firstIndex(where: { $0.id == id }) else { return }
        mutate(&savedRoutes[idx])
        saveRoutes()
    }

    // MARK: - 全方位定位與巡航歷史紀錄管理
    public func addTeleportHistory(lat: Double, lng: Double, label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = trimmed.isEmpty ? "單點瞬移" : trimmed
        let item = LocationHistoryItem(type: .teleport, title: finalLabel, latitude: lat, longitude: lng)
        insertHistoryItem(item)
    }

    public func addLinearRouteHistory(name: String, basePoints: [RouteNode], loops: Int, mode: LoopMode) {
        let startCoord = basePoints.first.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) } ?? CLLocationCoordinate2D()
        let item = LocationHistoryItem(
            type: .linearRoute,
            title: name,
            latitude: startCoord.latitude,
            longitude: startCoord.longitude,
            routeNodes: basePoints,
            loops: loops,
            loopMode: mode
        )
        insertHistoryItem(item)
    }

    public func addFlowerRouteHistory(name: String, basePoints: [RouteNode], loops: Int, settings: MultiFlowerSettings) {
        let startCoord = basePoints.first.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) } ?? CLLocationCoordinate2D()
        let item = LocationHistoryItem(
            type: .flowerRoute,
            title: name,
            latitude: startCoord.latitude,
            longitude: startCoord.longitude,
            routeNodes: basePoints,
            loops: loops,
            flowerSettings: settings
        )
        insertHistoryItem(item)
    }

    public func addFruitRouteHistory(name: String, basePoints: [RouteNode], loops: Int, walkDistance: Double) {
        let startCoord = basePoints.first.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) } ?? CLLocationCoordinate2D()
        let item = LocationHistoryItem(
            type: .fruitRoute,
            title: name,
            latitude: startCoord.latitude,
            longitude: startCoord.longitude,
            routeNodes: basePoints,
            loops: loops,
            fruitWalkDistance: walkDistance
        )
        insertHistoryItem(item)
    }

    public func addConcentricRouteHistory(centerLat: Double, centerLng: Double, radius: Double, step: Double, mode: ConcentricMode) {
        let item = LocationHistoryItem(
            type: .concentricRoute,
            title: "同心圓種花 (\(Int(radius))m)",
            latitude: centerLat,
            longitude: centerLng,
            concentricRadius: radius,
            concentricStep: step,
            concentricMode: mode
        )
        insertHistoryItem(item)
    }

    private func insertHistoryItem(_ item: LocationHistoryItem) {
        locationHistory.insert(item, at: 0)
        if locationHistory.count > 150 {
            locationHistory.removeLast()
        }
        saveHistory()
    }

    public func clearHistory() {
        locationHistory.removeAll()
        saveHistory()
    }

    // MARK: - 文字 / GPX 匯入與匯出
    public func importRouteFromPastedText(name: String, text: String, tag: String = "") -> (success: Bool, count: Int) {
        let parsedNodes = parsePlainText(content: text)
        guard !parsedNodes.isEmpty else { return (false, 0) }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? "匯入路線 (\(parsedNodes.count)點)" : trimmedName
        saveRoute(name: finalName, nodes: parsedNodes, tag: tag)
        return (true, parsedNodes.count)
    }

    public func importRouteFromFile(url: URL, tag: String = "") -> (success: Bool, name: String, count: Int, error: String?) {
        let isSecured = url.startAccessingSecurityScopedResource()
        defer { if isSecured { url.stopAccessingSecurityScopedResource() } }

        guard let content = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .ascii)) else {
            return (false, "", 0, "無法讀取檔案內容")
        }

        let ext = url.pathExtension.lowercased()
        let fileName = url.deletingPathExtension().lastPathComponent

        if ext == "gpx" {
            let parsedRoutes = parseGPXMulti(content: content, fallbackName: fileName)
            guard !parsedRoutes.isEmpty else {
                return (false, fileName, 0, "GPX 檔案內未包含有效航點 (<rtept>, <trkpt>, <wpt>)")
            }

            var totalNodes = 0
            for r in parsedRoutes {
                saveRoute(name: r.name, nodes: r.nodes, tag: tag, skipPersist: true)
                totalNodes += r.nodes.count
            }
            saveRoutes()

            let displayName = parsedRoutes.count > 1 ? "\(fileName) (共 \(parsedRoutes.count) 條路線)" : (parsedRoutes.first?.name ?? fileName)
            return (true, displayName, totalNodes, nil)
        } else {
            let nodes = parsePlainText(content: content)
            guard !nodes.isEmpty else {
                return (false, fileName, 0, "檔案內未包含有效座標")
            }
            saveRoute(name: fileName, nodes: nodes, tag: tag)
            return (true, fileName, nodes.count, nil)
        }
    }

    public func importRoutesFromFiles(urls: [URL], tag: String = "") -> (successCount: Int, failedCount: Int, importedNames: [String]) {
        var successCount = 0
        var failedCount = 0
        var importedNames: [String] = []

        for url in urls {
            let isSecured = url.startAccessingSecurityScopedResource()
            defer { if isSecured { url.stopAccessingSecurityScopedResource() } }

            guard let content = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .ascii)) else {
                failedCount += 1
                continue
            }

            let ext = url.pathExtension.lowercased()
            let fileName = url.deletingPathExtension().lastPathComponent

            if ext == "gpx" {
                let parsedRoutes = parseGPXMulti(content: content, fallbackName: fileName)
                if !parsedRoutes.isEmpty {
                    for r in parsedRoutes {
                        saveRoute(name: r.name, nodes: r.nodes, tag: tag, skipPersist: true)
                        successCount += 1
                        importedNames.append(r.name)
                    }
                } else {
                    failedCount += 1
                }
            } else {
                let nodes = parsePlainText(content: content)
                if !nodes.isEmpty {
                    saveRoute(name: fileName, nodes: nodes, tag: tag, skipPersist: true)
                    successCount += 1
                    importedNames.append(fileName)
                } else {
                    failedCount += 1
                }
            }
        }
        if successCount > 0 {
            saveRoutes()
        }
        return (successCount, failedCount, importedNames)
    }

    public func exportRouteToGPX(route: SavedRoute) -> URL? {
        let xml = RouteShareManager.generateGpx(points: route.nodes, format: .joystick, routeName: route.name)
        let safeName = RouteShareManager.sanitizeFilename(route.name)
        let fileName = "\(safeName.isEmpty ? "route" : safeName).gpx"
        let tempUrl = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

        do {
            try xml.write(to: tempUrl, atomically: true, encoding: .utf8)
            return tempUrl
        } catch {
            return nil
        }
    }

    public func exportFullBackup() -> URL? {
        var bMap: [String: String] = [:]
        for loc in savedLocations {
            bMap[loc.name] = "\(loc.latitude),\(loc.longitude)"
        }

        let payload = DatabaseBackupPayload(
            savedLocations: savedLocations,
            savedRoutes: savedRoutes,
            locationHistory: locationHistory,
            bookmarks: bMap
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload) else { return nil }

        let dateStr = Self.backupFileDateFormatter.string(from: Date())
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("AutoFarm_Backup_\(dateStr).json")

        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    public func restoreFullBackup(from url: URL, merge: Bool = true) -> (success: Bool, message: String) {
        let isSecured = url.startAccessingSecurityScopedResource()
        defer { if isSecured { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else {
            return (false, "無法讀取備份檔案")
        }

        var resolvedLocations: [SavedLocation] = []
        var resolvedRoutes: [SavedRoute] = []
        var resolvedHistory: [LocationHistoryItem] = []

        if data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B {
            guard let entries = ZipArchive.extractEntries(from: data) else {
                return (false, "ZIP 備份檔案格式無效或已損壞")
            }

            if let bmData = entries.first(where: { URL(fileURLWithPath: $0.key).lastPathComponent == "bookmarks_backup.json" })?.value,
               let bmMap = try? JSONSerialization.jsonObject(with: bmData) as? [String: Any] {
                for (name, rawVal) in bmMap {
                    if let coords = parseLatLngPairString("\(rawVal)") {
                        resolvedLocations.append(SavedLocation(name: name, latitude: coords.lat, longitude: coords.lng))
                    }
                }
            }

            var importedRouteBaseNames = Set<String>()
            let skippedNames: Set<String> = ["bookmarks_backup.json", "settings_backup.json", "pin_sort_backup.json", "global_vars_backup.json"]
            let sortedKeys = entries.keys.sorted()

            for entryName in sortedKeys where !entryName.hasPrefix("templates/") {
                let fileName = URL(fileURLWithPath: entryName).lastPathComponent
                if skippedNames.contains(fileName) || fileName.hasPrefix("global_vars_") { continue }
                guard fileName.lowercased().hasSuffix(".route.json"), let entryData = entries[entryName] else { continue }

                let baseName = String(fileName.dropLast(".route.json".count))
                if let nodes = try? JSONDecoder().decode([RouteNode].self, from: entryData) {
                    let validNodes = nodes.filter { $0.isValidCoordinate }
                    if !validNodes.isEmpty {
                        resolvedRoutes.append(SavedRoute(name: baseName, nodes: validNodes))
                        importedRouteBaseNames.insert(baseName)
                    }
                }
            }

            for entryName in sortedKeys where !entryName.hasPrefix("templates/") {
                let fileName = URL(fileURLWithPath: entryName).lastPathComponent
                guard fileName.lowercased().hasSuffix(".gpx"), let entryData = entries[entryName],
                      let gpxText = String(data: entryData, encoding: .utf8) ?? String(data: entryData, encoding: .ascii) else { continue }

                let baseName = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
                if importedRouteBaseNames.contains(baseName) { continue }
                for r in parseGPXMulti(content: gpxText, fallbackName: baseName) where !r.nodes.isEmpty {
                    resolvedRoutes.append(SavedRoute(name: r.name, nodes: r.nodes))
                }
            }

            if resolvedLocations.isEmpty && resolvedRoutes.isEmpty {
                return (false, "ZIP 備份內未找到可匯入的座標或路線")
            }
        } else if let payload = try? JSONDecoder().decode(DatabaseBackupPayload.self, from: data) {
            resolvedLocations = payload.savedLocations
            resolvedRoutes = payload.savedRoutes
            resolvedHistory = payload.locationHistory
            if resolvedLocations.isEmpty, let bms = payload.bookmarks {
                for (name, coordStr) in bms {
                    if let coords = parseLatLngPairString(coordStr) {
                        resolvedLocations.append(SavedLocation(name: name, latitude: coords.lat, longitude: coords.lng))
                    }
                }
            }
        } else if let androidBookmarks = try? JSONDecoder().decode([String: String].self, from: data) {
            for (name, coordStr) in androidBookmarks {
                if let coords = parseLatLngPairString(coordStr) {
                    resolvedLocations.append(SavedLocation(name: name, latitude: coords.lat, longitude: coords.lng))
                }
            }
        } else if let locList = try? JSONDecoder().decode([SavedLocation].self, from: data) {
            resolvedLocations = locList
        } else if let routeList = try? JSONDecoder().decode([SavedRoute].self, from: data) {
            resolvedRoutes = routeList
        } else if url.pathExtension.lowercased() == "gpx",
                  let gpxText = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) {
            let fallback = url.deletingPathExtension().lastPathComponent
            resolvedRoutes = parseGPXMulti(content: gpxText, fallbackName: fallback)
                .filter { !$0.nodes.isEmpty }
                .map { SavedRoute(name: $0.name, nodes: $0.nodes) }
            if resolvedRoutes.isEmpty {
                return (false, "GPX 檔案內未包含有效路線點位")
            }
        } else {
            return (false, "備份檔案格式無效或已損壞")
        }

        if merge {
            for loc in resolvedLocations {
                if !savedLocations.contains(where: { $0.id == loc.id || ($0.name == loc.name && abs($0.latitude - loc.latitude) < 0.0001) }) {
                    savedLocations.append(loc)
                }
            }
            for r in resolvedRoutes where !r.nodes.isEmpty {
                if !savedRoutes.contains(where: { $0.id == r.id || $0.name == r.name }) {
                    savedRoutes.append(r)
                }
            }
            for h in resolvedHistory {
                if !locationHistory.contains(where: { $0.id == h.id }) {
                    locationHistory.append(h)
                }
            }
        } else {
            self.savedLocations = resolvedLocations
            self.savedRoutes = resolvedRoutes.filter { !$0.nodes.isEmpty }
            self.locationHistory = resolvedHistory
        }

        saveLocations()
        saveRoutes()
        saveHistory()

        return (true, "成功匯入 \(resolvedLocations.count) 個座標、\(resolvedRoutes.count) 條路線！")
    }

    private func parseLatLngPairString(_ raw: String) -> (lat: Double, lng: Double)? {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count >= 2, let v1 = Double(parts[0]), let v2 = Double(parts[1]) else { return nil }
        return EngineMath.validateAndNormalizeCoordinates(first: v1, second: v2)
    }

    // MARK: - 內部解析工具
    private func parsePlainText(content: String) -> [RouteNode] {
        var results: [RouteNode] = []
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
            if let (lat, lng) = extractLatLng(from: line) {
                results.append(RouteNode(lat: lat, lng: lng, label: "點位 \(results.count + 1)"))
            }
        }
        return results
    }

    private func extractLatLng(from line: String) -> (Double, Double)? {
        let clean = line.replacingOccurrences(of: "\t", with: ",")
            .replacingOccurrences(of: ";", with: ",")
            .replacingOccurrences(of: " ", with: ",")

        let parts = clean.split(separator: ",").filter { !$0.isEmpty }
        if parts.count >= 2, let lat = Double(parts[0]), let lng = Double(parts[1]) {
            return EngineMath.validateAndNormalizeCoordinates(first: lat, second: lng)
        }
        return EngineMath.extractFirstCoordinatePair(from: line)
    }

    public struct ParsedGPXRoute {
        public var name: String
        public let nodes: [RouteNode]

        public init(name: String, nodes: [RouteNode]) {
            self.name = name
            self.nodes = nodes
        }
    }

    public func parseGPXMulti(content: String, fallbackName: String) -> [ParsedGPXRoute] {
        let sanitized: String
        if let commentRegex = Self.gpxCommentRegex {
            let ns = content as NSString
            sanitized = commentRegex.stringByReplacingMatches(in: content, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        } else {
            sanitized = content
        }

        var routes: [ParsedGPXRoute] = []

        if let matches = Self.rteRegex?.matches(in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized)), !matches.isEmpty {
            for match in matches {
                guard let range = Range(match.range(at: 1), in: sanitized) else { continue }
                let block = String(sanitized[range])
                let name = extractName(from: block) ?? "路線 \(routes.count + 1)"
                let nodes = extractNodesFromGPXBlock(block: block, tagNames: ["rtept", "trkpt", "wpt"])
                if !nodes.isEmpty {
                    routes.append(ParsedGPXRoute(name: name, nodes: nodes))
                }
            }
        }

        if routes.isEmpty {
            if let matches = Self.trkRegex?.matches(in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized)), !matches.isEmpty {
                for match in matches {
                    guard let range = Range(match.range(at: 1), in: sanitized) else { continue }
                    let block = String(sanitized[range])
                    let name = extractName(from: block) ?? "軌跡 \(routes.count + 1)"
                    let nodes = extractNodesFromGPXBlock(block: block, tagNames: ["trkpt", "rtept", "wpt"])
                    if !nodes.isEmpty {
                        routes.append(ParsedGPXRoute(name: name, nodes: nodes))
                    }
                }
            }
        }

        if routes.isEmpty {
            let nodes = extractNodesFromGPXBlock(block: sanitized, tagNames: ["rtept", "trkpt", "wpt"])
            if !nodes.isEmpty {
                let name = extractName(from: sanitized) ?? fallbackName
                routes.append(ParsedGPXRoute(name: name, nodes: nodes))
            }
        }

        if routes.count == 1 {
            routes[0].name = fallbackName
        }

        return routes
    }

    private func extractName(from block: String) -> String? {
        guard let nameRegex = Self.nameRegex,
              let match = nameRegex.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)),
              let range = Range(match.range(at: 1), in: block) else { return nil }
        let raw = String(block[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    private func extractNodesFromGPXBlock(block: String, tagNames: [String]) -> [RouteNode] {
        var nodes: [RouteNode] = []
        let pattern = "<(?:" + tagNames.joined(separator: "|") + ")\\b([^>]*)>"
        guard let tagRegex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }

        let matches = tagRegex.matches(in: block, range: NSRange(block.startIndex..., in: block))
        for match in matches {
            guard let attrRange = Range(match.range(at: 1), in: block) else { continue }
            let attrs = String(block[attrRange])
            guard let latMatch = Self.latRegex?.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)),
                  let lonMatch = Self.lonRegex?.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)),
                  let rLat = Range(latMatch.range(at: 1), in: attrs),
                  let rLon = Range(lonMatch.range(at: 1), in: attrs),
                  let lat = Double(attrs[rLat]),
                  let lon = Double(attrs[rLon]),
                  let valid = EngineMath.validateAndNormalizeCoordinates(first: lat, second: lon) else {
                continue
            }

            nodes.append(RouteNode(lat: valid.lat, lng: valid.lng, label: "點位 \(nodes.count + 1)"))
        }
        return nodes
    }

    // MARK: - 本地持久化 (檔案主儲存＋非同步背景寫入＋安全遷移舊 UserDefaults)
    private func saveLocations() {
        persistSnapshot(savedLocations, fileName: "locations_backup.json", removeLegacyKey: legacyLocationsKey)
    }

    private func saveRoutes() {
        persistSnapshot(savedRoutes, fileName: "routes_backup.json", removeLegacyKey: legacyRoutesKey)
    }

    private func saveHistory() {
        persistSnapshot(locationHistory, fileName: "history_backup.json", removeLegacyKey: legacyHistoryV2Key)
    }

    private func persistSnapshot<T: Encodable>(_ value: T, fileName: String, removeLegacyKey: String) {
        let backupURL = getBackupDirectory()?.appendingPathComponent(fileName)
        ioQueue.async {
            if let data = try? JSONEncoder().encode(value), let backupURL {
                try? data.write(to: backupURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                UserDefaults.standard.removeObject(forKey: removeLegacyKey)
            }
        }
    }

    private func loadData() {
        self.savedLocations = loadAndMigrate([SavedLocation].self, fileName: "locations_backup.json", legacyKey: legacyLocationsKey) ?? []
        self.savedRoutes = loadAndMigrate([SavedRoute].self, fileName: "routes_backup.json", legacyKey: legacyRoutesKey) ?? []

        if let hist = loadAndMigrate([LocationHistoryItem].self, fileName: "history_backup.json", legacyKey: legacyHistoryV2Key) {
            self.locationHistory = hist
        } else if let legacyData = UserDefaults.standard.data(forKey: legacyHistoryV1Key),
                  let legacyList = try? JSONDecoder().decode([SavedLocation].self, from: legacyData) {
            self.locationHistory = legacyList.map {
                LocationHistoryItem(type: .teleport, title: $0.name, latitude: $0.latitude, longitude: $0.longitude, timestamp: $0.createdAt)
            }
            saveHistory()
            UserDefaults.standard.removeObject(forKey: legacyHistoryV1Key)
        }

        let hasInitialized = UserDefaults.standard.bool(forKey: hasEverInitializedKey)
        if !hasInitialized {
            if savedLocations.isEmpty { initDefaultLocations() }
            if savedRoutes.isEmpty { initDefaultRoutes() }
            UserDefaults.standard.set(true, forKey: hasEverInitializedKey)
        }
    }

    private func loadAndMigrate<T: Decodable>(_ type: T.Type, fileName: String, legacyKey: String) -> T? {
        if let data = readBackupFile(fileName: fileName),
           let decoded = try? JSONDecoder().decode(type, from: data) {
            if UserDefaults.standard.object(forKey: legacyKey) != nil {
                UserDefaults.standard.removeObject(forKey: legacyKey)
            }
            return decoded
        }
        if let legacyData = UserDefaults.standard.data(forKey: legacyKey),
           let decoded = try? JSONDecoder().decode(type, from: legacyData) {
            if let dir = getBackupDirectory() {
                try? legacyData.write(to: dir.appendingPathComponent(fileName), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            UserDefaults.standard.removeObject(forKey: legacyKey)
            return decoded
        }
        return nil
    }

    private func initDefaultLocations() {
        savedLocations = [
            SavedLocation(name: "台北101景觀台", latitude: 25.033964, longitude: 121.564468, isPinned: true, tag: "信義區"),
            SavedLocation(name: "大安森林公園大生態池", latitude: 25.029661, longitude: 121.535492, isPinned: true, tag: "花苞區"),
            SavedLocation(name: "台北車站南門", latitude: 25.047781, longitude: 121.517042, isPinned: false, tag: "補給點")
        ]
        saveLocations()
    }

    private func initDefaultRoutes() {
        let daanPoints = [
            RouteNode(lat: 25.032540, lng: 121.535080, label: "大安1"),
            RouteNode(lat: 25.032120, lng: 121.537220, label: "大安2"),
            RouteNode(lat: 25.028450, lng: 121.537380, label: "大安3"),
            RouteNode(lat: 25.028210, lng: 121.534890, label: "大安4")
        ]
        savedRoutes = [
            SavedRoute(name: "大安森林公園花苞外環", nodes: daanPoints, isPinned: true, tag: "大安區")
        ]
        saveRoutes()
    }

    private func getBackupDirectory() -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = appSupport.appendingPathComponent("DatabaseBackup", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func readBackupFile(fileName: String) -> Data? {
        guard let dir = getBackupDirectory() else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent(fileName))
    }
}
