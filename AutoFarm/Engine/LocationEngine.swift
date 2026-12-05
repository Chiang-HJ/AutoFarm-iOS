import Foundation
import idevice

struct LocationPushOutcome {
    let resolvedDeviceIP: String
}

enum LocationEngineError: LocalizedError {
    case invalidIP
    case pairingRead(String)
    case tunnelCreate(String)
    case remoteServer(String)
    case simulationCreate(String)
    case locationSet(String)
    case locationClear(String)
    case cancelled
    case notActive

    var errorDescription: String? {
        switch self {
        case .invalidIP:
            return "Tunnel IP 無效 (預設為 10.7.1.1 或 10.7.0.1)"
        case .pairingRead(let detail):
            return detail.isEmpty ? "找不到有效的 RPPairing 憑證檔案（請先在設定中點擊「剪貼簿貼上憑證」或「匯入配對檔案」）" : detail
        case .tunnelCreate(let detail):
            return "無法建立通道 (請確認 LocalDevVPN 已連線)：\(detail)"
        case .remoteServer(let detail):
            return "通道已連線但 RemoteXPC 握手失敗：\(detail)"
        case .simulationCreate(let detail):
            return "無法啟動模擬服務 (請確認 iPhone 開發者模式已開啟)：\(detail)"
        case .locationSet(let detail):
            return "寫入虛擬座標失敗：\(detail)"
        case .locationClear(let detail):
            return detail.isEmpty ? "清除虛擬定位失敗" : "清除虛擬定位失敗：\(detail)"
        case .cancelled:
            return "定位操作已中止"
        case .notActive:
            return "無作用中的定位模擬"
        }
    }
}

/// Thin Swift wrapper around idevice's DVT location simulation (injects into locationd).
/// Uses a coalesced latest-wins single-slot mailbox plus a monotonic generation counter
/// so stalled tunnel calls never pile up or resurrect spoofing after `clearAsync`.
enum LocationEngine {
    private static let queue = DispatchQueue(label: "com.chrismack.locus.location", qos: .userInitiated)
    private static let stateLock = NSLock()

    // Protected by `queue`
    private static var adapter: OpaquePointer?
    private static var handshake: OpaquePointer?
    private static var remoteServer: OpaquePointer?
    private static var locationSimulation: OpaquePointer?
    private static var activeConnectedIP: String = ""

    // Protected by `stateLock`
    private struct PendingMoveRequest {
        let latitude: Double
        let longitude: Double
        let pairingPath: String
        let deviceIP: String
        let generation: UInt64
        let completion: ((Result<LocationPushOutcome, LocationEngineError>) -> Void)?
    }

    private static var currentGeneration: UInt64 = 1
    private static var pendingMove: PendingMoveRequest?
    private static var isDrainScheduled: Bool = false

    static var isSessionActive: Bool {
        queue.sync { locationSimulation != nil }
    }

