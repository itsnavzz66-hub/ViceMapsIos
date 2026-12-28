import SwiftUI
import MapKit
import CoreLocation
import AVFoundation

struct ContentView: View {
    @StateObject private var locationManager = LocationManager()
    private let routingService = RoutingService()
    private let speechSynthesizer = AVSpeechSynthesizer()

    @State private var searchText = ""
    @State private var searchResults: [MKMapItem] = []
    @State private var isSearching = false

    @State private var activeRoute: BikeRoute?
    @State private var destination: CLLocationCoordinate2D?
    @State private var currentStepIndex = 0
    @State private var lastSpokenStepIndex = -1

    @State private var isFollowingUser = true
    @State private var is3DMode = true
    @State private var voiceEnabled = true
    @State private var useMPH = true
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            GTAMapView(
                userLocation: locationManager.location,
                heading: locationManager.heading,
                routeCoordinates: activeRoute?.coordinates ?? [],
                destination: destination,
                isFollowingUser: $isFollowingUser,
                is3DMode: is3DMode,
                onLongPress: { coord in
                    startRoute(to: coord)
                }
            )
            .ignoresSafeArea()

            VStack(spacing: 12) {
                // Top: Turn-by-turn banner OR Search bar
                if let route = activeRoute, !route.steps.isEmpty {
                    navigationBanner(step: route.steps[min(currentStepIndex, route.steps.count - 1)])
                } else {
                    searchBar
                }

                if !searchResults.isEmpty {
                    searchResultsList
                }

                if let err = errorMessage {
                    Text(err)
                        .font(.caption.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.85))
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }

                Spacer()

