import Foundation
import SwiftUI
import UIKit

public final class CertificateCountdownManager: ObservableObject {
    public static let shared = CertificateCountdownManager()

    @Published public var remainingDays: Int = 7
    @Published public var remainingHours: Int = 0
    @Published public var expirationDate: Date? = nil
    @Published public var displayString: String = "計算中..."
    @Published public var statusColor: Color = .green
    @Published public var isNearExpiration: Bool = false
    @Published public var hasEmbeddedProvisionProfile: Bool = false

    private var timer: Timer?

    private init() {
        refresh()
        // 每 15 分鐘定時刷新，並在回到前景時即時重算
        timer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
    }

    @objc private func handleWillEnterForeground() {
        refresh()
    }

    public func refresh() {
        let detected = detectExpirationDate()
        let expDate = detected.date
        self.hasEmbeddedProvisionProfile = detected.hasProfile
        self.expirationDate = expDate

        let now = Date()
        let diffSec = max(0, Int(expDate.timeIntervalSince(now)))
        let days = diffSec / 86400
        let hours = (diffSec % 86400) / 3600

        self.remainingDays = days
        self.remainingHours = hours

        if diffSec <= 0 {
            self.displayString = "簽名已到期 (請刷新)"
            self.statusColor = .red
            self.isNearExpiration = true
        } else if days >= 1 {
            self.displayString = "\(days) 天 \(hours) 小時"
            if days <= 2 {
                self.statusColor = .orange
                self.isNearExpiration = true
            } else {
                self.statusColor = .green
                self.isNearExpiration = false
            }
        } else {
            let minutes = (diffSec % 3600) / 60
            self.displayString = "\(hours) 小時 \(minutes) 分"
            self.statusColor = .red
            self.isNearExpiration = true
        }
    }

    private func detectExpirationDate() -> (date: Date, hasProfile: Bool) {
        // 1. 解析 embedded.mobileprovision 內嵌之標準 XML Plist ExpirationDate
        if let provPath = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
           let data = try? Data(contentsOf: URL(fileURLWithPath: provPath)),
           let plistStartRange = data.range(of: Data("<?xml".utf8)),
           let plistEndRange = data.range(of: Data("</plist>".utf8), options: [], in: plistStartRange.lowerBound..<data.count) {
            let plistData = data.subdata(in: plistStartRange.lowerBound..<plistEndRange.upperBound)
            if let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
               let expDate = plist["ExpirationDate"] as? Date {
                return (expDate, true)
            }
        }

        // 2. 備用方案：以 App Bundle 建立時間 + 7 天推估免費自簽基準
        if let attrs = try? FileManager.default.attributesOfItem(atPath: Bundle.main.bundlePath),
           let createDate = attrs[.creationDate] as? Date {
            return (createDate.addingTimeInterval(7 * 86400), false)
        }

        return (Date().addingTimeInterval(7 * 86400), false)
    }
}
