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
    @AppStorage("saved_home_lon") private var homeLon: Double = 0
    @AppStorage("saved_work_lat") private var workLat: Double = 0
    @AppStorage("saved_work_lon") private var workLon: Double = 0

    var body: some View {
        ZStack {
            // Subtle dark backdrop when in GTA Radar Frame mode
            Color(red: 0.12, green: 0.12, blue: 0.14).ignoresSafeArea()

            VStack(spacing: 12) {
                // Top: Turn-by-turn banner or Search bar
                if let route = activeRoute, !route.steps.isEmpty {
                    navigationBanner(step: route.steps[min(currentStepIndex, route.steps.count - 1)])
                } else {
                    searchBar
                }

                // Live Autocomplete Dropdown
                if !searchCompleter.results.isEmpty && activeRoute == nil {
                    autocompleteList
                }

                // Quick Shortcuts (Home / Work / Bristol Buses) when idle
                if activeRoute == nil && searchCompleter.results.isEmpty {
                    quickActionsRow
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

                // Main Map Viewport (GTA Radar Frame or Full-Screen)
                ZStack {
                    GTAMapView(
                        userLocation: locationManager.location,
                        heading: locationManager.heading,
                        routeCoordinates: activeRoute?.coordinates ?? [],
                        destination: destination,
                        isFollowingUser: $isFollowingUser,
                        is3DMode: is3DMode,
                        isRadarMode: isRadarMode,
                        onLongPress: { coord in
                            destinationName = "Dropped Pin"
                            startRoute(to: coord)
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: isRadarMode ? 22 : 0))

                    // Exact GTA Radar HUD Overlay (border, 1.68 mi, orbiting N, orbiting pink blip, player arrow)
                    GTARadarOverlay(
                        distanceText: remainingDistanceText,
                        heading: is3DMode ? locationManager.heading : 0,
                        destinationBearing: destinationBearing,
                        showPlayerArrow: isFollowingUser,
                        showBorder: isRadarMode
                    )
                    .allowsHitTesting(false)

                    // Right-side floating controls inside map
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            VStack(spacing: 8) {
                                hudCircleButton(icon: "bus.fill", active: showBusSheet) {
                                    soundFX.playUIClick()
                                    openNearbyBuses()
                                }
                                hudCircleButton(icon: isRadarMode ? "rectangle.inset.filled" : "arrow.up.left.and.arrow.down.right", active: isRadarMode) {
                                    soundFX.playUIClick()
                                    withAnimation(.spring(response: 0.3)) { isRadarMode.toggle() }
                                }
                                hudCircleButton(icon: is3DMode ? "view.3d" : "map.fill", active: is3DMode) {
                                    soundFX.playUIClick()
                                    is3DMode.toggle()
                                }
                                hudCircleButton(icon: voiceEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill", active: voiceEnabled) {
                                    voiceEnabled.toggle()
                                    soundFX.isEnabled = voiceEnabled
                                    if voiceEnabled { soundFX.playUIClick() }
                                }
                                hudCircleButton(icon: "location.north.fill", active: isFollowingUser) {
                                    soundFX.playUIClick()
                                    isFollowingUser = true
                                }
                            }
                            .padding(.trailing, 12)
                            .padding(.bottom, 12)
                        }
                    }

                    if isLoadingRoute {
                        ProgressView("Calculating \(selectedMode.rawValue) route...")
                            .padding(14)
                            .background(.ultraThinMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(.horizontal, isRadarMode ? 14 : 0)

                // Bottom Bar: Mode Switcher + Route ETA / Speedometer
                bottomControlDeck
            }
            .padding(.top, 8)
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $showBusSheet) {
            BristolBusSheet(
                stops: nearbyBusStops,
                isLoading: isLoadingBuses,
                onRefresh: { Task { await loadNearbyBuses() } },
                onRouteToStop: { stop in
                    showBusSheet = false
                    selectedMode = .walk
                    destinationName = stop.name
                    startRoute(to: stop.coordinate)
                }
            )
            .presentationDetents([.medium, .large])
        }
        .onChange(of: locationManager.location) { newLoc in
            guard let loc = newLoc else { return }
            updateNavigationProgress(userLocation: loc)
        }
    }

    // MARK: - Computed GTA Radar Values

    private var remainingDistanceText: String? {
        if let dest = destination, let loc = locationManager.location {
            let meters = activeRoute?.distanceMeters ?? loc.coordinate.distance(to: dest)
            return formatDistance(meters)
        }
        return nil
    }

    private var destinationBearing: Double? {
        guard let dest = destination, let loc = locationManager.location else { return nil }
        return loc.coordinate.bearing(to: dest)
    }

    // MARK: - Top Search & Shortcuts

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(Color(red: 1.0, green: 0.25, blue: 0.68))

            TextField("Search Bristol or hold map...", text: $searchText)
                .foregroundColor(.white)
                .submitLabel(.search)
                .onChange(of: searchText) { newValue in
                    searchCompleter.update(query: newValue, around: locationManager.location?.coordinate)
                }
                .onSubmit { searchDirectText() }

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchCompleter.results = []
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.gray)
                }
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.65))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 14)
    }

    private var autocompleteList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(searchCompleter.results, id: \.self) { completion in
                Button {
                    selectCompletion(completion)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(completion.title)
                            .font(.subheadline.bold())
                            .foregroundColor(.white)
                        if !completion.subtitle.isEmpty {
                            Text(completion.subtitle)
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                }
                Divider().background(Color.white.opacity(0.15))
            }
        }
        .background(Color(red: 0.14, green: 0.14, blue: 0.17).opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 14)
    }

    private var quickActionsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                quickChip(icon: "bus.fill", label: "Bristol Buses", tint: Color(red: 1.0, green: 0.25, blue: 0.68)) {
                    soundFX.playUIClick()
                    openNearbyBuses()
                }

                quickChip(icon: "house.fill", label: homeLat == 0 ? "Set Home" : "Home", tint: .white) {
                    soundFX.playUIClick()
                    if homeLat == 0, let loc = locationManager.location {
                        homeLat = loc.coordinate.latitude
                        homeLon = loc.coordinate.longitude
                    } else if homeLat != 0 {
                        destinationName = "Home"
                        startRoute(to: CLLocationCoordinate2D(latitude: homeLat, longitude: homeLon))
                    }
                }
                .onLongPressGesture {
                    if let loc = locationManager.location {
                        homeLat = loc.coordinate.latitude
                        homeLon = loc.coordinate.longitude
                    }
                }

                quickChip(icon: "briefcase.fill", label: workLat == 0 ? "Set Work" : "Work", tint: .white) {
                    soundFX.playUIClick()
                    if workLat == 0, let loc = locationManager.location {
                        workLat = loc.coordinate.latitude
                        workLon = loc.coordinate.longitude
                    } else if workLat != 0 {
                        destinationName = "Work"
                        startRoute(to: CLLocationCoordinate2D(latitude: workLat, longitude: workLon))
                    }
                }
                .onLongPressGesture {
                    if let loc = locationManager.location {
                        workLat = loc.coordinate.latitude
                        workLon = loc.coordinate.longitude
                    }
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func quickChip(icon: String, label: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.bold())
                    .foregroundColor(tint)
                Text(label)
                    .font(.caption.bold())
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.6))
            .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
            .clipShape(Capsule())
        }
    }

    // MARK: - Turn-by-Turn Banner

    private func navigationBanner(step: RouteStep) -> some View {
        HStack(spacing: 12) {
            if let badge = step.badgeText {
                Text(badge)
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(red: 1.0, green: 0.25, blue: 0.68))
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: selectedMode.icon)
                    .font(.title3.bold())
                    .foregroundColor(Color(red: 1.0, green: 0.25, blue: 0.68))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(step.instruction)
                    .font(.subheadline.bold())
                    .foregroundColor(.white)
                    .lineLimit(2)

                if let sub = step.subtitle {
                    Text(sub)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.8))
                        .lineLimit(1)
                } else {
                    Text(formatDistance(step.distanceMeters))
                        .font(.caption.monospacedDigit().bold())
                        .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.8))
                }
            }

            Spacer()

            Button {
                clearRoute()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.75))
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.8))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color(red: 1.0, green: 0.25, blue: 0.68), lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 14)
    }

    // MARK: - Bottom Control Deck

    private var bottomControlDeck: some View {
        VStack(spacing: 10) {
            // Mode Switcher (Cycle / Walk / Drive / Bus)
            HStack(spacing: 6) {
                ForEach(TransportMode.allCases) { mode in
                    Button {
                        soundFX.playUIClick()
                        selectedMode = mode
                        if let dest = destination {
                            startRoute(to: dest)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.icon)
                                .font(.caption.bold())
                            Text(mode.rawValue)
                                .font(.caption.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(selectedMode == mode ? Color(red: 1.0, green: 0.25, blue: 0.68) : Color.black.opacity(0.55))
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }
                }
            }
            .padding(.horizontal, 14)

            // Active ETA Bar + Speedometer
            HStack {
                if let route = activeRoute {
                    let mins = max(1, Int((route.durationSeconds / 60).rounded()))
                    let etaString = formattedArrivalTime(secondsFromNow: route.durationSeconds)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("\(mins) min")
                                .font(.headline.bold())
                                .foregroundColor(.white)
                            Text("• Arrive \(etaString)")
                                .font(.subheadline)
                                .foregroundColor(.white.opacity(0.75))
                        }
                        if let summary = route.transitSummary {
                            Text(summary)
                                .font(.caption.bold())
                                .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.8))
                        } else {
                            Text(destinationName.isEmpty ? "Active Waypoint" : destinationName)
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.65))
                        }
                    }
                } else {
                    Text("Hold anywhere on the map to drop a pink waypoint")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.65))
                }

                Spacer()

                // Tap Speedometer to switch mi / km
                Button {
                    soundFX.playUIClick()
                    useMiles.toggle()
                } label: {
                    let speedVal = useMiles
                        ? locationManager.speedMetersPerSecond * 2.23694
                        : locationManager.speedMetersPerSecond * 3.6
                    HStack(spacing: 4) {
                        Text("\(Int(speedVal.rounded()))")
                            .font(.system(size: 18, weight: .black, design: .rounded))
                            .foregroundColor(.white)
                        Text(useMiles ? "MPH" : "KM/H")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.8))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.65))
                    .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func hudCircleButton(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(active ? Color(red: 1.0, green: 0.25, blue: 0.68) : .white)
                .frame(width: 40, height: 40)
                .background(Color.black.opacity(0.72))
                .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 1))
                .clipShape(Circle())
        }
    }

    // MARK: - Actions

    private func selectCompletion(_ completion: MKLocalSearchCompletion) {
        searchCompleter.results = []
        searchText = completion.title
        destinationName = completion.title

        let request = MKLocalSearch.Request(completion: completion)
        MKLocalSearch(request: request).start { response, _ in
            if let coord = response?.mapItems.first?.placemark.coordinate {
                DispatchQueue.main.async {
                    self.startRoute(to: coord)
                }
            }
        }
    }

    private func searchDirectText() {
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = searchText
        if let loc = locationManager.location {
            request.region = MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 25000, longitudinalMeters: 25000)
        }
        MKLocalSearch(request: request).start { response, _ in
            if let item = response?.mapItems.first {
                DispatchQueue.main.async {
                    self.searchCompleter.results = []
                    self.destinationName = item.name ?? self.searchText
                    self.startRoute(to: item.placemark.coordinate)
                }
            }
        }
    }

    private func startRoute(to target: CLLocationCoordinate2D) {
        let origin = locationManager.location?.coordinate ?? CLLocationCoordinate2D(latitude: 51.4545, longitude: -2.5879)
        errorMessage = nil
        destination = target
        isFollowingUser = true
        isLoadingRoute = true

        Task {
            do {
                let route = try await routingService.fetchRoute(mode: selectedMode, from: origin, to: target)
                await MainActor.run {
                    self.isLoadingRoute = false
                    self.activeRoute = route
                    self.soundFX.playWaypointLock()
                    self.currentStepIndex = 0
                    self.lastSpokenStepIndex = -1
                    if let first = route.steps.first {
                        speak(first.instruction)
                        self.lastSpokenStepIndex = 0
                    }
                }
            } catch {
                await MainActor.run {
                    self.isLoadingRoute = false
                    self.errorMessage = "No \(selectedMode.rawValue.lowercased()) route found."
                }
            }
        }
    }

    private func openNearbyBuses() {
        showBusSheet = true
        Task { await loadNearbyBuses() }
    }

    private func loadNearbyBuses() async {
        await MainActor.run { isLoadingBuses = true }
        let center = locationManager.location?.coordinate ?? CLLocationCoordinate2D(latitude: 51.4545, longitude: -2.5879)
        let stops = (try? await routingService.fetchNearbyBusStops(around: center)) ?? []
        await MainActor.run {
            self.nearbyBusStops = stops
            self.isLoadingBuses = false
        }
    }

    private func updateNavigationProgress(userLocation: CLLocation) {
        guard let route = activeRoute, currentStepIndex < route.steps.count - 1 else { return }
        let nextStep = route.steps[currentStepIndex + 1]
        let nextLoc = CLLocation(latitude: nextStep.coordinate.latitude, longitude: nextStep.coordinate.longitude)

        if userLocation.distance(from: nextLoc) < 35 {
            currentStepIndex += 1
            if currentStepIndex != lastSpokenStepIndex {
                speak(route.steps[currentStepIndex].instruction)
                lastSpokenStepIndex = currentStepIndex
            }
        }
    }

    private func speak(_ text: String) {
        soundFX.isEnabled = voiceEnabled
        let isArrival = text.lowercased().contains("arrive")
        soundFX.speakFuturistic(text, isArrival: isArrival)
    }

    private func clearRoute() {
        soundFX.playUIClick()
        activeRoute = nil
        destination = nil
        destinationName = ""
        currentStepIndex = 0
        lastSpokenStepIndex = -1
        errorMessage = nil
        soundFX.stopSpeaking()
    }

    private func formatDistance(_ meters: Double) -> String {
        if useMiles {
            let miles = meters / 1609.34
            return String(format: "%.2f mi", miles)
        } else {
            return meters < 1000 ? "\(Int(meters)) m" : String(format: "%.2f km", meters / 1000)
        }
    }

    private func formattedArrivalTime(secondsFromNow: Double) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: Date().addingTimeInterval(secondsFromNow))
    }
}

