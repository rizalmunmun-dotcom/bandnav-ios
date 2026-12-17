import SwiftUI
import MapKit

struct ContentView: View {
    @StateObject private var nav = NavigationManager()
    @State private var destination = ""
    @State private var selectedMode: TravelMode = .automobile
    @State private var cameraPosition: MapCameraPosition = .userLocation(fallback: .automatic)

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Map(position: $cameraPosition) {
                    UserAnnotation()

                    if let polyline = nav.routePolyline {
                        MapPolyline(polyline)
                            .stroke(
                                .blue,
                                style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
                            )
                    }

                    if let destCoord = nav.destinationCoordinate {
                        Marker(nav.destinationName, coordinate: destCoord)
                            .tint(.red)
                    }
                }
                .mapStyle(.standard)
                .mapControls {
                    MapUserLocationButton()
                    MapCompass()
                }
                .safeAreaInset(edge: .top) {
                    if nav.isNavigating {
                        VStack(spacing: 6) {
                            HStack(spacing: 10) {
                                Text(nav.nextInstructionText)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(nav.distanceToNextText)
                                    .font(.headline.monospacedDigit())
                            }
                            if nav.isRerouting {
                                Label(
                                    "Keluar jalur — menghitung ulang rute...",
                                    systemImage: "arrow.triangle.2.circlepath"
                                )
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let polyline = nav.routePolyline {
                        Button {
                            withAnimation {
                                cameraPosition = .rect(paddedRect(for: polyline))
                            }
                        } label: {
                            Image(systemName: "map")
                                .font(.body.weight(.semibold))
                                .padding(10)
                                .background(.regularMaterial, in: Circle())
                        }
                        .accessibilityLabel("Tampilkan seluruh rute")
                        .padding(12)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Form {
                    Section("Tujuan") {
                        TextField("Contoh: Stasiun Gambir, Jakarta", text: $destination)
                            .autocorrectionDisabled()
                            .submitLabel(.done)

                        Picker("Moda", selection: $selectedMode) {
                            ForEach(TravelMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Section("Kontrol") {
                        if nav.isNavigating {
                            Button("Hentikan Navigasi", role: .destructive) {
                                nav.stopNavigation()
                            }
                        } else {
                            Button("Mulai Navigasi ke Band") {
                                Task {
                                    await nav.startNavigation(to: destination, mode: selectedMode)
                                }
                            }
                            .bold()
                        }

                        Button("Tes Notifikasi ke Band 11") {
                            nav.sendTestNotification()
                        }
                    }

                    Section("Status") {
                        LabeledContent("Info", value: nav.statusMessage)
                        if nav.isNavigating {
                            LabeledContent("Tujuan", value: nav.destinationName)
                            LabeledContent("Belokan", value: nav.distanceToNextText)
                            LabeledContent("Dari Jalur", value: nav.offRouteDistanceText)
                        }
                    }
                }
                .frame(maxHeight: 340)
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("BandNav")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                nav.requestPermissions()
            }
            .onChange(of: nav.routeVersion) { _, _ in
                guard !nav.lastUpdateWasReroute, let polyline = nav.routePolyline else { return }
                withAnimation {
                    cameraPosition = .rect(paddedRect(for: polyline))
                }
            }
        }
    }

    private func paddedRect(for polyline: MKPolyline) -> MKMapRect {
        let rect = polyline.boundingMapRect
        let padX = max(rect.size.width * 0.2, 400)
        let padY = max(rect.size.height * 0.2, 400)
        return rect.insetBy(dx: -padX, dy: -padY)
    }
}