    static var generation: UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentGeneration
    }

    /// 供高頻巡航／錨定心跳呼叫：單槽最新值合併，絕不累積過期封包。
    static func submitMovePush(
        latitude: Double,
        longitude: Double,
        pairingPath: String,
        deviceIP: String,
        generation expectedGeneration: UInt64? = nil,
        completion: ((Result<LocationPushOutcome, LocationEngineError>) -> Void)? = nil
    ) {
        stateLock.lock()
        let activeGen = currentGeneration
        if let expected = expectedGeneration, expected != activeGen {
            stateLock.unlock()
            completion?(.failure(.cancelled))
            return
        }
        pendingMove = PendingMoveRequest(
            latitude: latitude,
            longitude: longitude,
            pairingPath: pairingPath,
            deviceIP: deviceIP,
            generation: activeGen,
            completion: completion
        )
        let shouldSchedule = !isDrainScheduled
        if shouldSchedule {
            isDrainScheduled = true
        }
        stateLock.unlock()

        if shouldSchedule {
            queue.async {
                drainPendingMoves()
            }
        }
    }

    /// 供明確握手測試或啟動路線預檢呼叫，等待實際結果（仍檢查 generation 防止停止後復活）。
    static func setAndVerify(
        latitude: Double,
        longitude: Double,
        pairingPath: String,
        deviceIP: String,
        completion: @escaping (Result<LocationPushOutcome, LocationEngineError>) -> Void
    ) {
        stateLock.lock()
        pendingMove = nil
        let targetGen = currentGeneration
        stateLock.unlock()

        queue.async {
            stateLock.lock()
            let stillValid = (targetGen == currentGeneration)
            stateLock.unlock()
            guard stillValid else {
                completion(.failure(.cancelled))
                return
            }
            let result = setLocked(latitude: latitude, longitude: longitude, pairingPath: pairingPath, deviceIP: deviceIP)
            stateLock.lock()
            let postValid = (targetGen == currentGeneration)
            stateLock.unlock()
            if !postValid {
                cleanup()
                completion(.failure(.cancelled))
                return
            }
            completion(result)
        }
    }

    /// 非同步重置與清除 DVT 定位（絕不阻塞主執行緒，並透過 generation 遞增捨棄排隊中舊座標）。
    static func clearAsync(
        pairingPath: String = "",
        deviceIP: String = "",
        completion: ((Result<Void, LocationEngineError>) -> Void)? = nil
    ) {
        stateLock.lock()
        currentGeneration &+= 1
        pendingMove = nil
        stateLock.unlock()

        queue.async {
            let result = clearLocked(pairingPath: pairingPath, deviceIP: deviceIP)
            completion?(result)
        }
    }

    private static func drainPendingMoves() {
        while true {
            stateLock.lock()
            guard let req = pendingMove else {
                isDrainScheduled = false
                stateLock.unlock()
                return
            }
            pendingMove = nil
            let latestGen = currentGeneration
            stateLock.unlock()

            guard req.generation == latestGen else {
                req.completion?(.failure(.cancelled))
                continue
            }

            let result = setLocked(
                latitude: req.latitude,
                longitude: req.longitude,
                pairingPath: req.pairingPath,
                deviceIP: req.deviceIP
            )

            stateLock.lock()
            let stillValid = (req.generation == currentGeneration)
            stateLock.unlock()

            if !stillValid {
                cleanup()
                req.completion?(.failure(.cancelled))
            } else {
                req.completion?(result)
            }
        }
    }

    private static func cleanup() {
        if let locationSimulation {
            location_simulation_free(locationSimulation)
            self.locationSimulation = nil
        }
        if let remoteServer {
            remote_server_free(remoteServer)
            self.remoteServer = nil
        }
        if let handshake {
            rsd_handshake_free(handshake)
            self.handshake = nil
        }
        if let adapter {
            adapter_free(adapter)
            self.adapter = nil
        }
        activeConnectedIP = ""
    }

    private static func extractError(_ err: UnsafeMutablePointer<IdeviceFfiError>?) -> String {
        guard let err else { return "未知錯誤" }
        let code = err.pointee.code
        let subCode = err.pointee.sub_code
        let msg = err.pointee.message != nil ? String(cString: err.pointee.message) : "無詳細訊息"
        return "代碼(\(code), \(subCode)): \(msg)"
    }

    private static func openDvtSessionLocked(
        pairingPath: String,
        deviceIP: String
    ) -> Result<(server: OpaquePointer, resolvedIP: String, pairingHandle: OpaquePointer), LocationEngineError> {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(49152).bigEndian
        guard deviceIP.withCString({ inet_pton(AF_INET, $0, &address.sin_addr) }) == 1 else {
            return .failure(.invalidIP)
        }

        guard !pairingPath.isEmpty, FileManager.default.fileExists(atPath: pairingPath) else {
            return .failure(.pairingRead("找不到 RPPairing 憑證檔案（請先在設定中點擊「剪貼簿貼上憑證」或「匯入配對檔案」）"))
        }

        var pairingHandle: OpaquePointer?
        if let pairingError = pairingPath.withCString({ rp_pairing_file_read($0, &pairingHandle) }) {
            let detail = extractError(pairingError)
            idevice_error_free(pairingError)
            return .failure(.pairingRead("RPPairing 憑證解析失敗 (\(detail))，請重新匯入正確的 Remote Pairing (.plist) 檔案"))
        }
        guard let validPairing = pairingHandle else {
            return .failure(.pairingRead("RPPairing 憑證無法載入，請重新匯入"))
        }

        var resolvedIP = deviceIP
        var tempAdapter: OpaquePointer?
        var tempHandshake: OpaquePointer?

        var providerError = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                tunnel_create_rppairing(
                    $0,
                    socklen_t(MemoryLayout<sockaddr_in>.stride),
                    "AutoFarm",
                    validPairing,
                    nil,
                    nil,
                    &tempAdapter,
                    &tempHandshake
                )
            }
        }

        var failureIPNote = deviceIP
        if providerError != nil {
            let altIP = (deviceIP == "10.7.1.1") ? "10.7.0.1" : (deviceIP == "10.7.0.1" ? "10.7.1.1" : "")
            if !altIP.isEmpty {
                var altAddress = sockaddr_in()
                altAddress.sin_family = sa_family_t(AF_INET)
                altAddress.sin_port = in_port_t(49152).bigEndian
                if altIP.withCString({ inet_pton(AF_INET, $0, &altAddress.sin_addr) }) == 1 {
                    idevice_error_free(providerError)
                    if let h = tempHandshake { rsd_handshake_free(h); tempHandshake = nil }
                    if let a = tempAdapter { adapter_free(a); tempAdapter = nil }

                    let retryError = withUnsafePointer(to: &altAddress) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            tunnel_create_rppairing(
                                $0,
                                socklen_t(MemoryLayout<sockaddr_in>.stride),
                                "AutoFarm",
                                validPairing,
                                nil,
                                nil,
                                &tempAdapter,
                                &tempHandshake
                            )
                        }
                    }
                    if retryError == nil {
                        resolvedIP = altIP
                        providerError = nil
                    } else {
                        failureIPNote = "\(deviceIP) & \(altIP)"
                        providerError = retryError
                    }
                }
            }
        }

        if let providerError {
            let detail = extractError(providerError)
            idevice_error_free(providerError)
            if let h = tempHandshake { rsd_handshake_free(h) }
            if let a = tempAdapter { adapter_free(a) }
            rp_pairing_file_free(validPairing)
            return .failure(.tunnelCreate("\(failureIPNote): \(detail)"))
        }

        guard let rawAdapter = tempAdapter, let rawHandshake = tempHandshake else {
            if let h = tempHandshake { rsd_handshake_free(h) }
            if let a = tempAdapter { adapter_free(a) }
            rp_pairing_file_free(validPairing)
            return .failure(.tunnelCreate("\(resolvedIP): 無法取得 Tunnel Adapter"))
        }

        // remote_server_connect_rsd 無條件接管 rawAdapter 與 rawHandshake 生命週期，不可再次手動釋放
        var tempServer: OpaquePointer?
        if let remoteServerError = remote_server_connect_rsd(rawAdapter, rawHandshake, &tempServer) {
            let detail = extractError(remoteServerError)
            idevice_error_free(remoteServerError)
            rp_pairing_file_free(validPairing)
            return .failure(.remoteServer(detail))
        }

        guard let validServer = tempServer else {
            rp_pairing_file_free(validPairing)
            return .failure(.remoteServer("RemoteServer 回傳空句柄"))
        }

        return .success((validServer, resolvedIP, validPairing))
    }

    private static func setLocked(
        latitude: Double,
        longitude: Double,
        pairingPath: String,
        deviceIP: String
    ) -> Result<LocationPushOutcome, LocationEngineError> {
        if let locationSimulation {
            if let err = location_simulation_set(locationSimulation, latitude, longitude) {
                idevice_error_free(err)
                cleanup()
            } else {
                let ip = activeConnectedIP.isEmpty ? deviceIP : activeConnectedIP
                return .success(LocationPushOutcome(resolvedDeviceIP: ip))
            }
        }

        let dvtSession: (server: OpaquePointer, resolvedIP: String, pairingHandle: OpaquePointer)
        switch openDvtSessionLocked(pairingPath: pairingPath, deviceIP: deviceIP) {
        case .success(let value):
            dvtSession = value
        case .failure(let err):
            return .failure(err)
        }
        defer { rp_pairing_file_free(dvtSession.pairingHandle) }

        self.remoteServer = dvtSession.server
        self.activeConnectedIP = dvtSession.resolvedIP

        if let writeErr = pairingPath.withCString({ rp_pairing_file_write(dvtSession.pairingHandle, $0) }) {
            idevice_error_free(writeErr)
        }

        if let simError = location_simulation_new(dvtSession.server, &locationSimulation) {
            let detail = extractError(simError)
            idevice_error_free(simError)
            cleanup()
            return .failure(.simulationCreate(detail))
        }

        // LocationSimulationClient borrows RemoteServerHandle; do NOT nil `remoteServer` here.
        // `cleanup()` frees `locationSimulation` first, then `remoteServer`.
        if let setError = location_simulation_set(locationSimulation, latitude, longitude) {
            let detail = extractError(setError)
            idevice_error_free(setError)
            cleanup()
            return .failure(.locationSet(detail))
        }

        return .success(LocationPushOutcome(resolvedDeviceIP: dvtSession.resolvedIP))
    }

    private static func clearLocked(pairingPath: String = "", deviceIP: String = "") -> Result<Void, LocationEngineError> {
        if let sim = locationSimulation {
            let err = location_simulation_clear(sim)
            cleanup()
            if let err {
                let detail = extractError(err)
                idevice_error_free(err)
                return .failure(.locationClear(detail))
            }
            return .success(())
        }

        let actualPairing = !pairingPath.isEmpty ? pairingPath : PairingStore.shared.pairingPath
        let actualIP = !deviceIP.isEmpty ? deviceIP : "10.7.1.1"
        guard !actualPairing.isEmpty, FileManager.default.fileExists(atPath: actualPairing) else {
            return .success(())
        }

        let dvtSession: (server: OpaquePointer, resolvedIP: String, pairingHandle: OpaquePointer)
        switch openDvtSessionLocked(pairingPath: actualPairing, deviceIP: actualIP) {
        case .success(let value):
            dvtSession = value
        case .failure(let err):
            return .failure(.locationClear(err.localizedDescription))
        }
        defer { rp_pairing_file_free(dvtSession.pairingHandle) }

        var tempSim: OpaquePointer?
        if let simError = location_simulation_new(dvtSession.server, &tempSim) {
            let detail = extractError(simError)
            idevice_error_free(simError)
            remote_server_free(dvtSession.server)
            return .failure(.locationClear(detail))
        }

        var clearErrDetail: String? = nil
        if let tempSim {
            if let err = location_simulation_clear(tempSim) {
                clearErrDetail = extractError(err)
                idevice_error_free(err)
            }
            location_simulation_free(tempSim)
        }
        remote_server_free(dvtSession.server)

        if let clearErrDetail {
            return .failure(.locationClear(clearErrDetail))
        }
        return .success(())
    }
}
