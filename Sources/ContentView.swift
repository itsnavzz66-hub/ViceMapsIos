import SwiftUI
import MapKit
import CoreLocation
import AVFoundation

// MARK: - Live Search Autocomplete
final class SearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        completer.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 51.4545, longitude: -2.5879),
            latitudinalMeters: 30000,
            longitudinalMeters: 30000
        )
    }

    func update(query: String, around coordinate: CLLocationCoordinate2D?) {
        if let coord = coordinate {
            completer.region = MKCoordinateRegion(
                center: coord,
                latitudinalMeters: 25000,
                longitudinalMeters: 25000
            )
        }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            results = []
        } else {
            completer.queryFragment = trimmed
        }
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        DispatchQueue.main.async {
            self.results = Array(completer.results.prefix(5))
        }
    }
}

struct ContentView: View {
    @StateObject private var locationManager = LocationManager()
    @StateObject private var searchCompleter = SearchCompleter()
    private let routingService = RoutingService()
    private let soundFX = SoundFXManager.shared

    @State private var searchText = ""
    @State private var selectedMode: TransportMode = .bike
    @State private var activeRoute: NavRoute?
    @State private var destination: CLLocationCoordinate2D?
    @State private var destinationName: String = ""
    @State private var currentStepIndex = 0
    @State private var lastSpokenStepIndex = -1

    @State private var isFollowingUser = true
    @State private var is3DMode = true
    @State private var isRadarMode = true
    @State private var voiceEnabled = true
    @State private var useMiles = true
    @State private var isLoadingRoute = false
    @State private var errorMessage: String?

    // Bristol Live Bus Sheet
    @State private var showBusSheet = false
    @State private var nearbyBusStops: [NearbyBusStop] = []
    @State private var isLoadingBuses = false

    // Saved Home / Work shortcuts
    @AppStorage("saved_home_lat") private var homeLat: Double = 0
    @AppStorage("saved_home_lon") private var
