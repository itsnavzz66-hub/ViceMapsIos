import Foundation
import CoreLocation

struct RouteStep: Identifiable, Equatable {
    let id = UUID()
    let instruction: String
    let distanceMeters: Double
    let coordinate: CLLocationCoordinate2D

    static func == (lhs: RouteStep, rhs: RouteStep) -> Bool {
        lhs.id == rhs.id
    }
}

struct BikeRoute {
    let coordinates: [CLLocationCoordinate2D]
    let distanceMeters: Double
    let durationSeconds: Double
    let steps: [RouteStep]
}

final class RoutingService {
    enum RoutingError: Error {
        case invalidURL
        case noRouteFound
    }

    func fetchCyclingRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D
    ) async throws -> BikeRoute {
        let urlString = "https://routing.openstreetmap.de/routed-bike/route/v1/bike/\(origin.longitude),\(origin.latitude);\(destination.longitude),\(destination.latitude)?overview=full&geometries=geojson&steps=true"
        guard let url = URL(string: urlString) else { throw RoutingError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue("ViceRide-iOS/1.0 (Personal Cycling App)", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(OSRMResponse.self, from: data)

        guard let route = decoded.routes.first else {
            throw RoutingError.noRouteFound
        }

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
                    instruction: Self.formatInstruction(step: step),
                    distanceMeters: step.distance,
                    coordinate: loc
                )
            }
        }

        return BikeRoute(
            coordinates: coords,
            distanceMeters: route.distance,
            durationSeconds: route.duration,
            steps: steps
        )
    }

    private static func formatInstruction(step: OSRMStep) -> String {
        let road = step.name.isEmpty ? "the path" : step.name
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
}

// MARK: - OSRM JSON Models
private struct OSRMResponse: Decodable {
    let routes: [OSRMRoute]
}

private struct OSRMRoute: Decodable {
    let distance: Double
    let duration: Double
    let geometry: OSRMGeometry
    let legs: [OSRMLeg]
}

private struct OSRMGeometry: Decodable {
    let coordinates: [[Double]]
}

private struct OSRMLeg: Decodable {
    let steps: [OSRMStep]
}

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
