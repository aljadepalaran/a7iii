import SwiftUI

/// Live View on iPad: the camera's image with everything it reports around it. Read-only.
struct LivePreviewView: View {
    let model: LiveViewModel

    /// Always shown, "--" if the camera doesn't report it.
    private static let settings: [(title: String, code: UInt16)] = [
        ("Mode", 0x500E), ("Shutter", 0xD20D), ("Aperture", 0x5007), ("ISO", 0xD21E),
        ("Exposure comp.", 0x5010), ("Metering", 0x500B), ("Drive", 0x5013),
        ("Focus mode", 0x500A), ("Focus area", 0xD22C), ("White balance", 0x5005), ("Picture profile", 0xD23F),
        ("Aspect ratio", 0xD211), ("File format", 0x5004), ("Image size", 0xD203),
    ]
    /// Shown only if the camera reports them.
    private static let details: [(title: String, code: UInt16)] = [
        ("Focus", 0xD213), ("AE lock", 0xD217), ("Flash lock", 0xD21F), ("AWB lock", 0xD24E),
        ("Color temp.", 0xD20F), ("WB shift A–B", 0xD21C), ("WB shift G–M", 0xD210),
        ("DRO / HDR", 0xD201), ("Picture effect", 0xD21B), ("Flash", 0x500C), ("Flash comp.", 0xD200),
        ("Setting effect", 0xD231), ("Interval shooting", 0xD24F), ("Interval status", 0xD250), ("Movie", 0xD21D),
        ("Save to", 0xD222), ("Card 1", 0xD248), ("Shots left", 0xD249), ("Movie time left", 0xD24A),
    ]

    var body: some View {
        if model.connected {
            GeometryReader { geometry in
                let size = geometry.size
                if size.width > size.height { landscape(size) } else { portrait(size) }
            }
            .cameraScreen()
        } else {
            CameraStatusView(model: model)
        }
    }

    private func landscape(_ size: CGSize) -> some View {
        let width = size.width * 0.76
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                preview.frame(height: width * 2 / 3)
                settingsGrid(columns: 7)
            }
            .frame(width: width)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ConnectionLabel(model: model)
                    HistogramPanel(image: model.image).frame(height: 150)
                    ExposureMeter(ev: model.ev)
                    detailRows
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func portrait(_ size: CGSize) -> some View {
        VStack(spacing: 0) {
            preview.frame(height: size.width * 2 / 3)
            settingsGrid(columns: 5).frame(height: 230)
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 20) {
                    ConnectionLabel(model: model)
                    HistogramPanel(image: model.image).frame(maxHeight: 180)
                    ExposureMeter(ev: model.ev)
                }
                ScrollView { detailRows }.scrollBounceBehavior(.basedOnSize)
            }
            .padding(24)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var preview: some View {
        Group {
            if let image = model.image { Image(uiImage: image).resizable() } else { Color(white: 0.05) }
        }
        .aspectRatio(model.image.map { $0.size.width / $0.size.height } ?? 3 / 2, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Camera live view")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) { BackToMenuButton() }
    }

    private func settingsGrid(columns: Int) -> some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(Array(stride(from: 0, to: Self.settings.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(Self.settings[start..<min(start + columns, Self.settings.count)], id: \.code) { setting in
                        VStack(spacing: 2) {
                            Text(setting.title).font(.footnote).foregroundStyle(.secondary)
                            Text(model.text(setting.code)).font(.title2.weight(.semibold)).fontWidth(.condensed).monospacedDigit()
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(white: 0.1), in: .rect(cornerRadius: 10))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .padding(12)
    }

    private var detailRows: some View {
        VStack(spacing: 10) {
            ForEach(Self.details.filter { model.props[$0.code] != nil }, id: \.code) { InfoRow($0.title, model.text($0.code)) }
            BatteryRow(model: model)
        }
    }
}

// MARK: Shared with Camera Remote

extension View {
    /// Full-screen black, without system bars.
    func cameraScreen() -> some View {
        ignoresSafeArea(edges: .top)
            .background(.black)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)  // the strips have fixed heights
            .toolbar(.hidden, for: .navigationBar)
            .persistentSystemOverlays(.hidden)
            .statusBarHidden()
    }
}

/// What to show until the camera is connected.
struct CameraStatusView: View {
    let model: LiveViewModel

    var body: some View {
        if let problem = model.problem {
            ContentUnavailableView("Wrong USB mode", systemImage: "cable.connector", description: Text(problem))
        } else if model.notFound {
            NoCameraView(message: model.status)
        } else {
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text(model.status).multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct BackToMenuButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button { dismiss() } label: {
            Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 48, height: 48)
        }
        .foregroundStyle(.white)
        .background(.black.opacity(0.5), in: .circle)
        .padding(16)
        .accessibilityLabel("Back to menu")
    }
}

struct ConnectionLabel: View {
    let model: LiveViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.connected ? "Connected" : "Not connected").font(.headline)
            Text(model.status).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
        }
    }
}

struct InfoRow: View {
    let title: String, value: String
    init(_ title: String, _ value: String) { self.title = title; self.value = value }

    var body: some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

struct BatteryRow: View {
    let model: LiveViewModel
    var body: some View { InfoRow("Battery", model.value(0xD218).flatMap { $0 >= 0 ? "\($0)%" : nil } ?? "--") }
}

struct HistogramPanel: View {
    let image: UIImage?
    @State private var histogram = Histogram()
    @State private var updated = Date.distantPast

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HistogramShape(bins: histogram.bins)
                .fill(Color(white: 0.8))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.1))
            HStack {
                Text("Shadows \(histogram.shadows, format: .percent.precision(.fractionLength(0)))")
                Spacer()
                Text("Highlights \(histogram.highlights, format: .percent.precision(.fractionLength(0)))")
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Histogram, clipped shadows and highlights")
        .onChange(of: image, initial: true) { _, image in
            // Frames come at up to 30 a second; the histogram needs far fewer.
            guard let image, Date().timeIntervalSince(updated) > 0.2 else { return }
            updated = Date()
            histogram = Histogram(image)
        }
    }
}

struct ExposureMeter: View {
    let ev: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InfoRow("Exposure", ev.map { evText($0) + " EV" } ?? "--")
            GeometryReader { geometry in
                let step = geometry.size.width / 18  // −3 to +3 in thirds
                ForEach(0..<19) { i in
                    Rectangle()
                        .fill(Color(white: i % 3 == 0 ? 0.8 : 0.4))
                        .frame(width: i == 9 ? 3 : 1, height: i % 3 == 0 ? 14 : 8)
                        .position(x: CGFloat(i) * step, y: 8)
                }
                if let ev {
                    Image(systemName: "arrowtriangle.up.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .position(x: (min(max(ev, -3), 3) * 3 + 9) * step, y: 24)
                        .animation(.snappy(duration: 0.2), value: ev)
                }
            }
            .frame(height: 32)
            .accessibilityHidden(true)
        }
    }
}
