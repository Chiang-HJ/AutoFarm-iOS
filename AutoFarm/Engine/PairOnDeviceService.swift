import Foundation
import Combine
import idevice
import UIKit
import UserNotifications

/// Runs idevice's on-device pairable-host flow.
///
/// Advertising uses Network.framework NWListener (Bonjour). Inbound TCP is
/// relayed to the Rust pairable-host on loopback. The 6-digit PIN is created
/// only after that connection + pair-setup handshake.
@MainActor
public final class PairOnDeviceService: ObservableObject {
    public static let shared = PairOnDeviceService()

    public enum Phase: Equatable {
        case idle
        case advertising
        case deviceConnected
        case awaitingPIN(String)
        case succeeded
        case failed(String)
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var pin: String?
    @Published public private(set) var debugPort: UInt16?

    private var worker: Thread?
    private var activeAttemptId: UUID?
    private var targetPairingStore: PairingStore = .shared
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private let advertiser = PairableHostAdvertiser()
    private static let keepAliveOwner = "pairing"

    var isBusy: Bool {
        switch phase {
        case .advertising, .deviceConnected, .awaitingPIN: return true
        default: return false
        }
    }

    func start(pairingStore: PairingStore) {
        guard !isBusy else { return }
        let attemptId = UUID()
        activeAttemptId = attemptId
        targetPairingStore = pairingStore
        phase = .advertising
        pin = nil
        debugPort = nil

        requestNotificationPermission()
        beginKeepAlive()

        try? FileManager.default.createDirectory(
            at: pairingStore.pairingURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let box = PairCallbackBox(owner: self, attemptId: attemptId)

        worker = Thread {
            autoreleasepool {
                Self.runBlockingAccept(box: box)
            }
        }
        worker?.name = "autofarm.pairable-host"
        worker?.qualityOfService = .userInitiated
        worker?.start()
    }

    func acknowledgeFailure() {
        if case .failed = phase {
            teardown()
            activeAttemptId = nil
            phase = .idle
            pin = nil
        }
    }

    func resetToIdle() {
        activeAttemptId = nil
        teardown()
        phase = .idle
        pin = nil
        debugPort = nil
    }

    fileprivate func isCurrentAttempt(_ attemptId: UUID) -> Bool {
        activeAttemptId == attemptId
    }

    fileprivate func handleListening(
        attemptId: UUID,
        port: UInt16,
        serviceIdentifier: String,
        name: String,
        model: String,
        authTag: String,
        ver: String,
        minVer: String
    ) {
        guard activeAttemptId == attemptId else { return }
        debugPort = port
        advertiser.publish(
            port: port,
            serviceIdentifier: serviceIdentifier,
            name: name,
            model: model,
            authTag: authTag,
            ver: ver,
            minVer: minVer
        )
        phase = .advertising
        NSLog("[Locus] listening on %u, Bonjour id=%@", port, serviceIdentifier)
    }

    fileprivate func handleConnected(attemptId: UUID) {
        guard activeAttemptId == attemptId else { return }
        phase = .deviceConnected
        Self.postPlainNotification(
            title: "AutoFarm 已連線",
            body: "已偵測到 iPhone 開發者連線，正在生成驗證碼..."
        )
    }

    fileprivate func handlePIN(_ value: String, attemptId: UUID) {
        guard activeAttemptId == attemptId else { return }
        pin = value
        phase = .awaitingPIN(value)
        Self.postPINNotification(value)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    fileprivate func handleSuccess(pairingData: Data, attemptId: UUID) {
        guard activeAttemptId == attemptId else { return }
        do {
            try targetPairingStore.installPairingData(pairingData)
        } catch {
            handleFailure("已配對成功，但保存憑證失敗: \(error.localizedDescription)", attemptId: attemptId)
            return
        }
        pin = nil
        activeAttemptId = nil
        phase = .succeeded
        teardown()
        Self.postPlainNotification(
            title: "AutoFarm 配對成功",
            body: "免電腦配對已完成，請連線 LocalDevVPN 後開始巡航。"
        )
    }

    fileprivate func handleFailure(_ message: String, attemptId: UUID) {
        guard activeAttemptId == attemptId else { return }
        pin = nil
        activeAttemptId = nil
        phase = .failed(message)
        teardown()
    }

    private func teardown() {
        advertiser.stop()
        endKeepAlive()
    }

    private func beginKeepAlive() {
        BackgroundKeepAlive.shared.start(owner: Self.keepAliveOwner, accuracy: .coarse)
        SilentAudioKeepAlive.shared.start(owner: Self.keepAliveOwner)
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "autofarm.pairable-host") { [weak self] in
            self?.endKeepAlive()
        }
    }

    private func endKeepAlive() {
        BackgroundKeepAlive.shared.stop(owner: Self.keepAliveOwner)
        SilentAudioKeepAlive.shared.stop(owner: Self.keepAliveOwner)
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private static func postPINNotification(_ pin: String) {
        let content = UNMutableNotificationContent()
        content.title = "AutoFarm 配對驗證碼"
        content.body = "請在開發者模式輸入 6 位數碼: \(pin)"
        content.sound = .default
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }
        let request = UNNotificationRequest(identifier: "autofarm.pairing.pin", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private static func postPlainNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "autofarm.pairing.status.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private static func runBlockingAccept(box: PairCallbackBox) {
        let name = "AutoFarm"
        let model = "Mac17,7"
        let attemptId = box.attemptId

        var outFile: OpaquePointer?
        var altIRK = [UInt8](repeating: 0, count: 16)

        let rawContext = Unmanaged.passUnretained(box).toOpaque()
        let err: UnsafeMutablePointer<IdeviceFfiError>? = withExtendedLifetime(box) {
            name.withCString { namePtr in
                model.withCString { modelPtr in
                    pairable_host_accept(
                        namePtr,
                        modelPtr,
                        0,
                        pinDisplayTrampoline,
                        rawContext,
                        listeningTrampoline,
                        rawContext,
                        connectedTrampoline,
                        rawContext,
                        &altIRK,
                        &outFile
                    )
                }
            }
        }

        if let err {
            let message: String
            if let cMessage = err.pointee.message {
                message = String(cString: cMessage)
            } else {
                message = "配對失敗 (\(err.pointee.code))"
            }
            idevice_error_free(err)
            DispatchQueue.main.async { box.owner?.handleFailure(message, attemptId: attemptId) }
            return
        }

        guard let outFile else {
            DispatchQueue.main.async {
                box.owner?.handleFailure("配對已完成，但未返回憑證文件。", attemptId: attemptId)
            }
            return
        }

        defer { rp_pairing_file_free(outFile) }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("autofarm_pair_\(attemptId.uuidString).plist")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let writeError = tempURL.path.withCString { path in
            rp_pairing_file_write(outFile, path)
        }
        if let writeError {
            let message = writeError.pointee.message != nil ? String(cString: writeError.pointee.message) : "寫入配對文件失敗"
            idevice_error_free(writeError)
            DispatchQueue.main.async {
                box.owner?.handleFailure("已配對成功，但寫入憑證失敗: \(message)", attemptId: attemptId)
            }
            return
        }

        guard let data = try? Data(contentsOf: tempURL) else {
            DispatchQueue.main.async {
                box.owner?.handleFailure("已配對成功，但讀取暫存憑證失敗。", attemptId: attemptId)
            }
            return
        }

        DispatchQueue.main.async {
            box.owner?.handleSuccess(pairingData: data, attemptId: attemptId)
        }
    }
}

final class PairCallbackBox: @unchecked Sendable {
    weak var owner: PairOnDeviceService?
    let attemptId: UUID

    init(owner: PairOnDeviceService, attemptId: UUID) {
        self.owner = owner
        self.attemptId = attemptId
    }
}

private func pinDisplayTrampoline(pin: UnsafePointer<CChar>?, context: UnsafeMutableRawPointer?) {
    guard let pin, let context else { return }
    let value = String(cString: pin)
    let box = Unmanaged<PairCallbackBox>.fromOpaque(context).takeUnretainedValue()
    let attemptId = box.attemptId
    DispatchQueue.main.async { box.owner?.handlePIN(value, attemptId: attemptId) }
}

private func listeningTrampoline(
    port: UInt16,
    serviceIdentifier: UnsafePointer<CChar>?,
    name: UnsafePointer<CChar>?,
    model: UnsafePointer<CChar>?,
    authTag: UnsafePointer<CChar>?,
    ver: UnsafePointer<CChar>?,
    minVer: UnsafePointer<CChar>?,
    context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let box = Unmanaged<PairCallbackBox>.fromOpaque(context).takeUnretainedValue()
    let attemptId = box.attemptId
    let values = (
        port,
        serviceIdentifier.map { String(cString: $0) } ?? "",
        name.map { String(cString: $0) } ?? "AutoFarm",
        model.map { String(cString: $0) } ?? "Mac17,7",
        authTag.map { String(cString: $0) } ?? "",
        ver.map { String(cString: $0) } ?? "26",
        minVer.map { String(cString: $0) } ?? "17"
    )
    // NetService / NWListener must be touched on main runloop.
    DispatchQueue.main.async {
        box.owner?.handleListening(
            attemptId: attemptId,
            port: values.0,
            serviceIdentifier: values.1,
            name: values.2,
            model: values.3,
            authTag: values.4,
            ver: values.5,
            minVer: values.6
        )
    }
}

private func connectedTrampoline(context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let box = Unmanaged<PairCallbackBox>.fromOpaque(context).takeUnretainedValue()
    let attemptId = box.attemptId
    DispatchQueue.main.async { box.owner?.handleConnected(attemptId: attemptId) }
}
