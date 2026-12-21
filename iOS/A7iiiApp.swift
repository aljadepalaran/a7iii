import SwiftUI

enum Screen { case liveView, cameraRemote, importPhotos }

/// Menu first; each screen connects to the camera only when it opens, and disconnects when it closes.
@main
struct A7iiiApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                List {
                    NavigationLink(value: Screen.liveView) { Label("Live View", systemImage: "camera.viewfinder") }
                    NavigationLink(value: Screen.cameraRemote) { Label("Camera Remote", systemImage: "camera.badge.ellipsis") }
                    NavigationLink(value: Screen.importPhotos) { Label("Import Photos", systemImage: "square.and.arrow.down") }
                }
                .navigationTitle("A7iii")
                .navigationDestination(for: Screen.self) { screen in
                    switch screen {
                    case .liveView: LiveView()
                    case .cameraRemote:
                        ContentUnavailableView("Under Construction", systemImage: "hammer",
                                               description: Text("Camera Remote isn't ready yet."))
                            .navigationTitle("Camera Remote")
                    case .importPhotos: ImportView()
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
    }
}

/// Live view: looks for the camera on USB or on the camera's Wi-Fi, then shows its live view and settings.
struct LiveView: View {
    @State private var model = LiveViewModel()

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            if let problem = model.problem {
                ContentUnavailableView("Wrong USB mode", systemImage: "cable.connector", description: Text(problem))
            } else if model.notFound {
                NoCameraView()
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
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("No camera connected")
                .font(.title2.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Connect the camera, either:")
                Text("• **USB:** plug in the cable and set the camera's USB Connection to PC Remote.")
                Text("• **Wi-Fi:** turn on the camera's PC Remote over Wi-Fi Direct, then join the camera's network in Settings → Wi-Fi. The first time, approve this device on the camera.")
            }
            Text("2. Go back and open Live View again.")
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
    private let camera = SonyCamera()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        camera.onStatus = { [weak self] in self?.status = $0 }
        camera.onFrame = { [weak self] in self?.image = $0 }
        camera.onNotFound = { [weak self] in self?.notFound = true }
        camera.onWrongMode = { [weak self] in self?.problem = $0 }
        camera.start()
    }

    func stop() { camera.stop() }
}
