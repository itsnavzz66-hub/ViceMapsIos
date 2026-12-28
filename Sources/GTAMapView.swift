import SwiftUI
import MapLibre
import CoreLocation

struct GTAMapView: UIViewRepresentable {
    var userLocation: CLLocation?
    var heading: CLLocationDirection
    var routeCoordinates: [CLLocationCoordinate2D]
    var destination: CLLocationCoordinate2D?
    @Binding var isFollowingUser: Bool
    var is3DMode: Bool
    var onLongPress: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> MLNMapView {
        let styleURL = Bundle.main.url(forResource: "gta6_style", withExtension: "json")
        let mapView = MLNMapView(frame: .zero, styleURL: styleURL)
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = true
        mapView.compassView.isHidden = true
        mapView.logoView.isHidden = true
        mapView.attributionButton.tintColor = UIColor.white.withAlphaComponent(0.5)
        mapView.tintColor = UIColor(red: 0.0, green: 0.96, blue: 1.0, alpha: 1.0) // Neon cyan user puck

        // Default center until GPS locks
        let initialCamera = MLNMapCamera(
            lookingAtCenter: CLLocationCoordinate2D(latitude: 51.4545, longitude: -2.5879),
            altitude: 1200,
            pitch: 55,
            heading: 0
        )
        mapView.setCamera(initialCamera, animated: false)

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.5
        mapView.addGestureRecognizer(longPress)

        return mapView
    }

    func updateUIView(_ mapView: MLNMapView, context: Context) {
        context.coordinator.parent = self

        // Update route line if style is loaded
        if let style = mapView.style {
            context.coordinator.updateRoute(on: style, coordinates: routeCoordinates)
        }

        // Update destination pin
        context.coordinator.updateDestinationPin(on: mapView, destination: destination)

        // Follow user camera
        if isFollowingUser, let loc = userLocation {
            let camera = MLNMapCamera(
                lookingAtCenter: loc.coordinate,
                altitude: is3DMode ? 320 : 900,
                pitch: is3DMode ? 58 : 0,
                heading: is3DMode ? heading : 0
            )
            mapView.setCamera(camera, withDuration: 0.45, animationTimingFunction: nil)
        }
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var parent: GTAMapView
        private var currentAnnotation: MLNPointAnnotation?

        init(_ parent: GTAMapView) {
            self.parent = parent
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            updateRoute(on: style, coordinates: parent.routeCoordinates)
        }

        func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            if reason.contains(.gesturePan) || reason.contains(.gesturePinch) {
                DispatchQueue.main.async {
                    if self.parent.isFollowingUser {
                        self.parent.isFollowingUser = false
                    }
                }
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let mapView = gesture.view as? MLNMapView else { return }
            let point = gesture.location(in: mapView)
            let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.impactOccurred()
            parent.onLongPress(coordinate)
        }

        func updateRoute(on style: MLNStyle, coordinates: [CLLocationCoordinate2D]) {
            let shape: MLNShape
            if coordinates.count >= 2 {
                var mutableCoords = coordinates
                shape = MLNPolylineFeature(coordinates: &mutableCoords, count: UInt(mutableCoords.count))
            } else {
                shape = MLNShapeCollection(shapes: [])
            }

            if let source = style.source(withIdentifier: "route-source") as? MLNShapeSource {
                source.shape = shape
            } else {
                let source = MLNShapeSource(identifier: "route-source", shape: shape, options: nil)
                style.addSource(source)

                // Outer Vice City neon glow
                let glowLayer = MLNLineStyleLayer(identifier: "route-glow", source: source)
                glowLayer.lineColor = NSExpression(forConstantValue: UIColor(red: 1.0, green: 0.12, blue: 0.62, alpha: 0.45))
                glowLayer.lineWidth = NSExpression(forConstantValue: 14.0)
                glowLayer.lineCap = NSExpression(forConstantValue: "round")
                glowLayer.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(glowLayer)

                // Core bright neon magenta route line
                let lineLayer = MLNLineStyleLayer(identifier: "route-line", source: source)
                lineLayer.lineColor = NSExpression(forConstantValue: UIColor(red: 1.0, green: 0.35, blue: 0.85, alpha: 1.0))
                lineLayer.lineWidth = NSExpression(forConstantValue: 6.0)
                lineLayer.lineCap = NSExpression(forConstantValue: "round")
                lineLayer.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(lineLayer)
            }
        }

        func updateDestinationPin(on mapView: MLNMapView, destination: CLLocationCoordinate2D?) {
            if let existing = currentAnnotation {
                if let dest = destination,
                   existing.coordinate.latitude == dest.latitude,
                   existing.coordinate.longitude == dest.longitude {
                    return
                }
                mapView.removeAnnotation(existing)
                currentAnnotation = nil
            }

            if let dest = destination {
                let pin = MLNPointAnnotation()
                pin.coordinate = dest
                pin.title = "Waypoint"
                mapView.addAnnotation(pin)
                currentAnnotation = pin
            }
        }
    }
}
