import Foundation
import Combine
import UniformTypeIdentifiers
import UIKit
import idevice

public extension Notification.Name {
    static let pairingDidUpdate = Notification.Name("AutoFarm_PairingDidUpdate")
}

public final class PairingStore: ObservableObject {
    public static let shared = PairingStore()

    @Published public private(set) var hasPairingFile = false
    @Published public var lastError: String?

    public static let fileName = "rp_pairing_file.plist"
    public static let supportedTypes: [UTType] = {
        var types: [UTType] = [
            .item,
            .data,
            .propertyList,
            .xml,
        ]
        for ext in ["plist", "mobiledevicepairing", "mobiledevicepair"] {
            if let t = UTType(filenameExtension: ext) {
                types.append(t)
            }
        }
        if let locusType = UTType("com.chrismack.locus.rppairing") {
            types.append(locusType)
        }
        if let custom = UTType("com.autofarm.rppairing") {
            types.append(custom)
        }
        return types
    }()

    public static var directoryURL: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pairing", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public var pairingURL: URL {
        Self.directoryURL.appendingPathComponent(Self.fileName)
    }

    public var pairingPath: String { pairingURL.path }

    public init() {
        refresh()
        if !hasPairingFile {
            // 自動偵測並載入預先打包在 App Bundle 內的專屬憑證
            if let bundleURL = Bundle.main.url(forResource: "rp_pairing_file", withExtension: "plist") ??
                               Bundle.main.url(forResource: "pairingFile", withExtension: "plist") ??
                               Bundle.main.url(forResource: "rp_pairing_file", withExtension: "mobiledevicepairing") {
                if let data = try? Data(contentsOf: bundleURL) {
                    try? installPairingData(data)
                }
            }
            refresh()
        }
    }

    public func refresh() {
        let valid = Self.validatePairingFile(at: pairingURL.path)
        updateStateOnMain(hasFile: valid, error: nil)
    }

    /// 以底層 idevice FFI 實質解析檔案是否為有效的 RPPairing 憑證
    public static func validatePairingFile(at path: String) -> Bool {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return false }
        var handle: OpaquePointer?
        if let err = path.withCString({ rp_pairing_file_read($0, &handle) }) {
            idevice_error_free(err)
            return false
        }
        guard let handle else { return false }
        rp_pairing_file_free(handle)
        return true
    }

    @discardableResult
    public func generateNewRemotePairing() -> URL? {
        var handle: OpaquePointer?
        if let err = "AutoFarm".withCString({ rp_pairing_file_generate($0, &handle) }) {
            let msg = err.pointee.message != nil ? String(cString: err.pointee.message) : "未知錯誤"
            idevice_error_free(err)
            updateStateOnMain(hasFile: hasPairingFile, error: msg)
            return nil
        }
        guard let handle else { return nil }
        defer { rp_pairing_file_free(handle) }

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("autofarm_gen_\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        if let writeErr = tempURL.path.withCString({ rp_pairing_file_write(handle, $0) }) {
            let msg = writeErr.pointee.message != nil ? String(cString: writeErr.pointee.message) : "寫入失敗"
            idevice_error_free(writeErr)
            updateStateOnMain(hasFile: hasPairingFile, error: msg)
            return nil
        }
        guard let data = try? Data(contentsOf: tempURL) else { return nil }
        do {
            try installPairingData(data)
            return pairingURL
        } catch {
            updateStateOnMain(hasFile: hasPairingFile, error: error.localizedDescription)
            return nil
        }
    }

    public static func availablePairings() -> [URL] {
        let dir = directoryURL
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return files.filter { $0.pathExtension == "plist" || $0.pathExtension == "mobiledevicepairing" || $0.lastPathComponent == fileName }
    }

    public func importPairing(from sourceURL: URL) throws {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: sourceURL)
        try installPairingData(data)
    }

    public func importPairingFromClipboard() throws {
        let board = UIPasteboard.general

        if let url = board.url ?? board.urls?.first {
            if url.isFileURL {
                try importPairing(from: url)
                return
            }
        }

        let candidates: [Data?] = [
            board.data(forPasteboardType: "com.apple.property-list"),
            board.data(forPasteboardType: UTType.propertyList.identifier),
            board.data(forPasteboardType: UTType.xml.identifier),
            board.data(forPasteboardType: UTType.data.identifier),
            board.string?.data(using: .utf8),
        ]

        guard let data = candidates.compactMap({ $0 }).first(where: { !$0.isEmpty }) else {
            throw PairingImportError.emptyClipboard
        }
        try installPairingData(data)
    }

    public func removePairing() throws {
        if FileManager.default.fileExists(atPath: pairingURL.path) {
            try FileManager.default.removeItem(at: pairingURL)
        }
        updateStateOnMain(hasFile: false, error: nil)
    }

    public func installPairingData(_ data: Data) throws {
        guard !data.isEmpty else {
            throw PairingImportError.emptyClipboard
        }

        // 以底層 rp_pairing_file_from_bytes 嚴格驗簽，拒絕 Lockdown 舊格式、截斷 XML 或無效資料
        var handle: OpaquePointer?
        let parseErr: UnsafeMutablePointer<IdeviceFfiError>? = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return rp_pairing_file_from_bytes(base, UInt(data.count), &handle)
        }
        if let parseErr {
            let detail = parseErr.pointee.message != nil ? String(cString: parseErr.pointee.message) : "代碼 \(parseErr.pointee.code)"
            idevice_error_free(parseErr)
            if let handle { rp_pairing_file_free(handle) }

            let hint: String
            if let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               obj["HostCertificate"] != nil || obj["DeviceCertificate"] != nil || obj["SystemBUID"] != nil {
                hint = "偵測到傳統 Lockdown 配對檔；請在電腦 idevice_pair 改選「Remote Pairing」模式重新產生並匯入。(\(detail))"
            } else {
                hint = "底層 RPPairing 格式驗證失敗：\(detail)"
            }
            updateStateOnMain(hasFile: Self.validatePairingFile(at: pairingURL.path), error: hint)
            throw PairingImportError.invalidPairingFormat(hint)
        }
        guard let validHandle = handle else {
            throw PairingImportError.invalidContents
        }
        rp_pairing_file_free(validHandle)

        let dir = Self.directoryURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: pairingURL.path) {
            try FileManager.default.removeItem(at: pairingURL)
        }
        try data.write(to: pairingURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pairingURL.path)

        updateStateOnMain(hasFile: true, error: nil)
        NotificationCenter.default.post(name: .pairingDidUpdate, object: pairingURL)
    }

    private func updateStateOnMain(hasFile: Bool, error: String?) {
        let apply = {
            self.hasPairingFile = hasFile
            self.lastError = error
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.sync(execute: apply)
        }
    }
}

public enum PairingImportError: LocalizedError {
    case emptyClipboard
    case invalidContents
    case invalidPairingFormat(String)

    public var errorDescription: String? {
        switch self {
        case .emptyClipboard:
            return "剪貼簿為空。請複製 RPPairing plist 內容後再試一次。"
        case .invalidContents:
            return "非有效的 RPPairing plist 憑證檔案。"
        case .invalidPairingFormat(let detail):
            return detail
        }
    }
}
