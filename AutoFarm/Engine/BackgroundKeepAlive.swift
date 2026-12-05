import CoreLocation
import Foundation

public enum KeepAliveAccuracy: Int, Comparable {
    case coarse = 0
    case navigation = 1

    public static func < (lhs: KeepAliveAccuracy, rhs: KeepAliveAccuracy) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public final class BackgroundKeepAlive: NSObject, CLLocationManagerDelegate {
    public static let shared = BackgroundKeepAlive()

    private let manager = CLLocationManager()
    private let lock = NSLock()
    private var leases: [String: KeepAliveAccuracy] = [:]
    private var tickHandlers: [String: () -> Void] = [:]

    public private(set) var lastKnownCoordinate: CLLocationCoordinate2D?
    private var isRunning = false

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
    }

    public func start(
        owner: String = "simulation",
        accuracy: KeepAliveAccuracy = .navigation,
        onLocationTick: (() -> Void)? = nil
    ) {
        lock.lock()
        leases[owner] = accuracy
        if let onLocationTick {
            tickHandlers[owner] = onLocationTick
        }
        let maxAccuracy = leases.values.max() ?? .coarse
        lock.unlock()

        runOnMain {
            self.applyAccuracy(maxAccuracy)
            if !self.isRunning {
                self.isRunning = true
                self.manager.requestAlwaysAuthorization()
                self.manager.startUpdatingLocation()
            }
        }
    }

    public func setAccuracy(_ accuracy: KeepAliveAccuracy, owner: String = "simulation") {
        lock.lock()
        guard leases[owner] != nil else {
            lock.unlock()
            return
        }
        leases[owner] = accuracy
        let maxAccuracy = leases.values.max() ?? .coarse
        lock.unlock()

        runOnMain {
            self.applyAccuracy(maxAccuracy)
        }
    }

    public func stop(owner: String = "simulation") {
        lock.lock()
        leases.removeValue(forKey: owner)
        tickHandlers.removeValue(forKey: owner)
        let remainingMax = leases.values.max()
        lock.unlock()

        runOnMain {
            if let acc = remainingMax {
                self.applyAccuracy(acc)
            } else {
                self.isRunning = false
                self.manager.stopUpdatingLocation()
            }
        }
    }

    private func applyAccuracy(_ accuracy: KeepAliveAccuracy) {
        switch accuracy {
        case .navigation:
            manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            manager.distanceFilter = kCLDistanceFilterNone
            manager.activityType = .automotiveNavigation
        case .coarse:
            manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
            manager.distanceFilter = 500.0
            manager.activityType = .other
        }
    }

    private func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        lastKnownCoordinate = locations.last?.coordinate
        lock.lock()
        let handlers = Array(tickHandlers.values)
        lock.unlock()
        for handler in handlers {
            handler()
        }
    }
}
