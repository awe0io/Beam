import BeamCore
import MapKit
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// “发送位置”：地图上看自己在哪，下面写地址和误差，一颗按钮发出去。只发现在这一个点，不实时共享。
struct LocationShareView: View {
    /// 返回 nil 是发出去了，否则是一句给人看的原因。
    let onSend: @MainActor (SharedLocation, Double) async -> String?
    let onDone: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var finder = LocationFinder()
    @State private var camera: MapCameraPosition = .automatic
    @State private var isSending = false
    @State private var error: String?

    var body: some View {
        content
            .navigationTitle("发送位置")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .topNotice(String(localized: "没成功"), message: $error)
            .onAppear { finder.start() }
            .onDisappear { finder.stop() }
            .onChange(of: finder.fix) { old, fix in
                guard let fix else { return }
                let center = CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)
                let span = max(400, fix.accuracy * 4)
                let region = MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span)
                withAnimation(old == nil ? nil : .easeOut(duration: 0.3)) { camera = .region(region) }
            }
    }

    @ViewBuilder private var content: some View {
        if finder.isDenied {
            ContentUnavailableView {
                Label("没有位置权限", systemImage: "location.slash")
            } description: {
                Text("在系统设置里允许 Beam 使用位置，才能发送现在的位置。只在打开这一页时定位。")
            } actions: {
                Button("去设置") { if let url = Self.settingsURL { openURL(url) } }
                    .secondaryCapsule()
            }
        } else {
            Map(position: $camera) { UserAnnotation() }
                .mapControlVisibility(.hidden)
                .safeAreaInset(edge: .bottom, spacing: 0) { panel }
        }
    }

    private var panel: some View {
        VStack(spacing: 14) {
            VStack(spacing: 3) {
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.beamSecondary)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            Button(action: send) {
                OnboardingButtonLabel(title: String(localized: "发送位置"), isWorking: isSending)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .disabled(!finder.isSettled || isSending)
            .accessibilityIdentifier("location-send")
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(Color.beamSurface)
    }

    private var title: String {
        if finder.hasFailed { return String(localized: "定不到位置") }
        guard finder.isSettled else { return String(localized: "正在定位…") }
        return finder.place ?? String(localized: "我的位置")
    }

    private var detail: String {
        if finder.hasFailed { return String(localized: "到窗边或者室外再试试") }
        guard let fix = finder.fix else { return String(localized: "只发现在这一个点，不会一直共享") }
        return String(localized: "误差约 \(Int(fix.accuracy.rounded(.up))) 米")
    }

    private func send() {
        guard let fix = finder.fix, !isSending else { return }
        isSending = true
        let location = SharedLocation(latitude: fix.latitude, longitude: fix.longitude, title: finder.place)
        Task {
            defer { isSending = false }
            if let message = await onSend(location, fix.accuracy) { error = message } else { onDone() }
        }
    }

    private static var settingsURL: URL? {
        #if os(iOS)
        URL(string: UIApplication.openSettingsURLString)
        #else
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        #endif
    }
}
