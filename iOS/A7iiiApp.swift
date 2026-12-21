import SwiftUI

/// iOS live view: checks once at launch for the Sony camera on USB or on the camera's Wi-Fi, then shows its live view.
@main
struct A7iiiApp: App {
    @State private var model = LiveViewModel()

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()
                if model.notFound {
                    NoCameraView()
                } else {
                    if let image = model.image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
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
            .persistentSystemOverlays(.hidden)
            .task { model.start() }
        }
    }
}

struct NoCameraView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("No camera connected")
                .font(.title2.bold())
            Text("1. Close this app (swipe it away in the app switcher).")
            VStack(alignment: .leading, spacing: 6) {
                Text("2. Connect the camera, either:")
                Text("• **USB:** plug in the cable and set the camera's USB Connection to PC Remote.")
                Text("• **Wi-Fi:** turn on the camera's PC Remote over Wi-Fi Direct, then join the camera's network in Settings → Wi-Fi. The first time, approve this phone on the camera.")
            }
            Text("3. Open this app again.")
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
    private let camera = SonyCamera()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        camera.onStatus = { [weak self] in self?.status = $0 }
        camera.onFrame = { [weak self] in self?.image = $0 }
        camera.onNotFound = { [weak self] in self?.notFound = true }
        camera.start()
    }
}
