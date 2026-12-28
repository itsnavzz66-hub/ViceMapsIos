import Foundation
import CoreLocation

enum TransportMode: String, CaseIterable, Identifiable {
    case bike = "Cycle"
    case walk = "Walk"
    case drive = "Drive"
    case transit = "Bus"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .bike: return "bicycle"
        case .walk: return "figure.walk"
        case .drive: return "car.fill"
        case .transit: return "bus.fill"
        }
    }
}

struct RouteStep: Identifiable, Equatable {
    let id = UUID()
    let instruction: String
    let subtitle: String?
    let distanceMeters: Double
    let coordinate: CLLocationCoordinate2D
    let badgeText: String?

    static func == (lhs: RouteStep, rhs: RouteStep) -> Bool {
        lhs.id == rhs.id
    }
}

struct NavRoute {
    let mode: TransportMode
    let coordinates: [CLLocationCoordinate2D]
    let distanceMeters: Double
    let durationSeconds: Double
    let steps: [RouteStep]
    let transitSummary: String?
}

struct NearbyBusStop: Identifiable {
    let id: String
    let name: String
    let coordinate: CLLocationCoordinate2D
    let distanceMeters: Double
    var departures: [BusDeparture]
}

struct BusDeparture: Identifiable {
    let id = UUID()
    let routeShortName: String
    let headsign: String
    let departureDate: Date?
    let isRealTime: Bool
    let mode: String

