import Foundation
import CoreLocation
import MapKit

struct NavStep {
    let instruction: String
    let startCoordinate: CLLocationCoordinate2D
    let endCoordinate: CLLocationCoordinate2D
    let distanceMeters: CLLocationDistance
    let maneuverIcon: String
}

enum TravelMode: String, CaseIterable, Identifiable {
    case automobile
    case walking

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automobile: return "Mobil / Motor"
        case .walking: return "Jalan"
        }
    }

    var mkTransportType: MKDirectionsTransportType {
        switch self {
        case .automobile: return .automobile
        case .walking: return .walking
        }
    }
}

func maneuverSymbol(for instructions: String) -> String {
    let text = instructions.lowercased()

    if text.contains("putar balik") || text.contains("balik arah") || text.contains("u-turn") {
        return "↶"
    }
    if text.contains("bundaran") || text.contains("roundabout") || text.contains("rotary") {
        return "↻"
    }
    if text.contains("tajam ke kiri") || text.contains("tajam kiri") || text.contains("sharp left") {
        return "↙"
    }
    if text.contains("sedikit ke kiri") || text.contains("agak kiri") || text.contains("serong kiri") || text.contains("slight left") {
        return "↖"
    }
    if text.contains("kiri") || text.contains("left") {
        return "↰"
    }
    if text.contains("tajam ke kanan") || text.contains("tajam kanan") || text.contains("sharp right") {
        return "↘"
    }
    if text.contains("sedikit ke kanan") || text.contains("agak kanan") || text.contains("serong kanan") || text.contains("slight right") {
        return "↗"
    }
    if text.contains("kanan") || text.contains("right") {
        return "↱"
    }
    if text.contains("tujuan") || text.contains("tiba") || text.contains("destination") || text.contains("arrive") {
        return "🏁"
    }
    return "↑"
}