                // Bottom HUD
                HStack(alignment: .bottom) {
                    // Left: Speedometer + Route Stats
                    VStack(alignment: .leading, spacing: 8) {
                        if let route = activeRoute {
                            routeStatsCard(route: route)
                        }
                        speedometerView
                    }

                    Spacer()

                    // Right: Quick Controls
                    VStack(spacing: 10) {
                        hudButton(
                            icon: voiceEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                            active: voiceEnabled
                        ) {
                            voiceEnabled.toggle()
                        }

                        hudButton(
                            icon: is3DMode ? "view.3d" : "map.fill",
                            active: is3DMode
                        ) {
                            is3DMode.toggle()
                        }

                        hudButton(
                            icon: "location.north.fill",
                            active: isFollowingUser
                        ) {
                            isFollowingUser = true
                        }

                        if activeRoute != nil {
                            hudButton(icon: "xmark", active: false, tint: .pink) {
                                clearRoute()
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .padding(.top, 8)
        }
        .onChange(of: locationManager.location) { newLoc in
            guard let loc = newLoc else { return }
            updateNavigationProgress(userLocation: loc)
        }
    }

    // MARK: - HUD Components

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(Color(red: 0.0, green: 0.96, blue: 1.0))

            TextField("Search destination or hold map...", text: $searchText)
                .foregroundColor(.white)
                .submitLabel(.search)
                .onSubmit { performSearch() }

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchResults = []
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.gray)
                }
            }
        }
        .padding(12)
        .background(Color(red: 0.08, green: 0.07, blue: 0.16).opacity(0.92))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(
                    LinearGradient(
                        colors: [Color(red: 1.0, green: 0.25, blue: 0.65), Color(red: 0.0, green: 0.96, blue: 1.0)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 1.5
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
    }

    private var searchResultsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(searchResults, id: \.self) { item in
                    Button {
                        searchResults = []
                        searchText = item.name ?? ""
                        startRoute(to: item.placemark.coordinate)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name ?? "Destination")
                                .font(.subheadline.bold())
                                .foregroundColor(.white)
                            if let subtitle = item.placemark.title {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundColor(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 14)
                    }
                    Divider().background(Color.white.opacity(0.12))
                }
            }
        }
        .frame(maxHeight: 220)
        .background(Color(red: 0.09, green: 0.08, blue: 0.18).opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
    }

    private func navigationBanner(step: RouteStep) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "bicycle")
                .font(.title2.bold())
                .foregroundColor(Color(red: 0.0, green: 0.96, blue: 1.0))

            VStack(alignment: .leading, spacing: 2) {
                Text(step.instruction)
                    .font(.headline.bold())
                    .foregroundColor(.white)
                    .lineLimit(2)

                Text(formatDistance(step.distanceMeters))
                    .font(.caption.monospacedDigit().bold())
                    .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.85))
            }

            Spacer()
        }
        .padding(14)
        .background(Color(red: 0.09, green: 0.07, blue: 0.18).opacity(0.94))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color(red: 1.0, green: 0.25, blue: 0.7), lineWidth: 1.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
    }

    private var speedometerView: some View {
        let speedValue = useMPH
            ? locationManager.speedMetersPerSecond * 2.23694
            : locationManager.speedMetersPerSecond * 3.6

        return Button {
            useMPH.toggle()
        } label: {
            VStack(spacing: 0) {
                Text("\(Int(speedValue.rounded()))")
                    .font(.system(size: 30, weight: .black, design: .rounded))
                    .foregroundColor(.white)
                Text(useMPH ? "MPH" : "KM/H")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color(red: 0.0, green: 0.96, blue: 1.0))
            }
            .frame(width: 68, height: 68)
            .background(Color(red: 0.08, green: 0.07, blue: 0.16).opacity(0.9))
            .overlay(
                Circle().stroke(Color(red: 0.0, green: 0.96, blue: 1.0).opacity(0.8), lineWidth: 2)
            )
            .clipShape(Circle())
        }
    }

    private func routeStatsCard(route: BikeRoute) -> some View {
        let minutes = max(1, Int((route.durationSeconds / 60).rounded()))
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(minutes) min")
                    .font(.subheadline.bold())
                    .foregroundColor(Color(red: 0.0, green: 0.96, blue: 1.0))
                Text(formatDistance(route.distanceMeters))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(red: 0.08, green: 0.07, blue: 0.16).opacity(0.9))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color(red: 1.0, green: 0.25, blue: 0.7).opacity(0.75), lineWidth: 1.2)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func hudButton(icon: String, active: Bool, tint: Color = Color(red: 0.0, green: 0.96, blue: 1.0), action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(active ? tint : .white.opacity(0.75))
                .frame(width: 46, height: 46)
                .background(Color(red: 0.08, green: 0.07, blue: 0.16).opacity(0.9))
                .overlay(
                    Circle().stroke(active ? tint : Color.white.opacity(0.2), lineWidth: 1.5)
                )
                .clipShape(Circle())
        }
    }

    // MARK: - Actions

    private func performSearch() {
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = searchText
        if let loc = locationManager.location {
            request.region = MKCoordinateRegion(
                center: loc.coordinate,
                latitudinalMeters: 20000,
                longitudinalMeters: 20000
            )
        }

        let search = MKLocalSearch(request: request)
        search.start { response, _ in
            DispatchQueue.main.async {
                self.searchResults = Array((response?.mapItems ?? []).prefix(5))
            }
        }
    }

    private func startRoute(to target: CLLocationCoordinate2D) {
        guard let origin = locationManager.location?.coordinate else {
            errorMessage = "Waiting for GPS lock..."
            return
        }

        errorMessage = nil
        destination = target
        isFollowingUser = true

        Task {
            do {
                let route = try await routingService.fetchCyclingRoute(from: origin, to: target)
                await MainActor.run {
                    self.activeRoute = route
                    self.currentStepIndex = 0
                    self.lastSpokenStepIndex = -1
                    if let first = route.steps.first {
                        speak(first.instruction)
                        self.lastSpokenStepIndex = 0
                    }
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = "Couldn't calculate bike route."
                }
            }
        }
    }

    private func updateNavigationProgress(userLocation: CLLocation) {
        guard let route = activeRoute, currentStepIndex < route.steps.count - 1 else { return }
        let nextStep = route.steps[currentStepIndex + 1]
        let nextLoc = CLLocation(latitude: nextStep.coordinate.latitude, longitude: nextStep.coordinate.longitude)

        if userLocation.distance(from: nextLoc) < 30 {
            currentStepIndex += 1
            if currentStepIndex != lastSpokenStepIndex {
                speak(route.steps[currentStepIndex].instruction)
                lastSpokenStepIndex = currentStepIndex
            }
        }
    }

    private func speak(_ text: String) {
        guard voiceEnabled else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-GB")
        utterance.rate = 0.52
        speechSynthesizer.stopSpeaking(at: .immediate)
        speechSynthesizer.speak(utterance)
    }

    private func clearRoute() {
        activeRoute = nil
        destination = nil
        currentStepIndex = 0
        lastSpokenStepIndex = -1
        errorMessage = nil
        speechSynthesizer.stopSpeaking(at: .immediate)
    }

    private func formatDistance(_ meters: Double) -> String {
        if useMPH {
            let miles = meters / 1609.34
            return miles < 0.2 ? "\(Int(meters)) m" : String(format: "%.1f mi", miles)
        } else {
            return meters < 1000 ? "\(Int(meters)) m" : String(format: "%.1f km", meters / 1000)
        }
    }
}