// MARK: - Exact GTA VI Radar Overlay (Border, 1.68 mi, Orbiting N, Orbiting Pink Blip, Player Arrow)
struct GTARadarOverlay: View {
    let distanceText: String?
    let heading: Double
    let destinationBearing: Double?
    let showPlayerArrow: Bool
    let showBorder: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack {
                // Crisp translucent white rounded radar border
                if showBorder {
                    RoundedRectangle(cornerRadius: 22)
                        .stroke(Color.white.opacity(0.65), lineWidth: 1.6)
                }

                // Top-left GTA outlined distance readout (e.g., "1.68 mi")
                if let dist = distanceText {
                    VStack {
                        HStack {
                            OutlinedGTAText(text: dist)
                                .padding(.top, 16)
                                .padding(.leading, 18)
                            Spacer()
                        }
                        Spacer()
                    }
                }

                // Player black circle + white chevron in lower-center
                if showPlayerArrow {
                    ZStack {
                        Circle()
                            .fill(Color.black)
                            .frame(width: 28, height: 28)
                            .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                        Image(systemName: "location.north.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .offset(y: -1)
                    }
                    .position(x: w / 2, y: h * 0.72)
                }

                // Orbiting North ("N") badge along the radar border
                let northAngle = -heading
                let northPos = perimeterPoint(angleDegrees: northAngle, width: w, height: h)
                ZStack {
                    Circle()
                        .fill(Color.black)
                        .frame(width: 22, height: 22)
                    Text("N")
                        .font(.system(size: 12, weight: .black))
                        .foregroundColor(.white)
                }
                .position(northPos)

                // Orbiting Hot-Pink Waypoint Blip along the radar border
                if let bearing = destinationBearing {
                    let relativeAngle = bearing - heading
                    let blipPos = perimeterPoint(angleDegrees: relativeAngle, width: w, height: h)
                    Circle()
                        .fill(Color(red: 1.0, green: 0.25, blue: 0.68))
                        .frame(width: 20, height: 20)
                        .overlay(Circle().stroke(Color.black, lineWidth: 1.8))
                        .position(blipPos)
                }
            }
        }
    }

    /// Projects a relative bearing (0° = straight up) onto the perimeter of the radar frame
    private func perimeterPoint(angleDegrees: Double, width: CGFloat, height: CGFloat) -> CGPoint {
        let rad = angleDegrees * .pi / 180.0
        let dx = sin(rad)
        let dy = -cos(rad)

        let halfW = (width / 2.0) - 2
        let halfH = (height / 2.0) - 2

        let scaleX = abs(dx) > 0.0001 ? halfW / abs(dx) : .greatestFiniteMagnitude
        let scaleY = abs(dy) > 0.0001 ? halfH / abs(dy) : .greatestFiniteMagnitude
        let scale = min(scaleX, scaleY)

        return CGPoint(
            x: (width / 2.0) + dx * scale,
            y: (height / 2.0) + dy * scale
        )
    }
}

