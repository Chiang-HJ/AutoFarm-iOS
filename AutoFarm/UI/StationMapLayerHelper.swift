import Foundation
import MapKit
import UIKit

// MARK: - 觀測站地圖自定義覆蓋層與圖釘模型 (MainMapView & FlowerStationMapView 共用)
public class StationPolygon: MKPolygon {
    public var point: FlowerStationPoint!
    public var polygonCoordinates: [CLLocationCoordinate2D] = []

    public convenience init(
        coordinates coords: UnsafePointer<CLLocationCoordinate2D>,
        count: Int,
        point: FlowerStationPoint,
        polygonCoordinates: [CLLocationCoordinate2D] = []
    ) {
        self.init(coordinates: coords, count: count)
        self.point = point
        self.polygonCoordinates = polygonCoordinates
    }
}

public class StationCircle: MKCircle {
    public var point: FlowerStationPoint!

    public convenience init(center: CLLocationCoordinate2D, radius: CLLocationDistance, point: FlowerStationPoint) {
        self.init(center: center, radius: radius)
        self.point = point
    }
}

public class StationBadgeAnnotation: NSObject, MKAnnotation {
    public let point: FlowerStationPoint
    public let coordinate: CLLocationCoordinate2D
    public var title: String? { point.name }

    public init(point: FlowerStationPoint, coordinate: CLLocationCoordinate2D) {
        self.point = point
        self.coordinate = coordinate
    }
}

public enum StationMapHelper {
    public static func markerColor(for point: FlowerStationPoint) -> UIColor {
        if point.isCounting { return .systemRed }
        if point.isOccupiedPreSlot { return .systemOrange }
        return .systemGreen
    }

    public static func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        if let stationPoly = overlay as? StationPolygon, let pt = stationPoly.point {
            let renderer = MKPolygonRenderer(polygon: stationPoly)
            let color = markerColor(for: pt)
            renderer.fillColor = color.withAlphaComponent(0.18)
            renderer.strokeColor = color.withAlphaComponent(0.75)
            renderer.lineWidth = 1.5
            return renderer
        }
        if let stationCircle = overlay as? StationCircle, let pt = stationCircle.point {
            let renderer = MKCircleRenderer(circle: stationCircle)
            let color = markerColor(for: pt)
            renderer.fillColor = color.withAlphaComponent(0.18)
            renderer.strokeColor = color.withAlphaComponent(0.75)
            renderer.lineWidth = 1.5
            return renderer
        }
        return nil
    }

    /// 統一點擊測試：優先避開上方圖釘，圓形覆蓋物嚴格以實際地理公尺 (`EngineMath.getDistance`) 判定
    public static func hitTestStationPoint(in mapView: MKMapView, at tapLocation: CGPoint) -> FlowerStationPoint? {
        for anno in mapView.annotations {
            let annoPt = mapView.convert(anno.coordinate, toPointTo: mapView)
            if hypot(tapLocation.x - annoPt.x, tapLocation.y - annoPt.y) <= 24.0 {
                return nil
            }
        }

        let tapCoord = mapView.convert(tapLocation, toCoordinateFrom: mapView)
        let tapMapPoint = MKMapPoint(tapCoord)

        for overlay in mapView.overlays.reversed() {
            if let poly = overlay as? StationPolygon {
                if poly.boundingMapRect.contains(tapMapPoint) && pointInPolygon(point: tapCoord, polygon: poly.polygonCoordinates) {
                    return poly.point
                }
            } else if let circle = overlay as? StationCircle {
                let distMeters = EngineMath.getDistance(
                    lat1: tapCoord.latitude,
                    lon1: tapCoord.longitude,
                    lat2: circle.coordinate.latitude,
                    lon2: circle.coordinate.longitude
                )
                if distMeters <= circle.radius {
                    return circle.point
                }
            }
        }
        return nil
    }

    public static func pointInPolygon(point: CLLocationCoordinate2D, polygon: [CLLocationCoordinate2D]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var isInside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let pi = polygon[i]
            let pj = polygon[j]
            if (pi.longitude < point.longitude && pj.longitude >= point.longitude) ||
               (pj.longitude < point.longitude && pi.longitude >= point.longitude) {
                let denom = pj.longitude - pi.longitude
                if abs(denom) > 1e-12 {
                    let intersectLat = pi.latitude + (point.longitude - pi.longitude) / denom * (pj.latitude - pi.latitude)
                    if intersectLat < point.latitude {
                        isInside.toggle()
                    }
                }
            }
            j = i
        }
        return isInside
    }
}