    var minutesAwayText: String {
        guard let date = departureDate else { return "--" }
        let mins = Int(date.timeIntervalSinceNow / 60)
        if mins <= 0 { return "Due" }
        if mins < 60 { return "\(mins) min" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

final class RoutingService {
    enum RoutingError: Error {
        case invalidURL
        case noRouteFound
    }

    private let userAgent = "ViceRide-iOS/2.0 (Personal Bristol Navigation App)"

    // MARK: - Multi-Mode Route Fetching

    func fetchRoute(
        mode: TransportMode,
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D
    ) async throws -> NavRoute {
        switch mode {
        case .bike:
            return try await fetchOSRMRoute(profile: "bike", path: "routed-bike", mode: .bike, from: origin, to: destination)
        case .walk:
            return try await fetchOSRMRoute(profile: "foot", path: "routed-foot", mode: .walk, from: origin, to: destination)
        case .drive:
            return try await fetchOSRMRoute(profile: "driving", path: "routed-car", mode: .drive, from: origin, to: destination)
        case .transit:
            return try await fetchTransitRoute(from: origin, to: destination)
        }
    }

    private func fetchOSRMRoute(
        profile: String,
        path: String,
        mode: TransportMode,
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D
    ) async throws -> NavRoute {
        let urlString = "https://routing.openstreetmap.de/\(path)/route/v1/\(profile)/\(origin.longitude),\(origin.latitude);\(destination.longitude),\(destination.latitude)?overview=full&geometries=geojson&steps=true"
        guard let url = URL(string: urlString) else { throw RoutingError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(OSRMResponse.self, from: data)
        guard let route = decoded.routes.first else { throw RoutingError.noRouteFound }

        let coords = route.geometry.coordinates.map {
            CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0])
        }

        let steps: [RouteStep] = route.legs.flatMap { leg in
            leg.steps.map { step in
                let loc = CLLocationCoordinate2D(
                    latitude: step.maneuver.location[1],
                    longitude: step.maneuver.location[0]
                )
                return RouteStep(
                    instruction: Self.formatOSRMInstruction(step: step),
                    subtitle: nil,
                    distanceMeters: step.distance,
                    coordinate: loc,
                    badgeText: nil
                )
            }
        }

        return NavRoute(
            mode: mode,
            coordinates: coords,
            distanceMeters: route.distance,
            durationSeconds: route.duration,
            steps: steps,
            transitSummary: nil
        )
    }

    // MARK: - Transitous (Bristol First Bus / Metrobus / UK Rail)

    private func fetchTransitRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D
    ) async throws -> NavRoute {
        let urlString = "https://api.transitous.org/api/v1/plan?fromPlace=\(origin.latitude),\(origin.longitude)&toPlace=\(destination.latitude),\(destination.longitude)&numItineraries=3"
        guard let url = URL(string: urlString) else { throw RoutingError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(TransitousPlanResponse.self, from: data)

        guard let itinerary = decoded.itineraries?.first,
              let legs = itinerary.legs,
              !legs.isEmpty else {
            throw RoutingError.noRouteFound
        }

        var allCoords: [CLLocationCoordinate2D] = []
        var steps: [RouteStep] = []
        var totalDistance: Double = 0
        var lineBadges: [String] = []

        for leg in legs {
            let legCoords: [CLLocationCoordinate2D]
            if let encoded = leg.legGeometry?.points {
                let precision = leg.legGeometry?.precision ?? 7
                legCoords = Self.decodePolyline(encoded, precision: precision)
            } else if let fLat = leg.from?.lat, let fLon = leg.from?.lon,
                      let tLat = leg.to?.lat, let tLon = leg.to?.lon {
                legCoords = [
                    CLLocationCoordinate2D(latitude: fLat, longitude: fLon),
                    CLLocationCoordinate2D(latitude: tLat, longitude: tLon)
                ]
            } else {
                legCoords = []
            }

            allCoords.append(contentsOf: legCoords)
            let legDist = leg.distance ?? 0
            totalDistance += legDist

            let startCoord = CLLocationCoordinate2D(
                latitude: leg.from?.lat ?? origin.latitude,
                longitude: leg.from?.lon ?? origin.longitude
            )

            let modeUpper = (leg.mode ?? "WALK").uppercased()
            if modeUpper == "WALK" {
                let toName = leg.to?.name ?? "next stop"
                let mins = max(1, Int(((leg.duration ?? 60) / 60).rounded()))
                steps.append(RouteStep(
                    instruction: "Walk to \(toName)",
                    subtitle: "\(mins) min walk",
                    distanceMeters: legDist,
                    coordinate: startCoord,
                    badgeText: "WALK"
                ))
            } else {
                let line = leg.routeShortName ?? leg.mode ?? "BUS"
                lineBadges.append(line)
                let fromName = leg.from?.name ?? "stop"
                let toName = leg.to?.name ?? "destination"
                let depTime = Self.formatISOShortTime(leg.startTime)
                let liveTag = (leg.realTime == true) ? " • Live" : ""
                steps.append(RouteStep(
                    instruction: "Take \(line) from \(fromName)",
                    subtitle: "Departs \(depTime)\(liveTag) → Get off at \(toName)",
                    distanceMeters: legDist,
                    coordinate: startCoord,
                    badgeText: line
                ))
            }
        }

        let summary = lineBadges.isEmpty ? "Walking route" : "Bus/Transit: " + lineBadges.joined(separator: " → ")
        return NavRoute(
            mode: .transit,
            coordinates: allCoords,
            distanceMeters: totalDistance > 0 ? totalDistance : origin.distance(to: destination),
            durationSeconds: itinerary.duration ?? 0,
            steps: steps,
            transitSummary: summary
        )
    }

    // MARK: - Nearby Bristol Live Bus Stops & Departures

    func fetchNearbyBusStops(around center: CLLocationCoordinate2D) async throws -> [NearbyBusStop] {
        let delta = 0.006 // ~600m box around user
        let minLat = center.latitude - delta
        let minLon = center.longitude - delta
        let maxLat = center.latitude + delta
        let maxLon = center.longitude + delta

        let stopsURLString = "https://api.transitous.org/api/v1/map/stops?min=\(minLat),\(minLon)&max=\(maxLat),\(maxLon)"
        guard let stopsURL = URL(string: stopsURLString) else { throw RoutingError.invalidURL }

        var req = URLRequest(url: stopsURL)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, _) = try await URLSession.shared.data(for: req)
        let rawStops = try JSONDecoder().decode([TransitousStop].self, from: data)

        let sortedStops = rawStops
            .compactMap { stop -> NearbyBusStop? in
                guard let id = stop.stopId, let name = stop.name, let lat = stop.lat, let lon = stop.lon else { return nil }
                let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                return NearbyBusStop(
                    id: id,
                    name: name,
                    coordinate: coord,
                    distanceMeters: center.distance(to: coord),
                    departures: []
                )
            }
            .sorted { $0.distanceMeters < $1.distanceMeters }
            .prefix(6)

        var enriched: [NearbyBusStop] = []
        for var stop in sortedStops {
            if let deps = try? await fetchStopDepartures(stopId: stop.id) {
                stop.departures = deps
            }
            enriched.append(stop)
        }
        return enriched
    }

    private func fetchStopDepartures(stopId: String) async throws -> [BusDeparture] {
        guard let encodedId = stopId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.transitous.org/api/v1/stoptimes?stopId=\(encodedId)&n=5") else {
            return []
        }

        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, _) = try await URLSession.shared.data(for: req)
        let decoded = try JSONDecoder().decode(TransitousStopTimesResponse.self, from: data)

