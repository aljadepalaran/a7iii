import SwiftUI

/// The settings on the control strip. Values and options come from the camera.
enum Setting: String, CaseIterable {
    case shutter = "Shutter", aperture = "Aperture", iso = "ISO"
    case compensation = "Exposure comp.", whiteBalance = "White balance", focusMode = "Focus mode"

    var code: UInt16 {
        switch self {
        case .shutter: 0xD20D
        case .aperture: 0x5007
        case .iso: 0xD21E
        case .compensation: 0x5010
        case .whiteBalance: 0x5005
        case .focusMode: 0x500A
        }
    }
}

/// Controls the camera from an iPad: every value shown is what the camera reports.
struct CameraRemoteView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var model = LiveViewModel()
    @State private var selected = Setting.shutter
    @State private var focusPoint: UnitPoint?  // fraction of the image, so it survives rotation; the camera doesn't report its own
    @State private var blackout = false

    private var manualFocus: Bool { model.value(0x500A) == 1 }
    private var canMoveFocus: Bool { model.canSetFocusPoint && !manualFocus }

    /// What the camera accepts for a setting right now; empty if it can't be changed.
    private func options(_ setting: Setting) -> [Int64] {
        guard let p = model.props[setting.code], p.isEnabled == 1 else { return [] }
        // The ISO list also has Multi Frame NR variants, marked in the top byte.
        return setting == .iso ? p.options.filter { $0 >> 24 == 0 } : p.options
    }

    // Same check as the menu: both are regular only on iPad-sized windows.
    private var isPad: Bool { horizontalSizeClass == .regular && verticalSizeClass == .regular }

    var body: some View {
        // The ZStack stays when an iPad window is resized, so only leaving the screen disconnects.
        ZStack { content }
            .task(id: isPad) { if isPad { model.start() } }
            .onDisappear { model.stop() }
    }

    @ViewBuilder private var content: some View {
        if !isPad {
            ContentUnavailableView("Under Construction", systemImage: "hammer",
                                   description: Text("Camera Remote is only on iPad for now."))
                .navigationTitle("Camera Remote")
        } else if model.connected {
            remote
        } else {
            CameraStatusView(model: model).navigationTitle("Camera Remote")
        }
    }

    private var remote: some View {
        GeometryReader { geometry in
            let size = geometry.size
            if size.width > size.height { landscape(size) } else { portrait(size) }
        }
        .cameraScreen()
    }

    // MARK: Layouts

    private func landscape(_ size: CGSize) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                preview.frame(height: size.height * 0.8)
                controls(columns: 6, width: size.width * 0.8)
            }
            .frame(width: size.width * 0.8)
            VStack(alignment: .leading, spacing: 28) {
                ConnectionLabel(model: model)
                HistogramPanel(image: model.image).frame(height: 150)
                ExposureMeter(ev: model.ev)
                status
                Spacer(minLength: 0)
                shutterButton.frame(maxWidth: .infinity)
            }
            .padding(20)
        }
    }

    /// Same order as landscape, stacked: preview, controls, then data with the shutter still at the bottom right.
    private func portrait(_ size: CGSize) -> some View {
        VStack(spacing: 0) {
            preview.frame(height: size.width * 2 / 3)
            controls(columns: 3, width: size.width).frame(height: 270)
            HStack(alignment: .bottom, spacing: 32) {
                VStack(alignment: .leading, spacing: 20) {
                    HistogramPanel(image: model.image).frame(maxHeight: 180)
                    ExposureMeter(ev: model.ev)
                }
                VStack(alignment: .leading, spacing: 20) {
                    ConnectionLabel(model: model)
                    status
                    Spacer(minLength: 0)
                    shutterButton.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(24)
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: Preview

    private var preview: some View {
        Group {
            if let image = model.image, model.connected { Image(uiImage: image).resizable() } else { Color(white: 0.05) }
        }
            .overlay { if blackout { Color.black } }
            .overlay {
                GeometryReader { geometry in
                    let size = geometry.size
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { location in
                            guard canMoveFocus else { return }
                            let point = UnitPoint(x: location.x / size.width, y: location.y / size.height)
                            withAnimation(.snappy(duration: 0.2)) { focusPoint = point }
                            model.setFocusPoint(point)
                        }
                    if canMoveFocus, let focusPoint {
                        FocusFrame()
                            .stroke(.white, lineWidth: 2)
                            .shadow(color: .black, radius: 1)
                            .frame(width: 72, height: 52)
                            // Keeps the whole frame on the image.
                            .position(x: min(max(focusPoint.x * size.width, 36), size.width - 36),
                                      y: min(max(focusPoint.y * size.height, 26), size.height - 26))
                            .allowsHitTesting(false)
                    }
                }
            }
            .aspectRatio(model.image.map { $0.size.width / $0.size.height } ?? 3 / 2, contentMode: .fit)
            .accessibilityElement()
            .accessibilityLabel("Camera live view")
            .accessibilityValue("Focus point \(focusText)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                BackToMenuButton()
            }
    }

    private var focusText: String {
        if manualFocus { return "Off in MF" }
        guard canMoveFocus else { return model.connected ? "Not supported" : "--" }
        guard let focusPoint else { return "Tap image to set" }
        return "\(Int((focusPoint.x * 100).rounded()))% × \(Int((focusPoint.y * 100).rounded()))%"
    }

    // MARK: Controls

    private func controls(columns: Int, width: CGFloat) -> some View {
        VStack(spacing: 8) {
            ValueDial(setting: selected, options: options(selected),
                      value: Binding(get: { model.value(selected.code) }, set: { if let new = $0 { model.set(selected.code, to: new) } }), width: width)
                .id(selected)  // a fresh dial starts centered on that setting's value
            LazyVGrid(columns: Array(repeating: GridItem(spacing: 8), count: columns), spacing: 8) {
                ForEach(Setting.allCases, id: \.self) { setting in
                    Button { selected = setting } label: {
                        VStack(spacing: 2) {
                            Text(setting.rawValue).font(.footnote).foregroundStyle(.secondary)
                            Text(model.text(setting.code))
                                .font(.title2.weight(.semibold)).fontWidth(.condensed).monospacedDigit()
                                .foregroundStyle(setting == selected ? Color.orange : .white)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(Color(white: setting == selected ? 0.2 : 0.1), in: .rect(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(setting == selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Data

    private var status: some View {
        VStack(spacing: 10) {
            InfoRow("Focus point", focusText)
            InfoRow("Shots left", model.text(0xD249))
            BatteryRow(model: model)
        }
    }

    private var shutterButton: some View {
        Button {
            model.shoot()
            blackout = true
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                blackout = false
            }
        } label: {
            Circle().fill(.white).padding(8)
                .overlay { Circle().strokeBorder(.white, lineWidth: 4) }
                .frame(width: 104, height: 104)
        }
        .buttonStyle(ShutterButtonStyle())
        .disabled(blackout || !model.connected)
        .accessibilityLabel("Take photo")
    }
}

private struct ShutterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.circle)
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.snappy(duration: 0.1), value: configuration.isPressed)
    }
}

/// A camera dial laid flat: drag it or tap a value; whatever is under the pointer is chosen.
private struct ValueDial: View {
    let setting: Setting
    let options: [Int64]  // empty: the camera won't let this change now
    @Binding var value: Int64?
    let width: CGFloat
    private let itemWidth: CGFloat = 84

    private func center(_ proxy: ScrollViewProxy) {
        if let value { proxy.scrollTo(value, anchor: .center) }  // unwrapped: an optional never matches the items' IDs
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(options, id: \.self) { option in
                        Button { withAnimation(.snappy) { value = option } } label: {
                            VStack(spacing: 6) {
                                Text(valueText(setting.code, option))
                                    .font(.body.weight(option == value ? .semibold : .regular)).fontWidth(.condensed).monospacedDigit()
                                    .foregroundStyle(option == value ? .white : Color(white: 0.6))
                                Rectangle().fill(Color(white: 0.4)).frame(width: 1, height: 10)
                            }
                            .frame(width: itemWidth, height: 48)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, (width - itemWidth) / 2, for: .scrollContent)
            .scrollPosition(id: Binding(get: { value }, set: { if let new = $0 { value = new } }), anchor: .center)
            // scrollPosition alone doesn't center the starting value, or re-center it after rotation.
            .onChange(of: width, initial: true) { center(proxy) }
            .onChange(of: options) { center(proxy) }  // new lens or mode
        }
        .frame(height: 48)
        .overlay(alignment: .bottom) {
            if !options.isEmpty { Capsule().fill(.orange).frame(width: 3, height: 16).allowsHitTesting(false) }
        }
        .overlay {
            if options.isEmpty {
                Text("Can't be changed in the camera's current mode").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(width: width)
        .contentShape(.accessibility, .rect)  // otherwise it includes the scroll margins and covers the shutter button
        .accessibilityElement()
        .accessibilityLabel(setting.rawValue)
        .accessibilityValue(value.map { valueText(setting.code, $0) } ?? "")
        .accessibilityAdjustableAction { direction in
            guard let value, let index = options.firstIndex(of: value) else { return }
            let next = index + (direction == .increment ? 1 : -1)
            if options.indices.contains(next) { self.value = options[next] }
        }
    }
}

/// Corner brackets, like the camera's own focus frame.
private struct FocusFrame: Shape {
    func path(in r: CGRect) -> Path {
        let arm: CGFloat = 14
        var p = Path()
        for (x, dx) in [(r.minX, arm), (r.maxX, -arm)] {
            for (y, dy) in [(r.minY, arm), (r.maxY, -arm)] {
                p.move(to: CGPoint(x: x + dx, y: y))
                p.addLine(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        return p
    }
}

struct HistogramShape: Shape {
    let bins: [Double]  // 0...1
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width / CGFloat(max(bins.count, 1))
        for (i, bin) in bins.enumerated() {
            p.addRect(CGRect(x: CGFloat(i) * w, y: r.maxY - r.height * bin, width: w, height: r.height * bin))
        }
        return p
    }
}

/// Brightness distribution of an image, measured on a small grayscale copy.
struct Histogram {
    var bins = [Double](repeating: 0, count: 64)  // tallest = 1
    var shadows = 0.0, highlights = 0.0  // share of pixels at pure black / white

    init() {}

    init(_ image: UIImage) {
        let width = 192, height = 128
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let cgImage = image.cgImage,
              let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        pixels = Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: pixels.count))
        for pixel in pixels { bins[Int(pixel) / 4] += 1 }
        let peak = bins.max()!
        bins = bins.map { $0 / peak }
        shadows = Double(pixels.count { $0 <= 1 }) / Double(pixels.count)
        highlights = Double(pixels.count { $0 >= 254 }) / Double(pixels.count)
    }
}