struct OutlinedGTAText: View {
    let text: String

    var body: some View {
        ZStack {
            Text(text).offset(x: 1.5, y: 1.5).foregroundColor(.black)
            Text(text).offset(x: -1.5, y: -1.5).foregroundColor(.black)
            Text(text).offset(x: -1.5, y: 1.5).foregroundColor(.black)
            Text(text).offset(x: 1.5, y: -1.5).foregroundColor(.black)
            Text(text).foregroundColor(.white)
        }
        .font(.system(size: 24, weight: .heavy, design: .rounded))
        .monospacedDigit()
    }
}

// MARK: - Live Bristol Bus Departures Sheet
struct BristolBusSheet: View {
    let stops: [NearbyBusStop]
    let isLoading: Bool
    let onRefresh: () -> Void
    let onRouteToStop: (NearbyBusStop) -> Void

    var body: some View {
        NavigationView {
            List {
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView("Checking live Bristol bus times...")
                        Spacer()
                    }
                } else if stops.isEmpty {
                    Text("No nearby bus stops found. Make sure location access is enabled.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(stops) { stop in
                        Section {
                            if stop.departures.isEmpty {
                                Text("No upcoming departures right now")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(stop.departures) { dep in
                                    HStack {
                                        Text(dep.routeShortName)
                                            .font(.subheadline.bold())
                                            .frame(minWidth: 36)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 4)
                                            .background(Color(red: 1.0, green: 0.25, blue: 0.68))
                                            .foregroundColor(.white)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(dep.headsign)
                                                .font(.subheadline.bold())
                                                .lineLimit(1)
                                            if dep.isRealTime {
                                                Text("Live tracking")
                                                    .font(.caption2)
                                                    .foregroundColor(.green)
                                            }
                                        }

                                        Spacer()

                                        Text(dep.minutesAwayText)
                                            .font(.subheadline.monospacedDigit().bold())
                                            .foregroundColor(dep.isRealTime ? .green : .primary)
                                    }
                                }
                            }
                        } header: {
                            HStack {
                                Text("\(stop.name) (\(Int(stop.distanceMeters))m)")
                                Spacer()
                                Button("Walk here") {
                                    onRouteToStop(stop)
                                }
                                .font(.caption.bold())
                            }
                        }
                    }
                }
            }
            .navigationTitle("Nearby Bristol Buses")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: onRefresh) {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
    }
}
