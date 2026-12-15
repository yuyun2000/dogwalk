import DogWalkCore
import MapKit
import SwiftUI

/// 可复用的温暖「家」地图标记组件（用于足迹地图、遛狗实况地图与设置页常住地预览）。
struct HomeMapPinView: View {
    var compact: Bool = false

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle()
                    .fill(Color.orange)
                    .frame(width: compact ? 28 : 34, height: compact ? 28 : 34)
                    .shadow(color: .orange.opacity(0.35), radius: 5, y: 2)
                Circle()
                    .stroke(.white, lineWidth: 2.2)
                    .frame(width: compact ? 28 : 34, height: compact ? 28 : 34)
                Image(systemName: "house.fill")
                    .font(.system(size: compact ? 12 : 14, weight: .bold))
                    .foregroundStyle(.white)
            }
            if !compact {
                Text("家")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.orange, in: Capsule())
                    .overlay(Capsule().stroke(.white, lineWidth: 1))
            }
        }
        .accessibilityLabel("家的位置")
    }
}

/// 交互式地图选点页：拖动地图使中心「家」图标对准真实小区/门口，支持一键定位与自动反查地名。
struct HomeLocationPickerSheet: View {
    let initialCoordinate: GeoCoordinate?
    let initialLabel: String
    let onConfirm: (GeoCoordinate, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(WalkSessionManager.self) private var session
    @Environment(AppSettingsStore.self) private var settings
    @Environment(\.colorScheme) private var scheme

    @State private var camera: MapCameraPosition = .automatic
    @State private var pickedCoordinate: GeoCoordinate?
    @State private var resolvedLabel: String = ""
    @State private var customLabel: String = ""
    @State private var isGeocoding = false
    @State private var geocodeTask: Task<Void, Never>?

    var body: some View {
        let palette = DogWalkThemePalette.resolve(spec: settings.uiLayout, systemScheme: scheme)
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Map(position: $camera) {
                        UserAnnotation()
                    }
                    .mapStyle(.standard(elevation: .realistic))
                    .mapControls {
                        MapUserLocationButton()
                        MapCompass()
                        MapScaleView()
                    }
                    .onMapCameraChange(frequency: .onEnd) { ctx in
                        let wgs84 = ctx.region.center.mapDisplayToWGS84
                        guard wgs84.isValid else { return }
                        pickedCoordinate = wgs84
                        scheduleReverseGeocode(for: wgs84)
                    }

                    // 屏幕中心固定选点大头针
                    VStack(spacing: 0) {
                        HomeMapPinView()
                            .offset(y: -14)
                        Circle()
                            .fill(Color.orange.opacity(0.3))
                            .frame(width: 8, height: 8)
                    }
                    .allowsHitTesting(false)

                    // 顶部轻提示
                    VStack {
                        Text("拖动或缩放地图，把橙色「家」图标对准常住地位置")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // 底部确认区
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "mappin.and.ellipse")
                            .foregroundStyle(.orange)
                        if isGeocoding {
                            Text("正在识别地点名称…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(resolvedLabel.isEmpty ? "移动地图选择位置" : resolvedLabel)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        Spacer()
                        Button {
                            centerOnCurrentLocation()
                        } label: {
                            Label("定位到我", systemImage: "location.fill")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    TextField("自定义地点名称（留空使用识别地名）", text: $customLabel)
                        .textFieldStyle(.roundedBorder)

                    Button {
                        guard let coord = pickedCoordinate else { return }
                        let trimmed = customLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalLabel = trimmed.isEmpty ? (resolvedLabel.isEmpty ? "家" : resolvedLabel) : trimmed
                        onConfirm(coord, finalLabel)
                        dismiss()
                    } label: {
                        Text("确认将此处设为家")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(pickedCoordinate != nil ? palette.accent : palette.innerChip, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(pickedCoordinate != nil ? palette.onAccent : palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .disabled(pickedCoordinate == nil)
                }
                .padding(16)
                .background(palette.card)
            }
            .dogWalkPage()
            .navigationTitle("在地图上标注常住地")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                resolvedLabel = initialLabel
                if let home = initialCoordinate, home.isValid {
                    pickedCoordinate = home
                    camera = .region(MKCoordinateRegion(
                        center: home.mapDisplayCoordinate,
                        latitudinalMeters: 800,
                        longitudinalMeters: 800
                    ))
                } else if let loc = session.latestLocation {
                    let coord = GeoCoordinate(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
                    pickedCoordinate = coord
                    camera = .region(MKCoordinateRegion(
                        center: loc.coordinate.wgs84ToMapDisplay,
                        latitudinalMeters: 800,
                        longitudinalMeters: 800
                    ))
                    scheduleReverseGeocode(for: coord)
                } else {
                    session.requestCurrentLocationOnce()
                    camera = .userLocation(fallback: .automatic)
                }
            }
            .onChange(of: session.latestLocation) { _, newLoc in
                guard pickedCoordinate == nil, let loc = newLoc else { return }
                let coord = GeoCoordinate(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
                pickedCoordinate = coord
                withAnimation {
                    camera = .region(MKCoordinateRegion(
                        center: loc.coordinate.wgs84ToMapDisplay,
                        latitudinalMeters: 800,
                        longitudinalMeters: 800
                    ))
                }
                scheduleReverseGeocode(for: coord)
            }
            .onDisappear {
                geocodeTask?.cancel()
            }
        }
    }

    private func centerOnCurrentLocation() {
        session.requestCurrentLocationOnce()
        if let loc = session.latestLocation {
            let coord = GeoCoordinate(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
            pickedCoordinate = coord
            withAnimation {
                camera = .region(MKCoordinateRegion(
                    center: loc.coordinate.wgs84ToMapDisplay,
                    latitudinalMeters: 600,
                    longitudinalMeters: 600
                ))
            }
            scheduleReverseGeocode(for: coord)
        } else {
            withAnimation {
                camera = .userLocation(fallback: .automatic)
            }
        }
    }

    private func scheduleReverseGeocode(for coord: GeoCoordinate) {
        geocodeTask?.cancel()
        isGeocoding = true
        geocodeTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let label = await session.reverseGeocodeLabel(for: coord)
            guard !Task.isCancelled else { return }
            resolvedLabel = label
            isGeocoding = false
        }
    }
}
