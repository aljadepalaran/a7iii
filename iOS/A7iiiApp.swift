import SwiftUI

enum Screen { case liveView, cameraRemote, importPhotos }

/// Menu first; each screen connects to the camera only when it opens, and disconnects when it closes.
@main
struct A7iiiApp: App {
    var body: some Scene {
        WindowGroup {
            MenuView()
                .preferredColorScheme(.dark)
        }
    }
}

struct MenuView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        NavigationStack {
            Group {
                // Both are regular only on iPad-sized windows; large iPhones in landscape are compact vertically.
                if horizontalSizeClass == .regular && verticalSizeClass == .regular {
                    largeMenu
                } else {
                    List {
                        Section { links } header: {
                            // Smaller in landscape, so the menu still fits below it.
                            logo(width: verticalSizeClass == .compact ? 96 : 160)
                                .frame(maxWidth: .infinity)
                                .padding(.top, verticalSizeClass == .compact ? 0 : 48)
                                .padding(.bottom, verticalSizeClass == .compact ? 16 : 48)
                        }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationTitle("A7iii")
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .liveView: LiveView()
                case .cameraRemote: CameraRemoteView()
                case .importPhotos: ImportView()
                }
            }
        }
    }

    @ViewBuilder private var links: some View {
        NavigationLink(value: Screen.liveView) { Label("Live View", systemImage: "camera.viewfinder") }
        NavigationLink(value: Screen.cameraRemote) { Label("Camera Remote", systemImage: "camera.badge.ellipsis") }
        NavigationLink(value: Screen.importPhotos) { Label("Import Photos", systemImage: "square.and.arrow.down") }
    }

    /// The logo and menu are centered together, so the menu sits a little below the middle. Scrolls if large text doesn't fit.
    private var largeMenu: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 64) {
                    logo(width: 220)
                    VStack(spacing: 16) { links }
                        .labelStyle(MenuLabelStyle())
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 16))
                        .padding(24)
                        .frame(maxWidth: 480)
                        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 32))
                }
                .padding(32)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func logo(width: CGFloat) -> some View {
        Image("Logo")
            .resizable()
            .scaledToFit()
            .frame(width: width)
            .clipShape(.rect(cornerRadius: width * 0.22))
            .accessibilityLabel("A7 III")
    }
}

/// Fixed-width icons, so the titles line up across the buttons.
struct MenuLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            configuration.icon.foregroundStyle(.tint).frame(width: 40)
            configuration.title.foregroundStyle(.white)
            Spacer()
        }
        .font(.title3)
        .padding(.vertical, 12)
    }
}

/// Live view: looks for the camera on USB or on the camera's Wi-Fi, then shows its live view and settings.
struct LiveView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var model = LiveViewModel()

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            if horizontalSizeClass == .regular && verticalSizeClass == .regular {  // iPad, same check as the menu
                LivePreviewView(model: model)
            } else if let problem = model.problem {
                ContentUnavailableView("Wrong USB mode", systemImage: "cable.connector", description: Text(problem))
            } else if model.notFound {
                NoCameraView(message: model.status)
            } else {
                if let image = model.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: .infinity)
                        .accessibilityLabel("Camera live view")
                }
                HStack {
                    Text(model.status)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
                    // shortcut: photos-redirect:// is Photos' undocumented URL scheme; drop the button if it stops working.
                    Link(destination: URL(string: "photos-redirect://")!) {
                        Label("Open Photos", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
        }
        .navigationTitle("Live View")
        .navigationBarTitleDisplayMode(.inline)
        .persistentSystemOverlays(.hidden)
        .task { model.start() }
        .onDisappear { model.stop() }
    }
}

struct NoCameraView: View {
    let message: String  // what went wrong

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("No camera connected")
                .font(.title2.bold())
            Text(message).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Connect the camera, either:")
                Text("• **USB:** plug in the cable and set the camera's USB Connection to PC Remote.")
                Text("• **Wi-Fi:** turn on the camera's PC Remote over Wi-Fi Direct, then join the camera's network in Settings → Wi-Fi. The first time, approve this device on the camera.")
            }
            Text("2. Go back and open this screen again.")
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: 520, maxHeight: .infinity)
    }
}

@MainActor @Observable
final class LiveViewModel {
    var image: UIImage?
    var status = ""
    var notFound = false
    var problem: String?
    var props: [UInt16: PropInfo] = [:]  // empty until the camera is connected
    private let camera = SonyCamera()
    private var started = false

    var connected: Bool { !props.isEmpty }
    func value(_ code: UInt16) -> Int64? { props[code]?.value }
    func text(_ code: UInt16) -> String { value(code).map { valueText(code, $0) } ?? "--" }

    /// Stops over or under the camera's metering. nil if it doesn't say, e.g. in M with a fixed ISO on the A7 III.
    var ev: Double? {
        if let metered = value(0xD1B5) { return Double(metered) / 1000 }  // Metered Manual Level
        if value(0x500E) == 1, let iso = value(0xD21E), iso & 0xFFFFFF != 0xFFFFFF { return nil }
        return value(0x5010).map { Double($0) / 1000 }
    }

    func start() {
        guard !started else { return }
        started = true
        camera.onStatus = { [weak self] in self?.status = $0 }
        camera.onFrame = { [weak self] in self?.image = $0 }
        camera.onProps = { [weak self] in self?.props = $0 }
        camera.onNotFound = { [weak self] in self?.notFound = true }
        camera.onWrongMode = { [weak self] in self?.problem = $0 }
        camera.start()
    }

    func stop() { camera.stop() }

    // Camera Remote
    func set(_ code: UInt16, to value: Int64) { camera.set(code, to: value) }
    func shoot() { camera.shoot() }
    var canSetFocusPoint: Bool { !props.isEmpty && camera.canSetFocusPoint }
    func setFocusPoint(_ point: UnitPoint) { camera.setFocusPoint(x: point.x, y: point.y) }
}