        return (decoded.stopTimes ?? []).map { item in
            let iso = item.place?.departure ?? item.place?.scheduledDeparture
            return BusDeparture(
                routeShortName: item.routeShortName ?? item.mode ?? "Bus",
                headsign: item.headsign ?? "Bristol Service",
                departureDate: Self.parseISODate(iso),
                isRealTime: item.realTime ?? false,
                mode: item.mode ?? "BUS"
            )
        }
    }

    // MARK: - Helpers

    private static func formatOSRMInstruction(step: OSRMStep) -> String {
        let road = step.name.isEmpty ? "the road" : step.name
        let modifier = (step.maneuver.modifier ?? "").replacingOccurrences(of: "_", with: " ")
        switch step.maneuver.type {
        case "depart":
            return "Head \(modifier.isEmpty ? "out" : modifier) on \(road)"
        case "arrive":
            return "Arrive at destination"
        case "roundabout", "rotary":
            return "Take roundabout onto \(road)"
        case "turn", "end of road", "fork":
            let dir = modifier.isEmpty ? "Turn" : "Turn \(modifier)"
            return "\(dir.capitalized) onto \(road)"
        case "continue", "new name":
            return "Continue onto \(road)"
        default:
            return modifier.isEmpty ? "Follow \(road)" : "Go \(modifier) on \(road)"
        }
    }

    private static func parseISODate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let iso1 = ISO8601DateFormatter()
        iso1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso1.date(from: value) { return d }
        let iso2 = ISO8601DateFormatter()
        iso2.formatOptions = [.withInternetDateTime]
        return iso2.date(from: value)
    }

    private static func formatISOShortTime(_ value: String?) -> String {
        guard let date = parseISODate(value) else { return "--:--" }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: date)
    }

    private static func decodePolyline(_ encoded: String, precision: Int) -> [CLLocationCoordinate2D] {
        var coords: [CLLocationCoordinate2D] = []
        let bytes = Array(encoded.utf8)
        let factor = pow(10.0, Double(precision))
        var index = 0
        var lat = 0
        var lon = 0

        while index < bytes.count {
            var shift = 0
            var result = 0
            var byte = 0
            repeat {
                guard index < bytes.count else { break }
                byte = Int(bytes[index]) - 63
                index += 1
                result |= (byte & 0x1F) << shift
                shift += 5
            } while byte >= 0x20
            lat += ((result & 1) != 0) ? ~(result >> 1) : (result >> 1)

            shift = 0
            result = 0
            repeat {
                guard index < bytes.count else { break }
                byte = Int(bytes[index]) - 63
                index += 1
                result |= (byte & 0x1F) << shift
                shift += 5
            } while byte >= 0x20
            lon += ((result & 1) != 0) ? ~(result >> 1) : (result >> 1)

            coords.append(CLLocationCoordinate2D(latitude: Double(lat) / factor, longitude: Double(lon) / factor))
        }
        return coords
    }
}

// MARK: - OSRM JSON Models
private struct OSRMResponse: Decodable { let routes: [OSRMRoute] }
private struct OSRMRoute: Decodable {
    let distance: Double
    let duration: Double
    let geometry: OSRMGeometry
    let legs: [OSRMLeg]
}
private struct OSRMGeometry: Decodable { let coordinates: [[Double]] }
private struct OSRMLeg: Decodable { let steps: [OSRMStep] }
private struct OSRMStep: Decodable {
    let distance: Double
    let name: String
    let maneuver: OSRMManeuver
}
private struct OSRMManeuver: Decodable {
    let type: String
    let modifier: String?
    let location: [Double]
}

// MARK: - Transitous JSON Models
private struct TransitousPlanResponse: Decodable {
    let itineraries: [TransitousItinerary]?
}
private struct TransitousItinerary: Decodable {
    let duration: Double?
    let legs: [TransitousLeg]?
}
private struct TransitousLeg: Decodable {
    let mode: String?
    let startTime: String?
    let duration: Double?
    let distance: Double?
    let routeShortName: String?
    let realTime: Bool?
    let from: TransitousPlace?
    let to: TransitousPlace?
    let legGeometry: TransitousGeometry?
}
private struct TransitousPlace: Decodable {
    let name: String?
    let lat: Double?
    let lon: Double?
    let departure: String?
    let scheduledDeparture: String?
}
private struct TransitousGeometry: Decodable {
    let points: String?
    let precision: Int?
}
private struct TransitousStop: Decodable {
    let stopId: String?
    let name: String?
    let lat: Double?
    let lon: Double?
}
private struct TransitousStopTimesResponse: Decodable {
    let stopTimes: [TransitousStopTime]?
}
private struct TransitousStopTime: Decodable {
    let place: TransitousPlace?
    let headsign: String?
    let routeShortName: String?
    let realTime: Bool?
    let mode: String?
}
