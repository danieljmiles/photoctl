import Foundation

public struct Coordinate: Sendable, Equatable, Codable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) throws {
        guard (-90...90).contains(latitude) else {
            throw PhotoCTLError.invalidArgument("latitude", "expected -90...90")
        }
        guard (-180...180).contains(longitude) else {
            throw PhotoCTLError.invalidArgument("longitude", "expected -180...180")
        }
        self.latitude = latitude
        self.longitude = longitude
    }

    public static func parse(_ raw: String) throws -> Coordinate {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else {
            throw PhotoCTLError.invalidArgument("near", "expected LAT,LON")
        }
        return try Coordinate(latitude: lat, longitude: lon)
    }
}

public enum Geo {
    public static let earthRadiusKilometers = 6371.0

    public static func distanceKilometers(from origin: Coordinate, to location: LocationDTO) -> Double {
        let lat1 = origin.latitude * .pi / 180
        let lat2 = location.lat * .pi / 180
        let dLat = (location.lat - origin.latitude) * .pi / 180
        let dLon = (location.lon - origin.longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadiusKilometers * asin(min(1, sqrt(a)))
    }

    public static func contains(_ location: LocationDTO?, near origin: Coordinate?, radiusKilometers: Double) -> Bool {
        guard let origin else { return true }
        guard let location else { return false }
        return distanceKilometers(from: origin, to: location) <= radiusKilometers
    }
}
