import Foundation
import Combine
import CoreLocation
import MapKit
import UserNotifications

@MainActor
final class NavigationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let alertThresholdMeters: CLLocationDistance = 120
    private let arrivalThresholdMeters: CLLocationDistance = 40

    private let offRouteThresholdMeters: CLLocationDistance = 60
    private let requiredOffRouteHits = 3
    private let rerouteCooldownSeconds: TimeInterval = 15

    private let locationManager = CLLocationManager()
    private var steps: [NavStep] = []
    private var routeCoordinates: [CLLocationCoordinate2D] = []
    private var nextStepIndex: Int = 1
    private var currentLocation: CLLocation?
    private var destinationItem: MKMapItem?
    private var activeMode: TravelMode = .automobile
    private var activeDirections: MKDirections?
    private var rerouteTask: Task<Void, Never>?
    private var offRouteHitCount = 0
    private var lastRerouteDate: Date = .distantPast

    @Published var isNavigating = false
    @Published var isRerouting = false
    @Published var statusMessage = "Siap digunakan (MapKit)."
    @Published var destinationName = "-"
    @Published var nextInstructionText = "-"
    @Published var distanceToNextText = "-"
    @Published var offRouteDistanceText = "-"
    @Published var routePolyline: MKPolyline?
    @Published var destinationCoordinate: CLLocationCoordinate2D?
    @Published var routeVersion = 0
    @Published var lastUpdateWasReroute = false

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = 10
        locationManager.pausesLocationUpdatesAutomatically = false
    }

    func requestPermissions() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error {
                print("Izin notifikasi error: \(error.localizedDescription)")
            }
            print("Izin notifikasi: \(granted)")
        }
        locationManager.requestAlwaysAuthorization()
        locationManager.startUpdatingLocation()
    }

    func sendTestNotification() {
        pushBandNotification(
            id: "bandnav-test-\(UUID().uuidString)",
            title: "↰ 120 m • Tes Navigasi",
            body: "Belok kiri ke Jalan Utama. Jika tampil di Band 11, konfigurasi berhasil!"
        )
        statusMessage = "Notifikasi tes dikirim. Cek iPhone dan Huawei Band 11."
    }

    func startNavigation(to destinationQuery: String, mode: TravelMode) async {
        let trimmed = destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            statusMessage = "Masukkan alamat atau nama tempat tujuan dulu."
            return
        }
        guard let origin = currentLocation else {
            statusMessage = "Menunggu sinyal GPS... pastikan izin lokasi aktif."
            locationManager.startUpdatingLocation()
            return
        }

        rerouteTask?.cancel()
        rerouteTask = nil
        activeDirections?.cancel()
        offRouteHitCount = 0
        lastRerouteDate = .distantPast
        isRerouting = false
        activeMode = mode

        statusMessage = "Mencari lokasi & rute via Apple MapKit..."

        do {
            let item = try await searchDestination(query: trimmed, near: origin.coordinate)
            destinationItem = item
            destinationName = item.name ?? trimmed

            let calculated = try await calculateRoute(to: item, mode: mode)
            isNavigating = true
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.startUpdatingLocation()

            applyRoute(calculated, isReroute: false)
            evaluateProgress(at: origin)
        } catch {
            isNavigating = false
            destinationItem = nil
            destinationName = "-"
            routePolyline = nil
            destinationCoordinate = nil
            statusMessage = "Gagal menghitung rute: \(error.localizedDescription)"
        }
    }

    func stopNavigation() {
        rerouteTask?.cancel()
        rerouteTask = nil
        activeDirections?.cancel()
        activeDirections = nil

        isNavigating = false
        isRerouting = false
        offRouteHitCount = 0
        steps = []
        routeCoordinates = []
        routePolyline = nil
        destinationCoordinate = nil
        destinationItem = nil
        nextStepIndex = 1
        lastUpdateWasReroute = false

        locationManager.allowsBackgroundLocationUpdates = false
        destinationName = "-"
        nextInstructionText = "-"
        distanceToNextText = "-"
        offRouteDistanceText = "-"
        statusMessage = "Navigasi dihentikan."
    }

    private struct CalculatedRoute {
        let route: MKRoute
        let polylineCoordinates: [CLLocationCoordinate2D]
        let steps: [NavStep]
        let destinationCoordinate: CLLocationCoordinate2D?
    }

    private func searchDestination(query: String, near origin: CLLocationCoordinate2D) async throws -> MKMapItem {
        let searchRequest = MKLocalSearch.Request()
        searchRequest.naturalLanguageQuery = query
        searchRequest.region = MKCoordinateRegion(
            center: origin,
            latitudinalMeters: 50_000,
            longitudinalMeters: 50_000
        )

        let search = MKLocalSearch(request: searchRequest)
        let response = try await search.start()
        guard let item = response.mapItems.first else {
            throw NSError(
                domain: "BandNavMapKit",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Lokasi tujuan tidak ditemukan di Apple Maps."]
            )
        }
        return item
    }

    private func calculateRoute(to destination: MKMapItem, mode: TravelMode) async throws -> CalculatedRoute {
        activeDirections?.cancel()

        let directionsRequest = MKDirections.Request()
        directionsRequest.source = MKMapItem.forCurrentLocation()
        directionsRequest.destination = destination
        directionsRequest.transportType = mode.mkTransportType
        directionsRequest.requestsAlternateRoutes = false

        let directions = MKDirections(request: directionsRequest)
        activeDirections = directions
        defer {
            if activeDirections === directions {
                activeDirections = nil
            }
        }

        let routeResponse = try await directions.calculate()
        guard let route = routeResponse.routes.first else {
            throw NSError(
                domain: "BandNavMapKit",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Rute tidak tersedia untuk tujuan ini."]
            )
        }

        let polylineCoords = extractCoordinates(from: route.polyline)
        let parsedSteps: [NavStep] = route.steps.compactMap { step in
            let text = step.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let points = endpoints(of: step.polyline) else {
                return nil
            }
            return NavStep(
                instruction: text,
                startCoordinate: points.start,
                endCoordinate: points.end,
                distanceMeters: step.distance,
                maneuverIcon: maneuverSymbol(for: text)
            )
        }

        guard !parsedSteps.isEmpty else {
            throw NSError(
                domain: "BandNavMapKit",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Rute ditemukan, tetapi langkah navigasi kosong."]
            )
        }

        return CalculatedRoute(
            route: route,
            polylineCoordinates: polylineCoords,
            steps: parsedSteps,
            destinationCoordinate: polylineCoords.last ?? parsedSteps.last?.endCoordinate
        )
    }

    private func applyRoute(_ calculated: CalculatedRoute, isReroute: Bool) {
        steps = calculated.steps
        routeCoordinates = calculated.polylineCoordinates
        routePolyline = calculated.route.polyline
        destinationCoordinate = calculated.destinationCoordinate
        nextStepIndex = 1
        offRouteHitCount = 0
        lastUpdateWasReroute = isReroute
        routeVersion += 1

        let first = calculated.steps[0]
        let kmText = String(format: "%.1f km", calculated.route.distance / 1000)

        if isReroute {
            pushBandNotification(
                id: "bandnav-r\(routeVersion)-reroute",
                title: "↻ Rute Diperbarui (\(kmText))",
                body: "\(first.maneuverIcon) \(first.instruction)"
            )
            statusMessage = "Rute baru aktif (\(kmText), \(calculated.steps.count) langkah)."
        } else {
            pushBandNotification(
                id: "bandnav-r\(routeVersion)-step-0",
                title: "\(first.maneuverIcon) Mulai Navigasi",
                body: first.instruction
            )
            statusMessage = "Navigasi aktif (\(kmText), \(calculated.steps.count) langkah). Layar boleh dikunci."
        }

        nextInstructionText = "\(first.maneuverIcon) \(first.instruction)"
        distanceToNextText = "-"
        offRouteDistanceText = "0 m"
    }

    private func evaluateProgress(at location: CLLocation) {
        guard isNavigating else { return }

        if nextStepIndex >= steps.count, let last = steps.last {
            let dest = CLLocation(
                latitude: last.endCoordinate.latitude,
                longitude: last.endCoordinate.longitude
            )
            let dist = location.distance(from: dest)
            distanceToNextText = "\(Int(dist.rounded())) m"

            if dist <= arrivalThresholdMeters {
                pushBandNotification(
                    id: "bandnav-r\(routeVersion)-arrived",
                    title: "🏁 Tiba di Tujuan",
                    body: "Kamu sudah sampai di \(destinationName)."
                )
                stopNavigation()
                return
            }
        }

        if !routeCoordinates.isEmpty {
            let deviation = distanceToPolyline(from: location, coordinates: routeCoordinates)
            offRouteDistanceText = "\(Int(deviation.rounded())) m"

            if deviation > offRouteThresholdMeters {
                offRouteHitCount += 1
                if offRouteHitCount >= requiredOffRouteHits {
                    triggerRerouteIfAllowed()
                }
            } else {
                offRouteHitCount = 0
            }
        }

        guard !isRerouting else { return }

        if nextStepIndex < steps.count {
            let step = steps[nextStepIndex]
            let target = CLLocation(
                latitude: step.startCoordinate.latitude,
                longitude: step.startCoordinate.longitude
            )
            let dist = location.distance(from: target)
            let distRounded = Int(dist.rounded())

            distanceToNextText = "\(distRounded) m"
            nextInstructionText = "\(step.maneuverIcon) \(step.instruction)"

            if dist <= alertThresholdMeters {
                pushBandNotification(
                    id: "bandnav-r\(routeVersion)-step-\(nextStepIndex)",
                    title: "\(step.maneuverIcon) \(distRounded) m lagi",
                    body: step.instruction
                )
                nextStepIndex += 1
            }
        }
    }

    private func triggerRerouteIfAllowed() {
        guard isNavigating, !isRerouting, let destination = destinationItem else { return }
        guard Date().timeIntervalSince(lastRerouteDate) >= rerouteCooldownSeconds else { return }

        isRerouting = true
        lastRerouteDate = Date()
        offRouteHitCount = 0
        statusMessage = "Keluar jalur — menghitung ulang rute..."

        let mode = activeMode
        rerouteTask = Task { [weak self] in
            guard let self else { return }
            do {
                let calculated = try await self.calculateRoute(to: destination, mode: mode)
                guard !Task.isCancelled, self.isNavigating else { return }
                self.applyRoute(calculated, isReroute: true)
            } catch {
                guard !Task.isCancelled, self.isNavigating else { return }
                self.statusMessage = "Gagal hitung ulang rute: \(error.localizedDescription)"
            }
            self.isRerouting = false
            self.rerouteTask = nil
        }
    }

    private func extractCoordinates(from polyline: MKPolyline) -> [CLLocationCoordinate2D] {
        let count = polyline.pointCount
        guard count > 0 else { return [] }
        let points = polyline.points()
        return (0..<count).map { points[$0].coordinate }
    }

    private func endpoints(of polyline: MKPolyline) -> (start: CLLocationCoordinate2D, end: CLLocationCoordinate2D)? {
        let count = polyline.pointCount
        guard count > 0 else { return nil }
        let points = polyline.points()
        return (points[0].coordinate, points[count - 1].coordinate)
    }

    private func distanceToPolyline(
        from location: CLLocation,
        coordinates: [CLLocationCoordinate2D]
    ) -> CLLocationDistance {
        guard let first = coordinates.first else { return .greatestFiniteMagnitude }
        if coordinates.count == 1 {
            return location.distance(from: CLLocation(latitude: first.latitude, longitude: first.longitude))
        }

        var minDistance = CLLocationDistance.greatestFiniteMagnitude
        for i in 0..<(coordinates.count - 1) {
            let d = distanceToSegment(
                from: location,
                segmentStart: coordinates[i],
                segmentEnd: coordinates[i + 1]
            )
            if d < minDistance {
                minDistance = d
            }
        }
        return minDistance
    }

    private func distanceToSegment(
        from location: CLLocation,
        segmentStart start: CLLocationCoordinate2D,
        segmentEnd end: CLLocationCoordinate2D
    ) -> CLLocationDistance {
        let origin = location.coordinate
        let cosLat = cos(origin.latitude * .pi / 180)

        let ax = (start.longitude - origin.longitude) * cosLat
        let ay = start.latitude - origin.latitude
        let bx = (end.longitude - origin.longitude) * cosLat
        let by = end.latitude - origin.latitude

        let dx = bx - ax
        let dy = by - ay
        let lenSq = dx * dx + dy * dy

        let closest: CLLocationCoordinate2D
        if lenSq == 0 {
            closest = start
        } else {
            let t = max(0, min(1, -(ax * dx + ay * dy) / lenSq))
            closest = CLLocationCoordinate2D(
                latitude: start.latitude + t * (end.latitude - start.latitude),
                longitude: start.longitude + t * (end.longitude - start.longitude)
            )
        }
        return location.distance(from: CLLocation(latitude: closest.latitude, longitude: closest.longitude))
    }

    private func pushBandNotification(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                print("Gagal kirim notifikasi: \(error.localizedDescription)")
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in
            self.currentLocation = latest
            self.evaluateProgress(at: latest)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.statusMessage = "GPS error: \(error.localizedDescription)"
        }
    }
}
