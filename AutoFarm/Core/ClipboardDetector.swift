import Foundation
import UIKit
import Combine
import CoreLocation

public struct DetectedClipboardItem: Identifiable, Equatable {
    public let id = UUID()
    public let lat: Double
    public let lng: Double
    public let label: String?
    public let rawText: String
    public let timestamp: Date = Date()
}

public final class ClipboardDetector: ObservableObject {
    public static let shared = ClipboardDetector()

    @Published public var activeItem: DetectedClipboardItem? = nil
    @Published public var isDetectionEnabled: Bool = false

    private static let enabledKey = "AutoFarm_ClipboardDetection_OptIn"
    private static let bracketRegex = try? NSRegularExpression(pattern: "[【\\[\\(]([^】\\]\\)]+)[】\\]\\)]")
    private static let queryRegex = try? NSRegularExpression(pattern: "[?&](?:q|query|ll|center|daddr)=([^&#]+)", options: .caseInsensitive)
    private static let atRegex = try? NSRegularExpression(pattern: "@(-?\\d{1,3}\\.\\d+),(-?\\d{1,3}\\.\\d+)")

    private var lastHandledText: String? = nil
    private var lastIgnoredText: String? = nil

    private init() {
        // 預設關閉自動前景剪貼簿偵測，避免 iOS 16+ 每次切換 App 彈出「允許貼上」提示；使用者可在設定手動開啟。
        if let saved = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool {
            self.isDetectionEnabled = saved
        } else {
            self.isDetectionEnabled = false
        }
    }

    public func setEnabled(_ enabled: Bool) {
        self.isDetectionEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if !enabled {
            self.activeItem = nil
        }
    }

    /// 僅在使用者於設定主動開啟自動偵測時，於返回前景檢測剪貼簿座標
    public func checkClipboardOnForeground() {
        guard isDetectionEnabled else { return }
        detectNow(bypassDuplicates: false)
    }

    /// 供使用者手動點擊貼上觸發檢測（不受自動偵測開關限制）
    public func detectNow(bypassDuplicates: Bool = true) {
        guard UIPasteboard.general.hasStrings else { return }
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }

        if !bypassDuplicates && (text == lastHandledText || text == lastIgnoredText) {
            return
        }

        if let item = parseClipboardText(text) {
            DispatchQueue.main.async {
                self.activeItem = item
            }
        }
    }

    public func dismiss() {
        if let current = activeItem {
            lastIgnoredText = current.rawText
        }
        self.activeItem = nil
    }

    public func markHandled() {
        if let current = activeItem {
            lastHandledText = current.rawText
        }
        self.activeItem = nil
    }

    /// 解析剪貼簿內容：支援純數字經緯度、Google Maps 連結、Apple Maps 連結與標籤
    public func parseClipboardText(_ text: String) -> DetectedClipboardItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var candidateLat: Double? = nil
        var candidateLng: Double? = nil
        var candidateLabel: String? = nil

        if let bracketRegex = Self.bracketRegex {
            let ns = trimmed as NSString
            if let match = bracketRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                candidateLabel = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if trimmed.contains("google.com/maps") || trimmed.contains("maps.app.goo.gl") || trimmed.contains("goo.gl/maps") || trimmed.contains("maps.apple.com") {
            if let queryRegex = Self.queryRegex {
                let ns = trimmed as NSString
                if let match = queryRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                    let paramVal = ns.substring(with: match.range(at: 1))
                    if let decoded = paramVal.removingPercentEncoding,
                       let coords = EngineMath.extractFirstCoordinatePair(from: decoded, allowEastAsiaHeuristic: true) {
                        candidateLat = coords.lat
                        candidateLng = coords.lng
                    }
                }
            }

            if candidateLat == nil, let atRegex = Self.atRegex {
                let ns = trimmed as NSString
                if let match = atRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                    let s1 = ns.substring(with: match.range(at: 1))
                    let s2 = ns.substring(with: match.range(at: 2))
                    if let v1 = Double(s1), let v2 = Double(s2),
                       let norm = EngineMath.validateAndNormalizeCoordinates(first: v1, second: v2, allowEastAsiaHeuristic: true) {
                        candidateLat = norm.lat
                        candidateLng = norm.lng
                    }
                }
            }
        }

        if candidateLat == nil || candidateLng == nil {
            if let coords = EngineMath.extractFirstCoordinatePair(from: trimmed, allowEastAsiaHeuristic: true) {
                candidateLat = coords.lat
                candidateLng = coords.lng
            }
        }

        guard let lat = candidateLat, let lng = candidateLng else { return nil }
        let finalLabel = candidateLabel ?? cleanLabelText(trimmed)

        return DetectedClipboardItem(
            lat: lat,
            lng: lng,
            label: finalLabel.isEmpty ? nil : finalLabel,
            rawText: trimmed
        )
    }

    private func cleanLabelText(_ text: String) -> String {
        let firstLine = text.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        var cleaned = firstLine
        let prefixes = ["座標:", "座標：", "位置:", "位置：", "地點:", "地點：", "經緯度:", "經緯度：", "coords:", "location:", "gps:", "http://", "https://"]
        for p in prefixes {
            if let range = cleaned.range(of: p, options: .caseInsensitive) {
                cleaned = String(cleaned[range.upperBound...])
            }
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " ,:：-|、\t"))
        if let idx = cleaned.range(of: " ")?.lowerBound {
            let candidate = String(cleaned[..<idx]).trimmingCharacters(in: .whitespaces)
            if Double(candidate) == nil && !candidate.contains(".") {
                return candidate
            }
        }
        return ""
    }
}
