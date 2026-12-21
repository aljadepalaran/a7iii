import SwiftUI
import ImageCaptureCore
import UniformTypeIdentifiers
import ImageIO

/// Lists the photos on the camera's memory cards and imports the selected ones to Photos.
/// Needs the camera's USB Connection set to Mass Storage or MTP; PC Remote hides the cards.
struct ImportView: View {
    @State private var model = PhotoImporter()

    var body: some View {
        Group {
            if let problem = model.problem {
                ContentUnavailableView("Can't import", systemImage: "exclamationmark.triangle", description: Text(problem))
            } else if model.cards.isEmpty {
                if model.catalogReady {
                    ContentUnavailableView("No photos on the camera", systemImage: "photo")
                } else {
                    ProgressView(model.status)
                }
            } else {
                VStack(spacing: 8) {
                    Picker("Memory card", selection: $model.cardIndex) {
                        ForEach(model.cards.indices, id: \.self) { i in
                            Text("Card \(i + 1) (\(model.cards[i].files.count))").tag(i)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 2)], spacing: 2) {
                            ForEach(model.currentFiles, id: \.self) { file in
                                PhotoCell(file: file, model: model, isSelected: model.selected.contains(file))
                            }
                        }
                    }
                    if !model.status.isEmpty {
                        Text(model.status).font(.footnote).padding(.horizontal)
                    }
                }
            }
        }
        .navigationTitle("Import Photos")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.importing)  // leaving closes the camera session mid-import
        .toolbar(model.preview == nil ? .automatic : .hidden, for: .navigationBar)
        // An overlay, not fullScreenCover: covering the screen would fire onDisappear, which closes the camera session.
        .overlay {
            if let file = model.preview {
                PhotoViewer(file: file, model: model)
            }
        }
        .toolbar {
            if !model.cards.isEmpty {
                Button(model.allCurrentSelected ? "Deselect All" : "Select All") { model.toggleAll() }
                    .disabled(model.importing)
                Button("Import \(model.selected.count)") { Task { await model.importSelected() } }
                    .disabled(model.selected.isEmpty || model.importing)
            }
        }
        .task { await model.start() }
        .onDisappear { model.stop() }
    }

}

/// Grid cell. Tap selects, long press opens the full-quality viewer. Owns its thumbnail, so one arriving redraws one cell.
struct PhotoCell: View {
    let file: ICCameraFile
    let model: PhotoImporter
    let isSelected: Bool
    @State private var image: UIImage?

    var body: some View {
        Color.gray.opacity(0.2)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white, .blue)
                        .padding(4)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { model.toggle(file) }
            .onLongPressGesture { model.preview = file }
            .allowsHitTesting(!model.importing)
            .accessibilityElement()
            .accessibilityLabel(file.name ?? "Photo")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.toggle(file) }
            .accessibilityAction(named: "View full size") { model.preview = file }
            .task(id: file) { image = await model.thumbnail(for: file).flatMap(UIImage.init(data:)) }
    }
}

/// Full-quality photo over the whole screen: pinch to zoom, drag to move, X to close.
struct PhotoViewer: View {
    let file: ICCameraFile
    let model: PhotoImporter
    @State private var image: UIImage?
    @State private var error: String?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
            if let image {
                ZoomableImage(image: image, label: file.name ?? "Photo")
            } else {
                // The low-quality thumbnail stands in while the full file downloads.
                if let thumb = model.cachedThumbnail(file).flatMap(UIImage.init(data:)) {
                    Image(uiImage: thumb).resizable().scaledToFit().opacity(0.5)
                }
                if let error {
                    Text("Couldn't load the photo: \(error)").padding().background(.black.opacity(0.7), in: .rect(cornerRadius: 8))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView("Loading full quality…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Button { model.preview = nil } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.largeTitle)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .accessibilityLabel("Close")
            .padding()
            .safeAreaPadding(.top)
        }
        .ignoresSafeArea()
        .task {
            do { image = try await model.fullImage(file) } catch { self.error = error.localizedDescription }
        }
    }
}

/// UIScrollView gives native pinch-zoom, panning and bounce.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let label: String

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let imageView = UIImageView()
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.maximumZoomScale = 8  // a 6000 px photo on a ~1200 pt screen reaches 1:1 pixels at about 5x
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        let imageView = context.coordinator.imageView
        imageView.contentMode = .scaleAspectFit
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.isAccessibilityElement = true
        scroll.addSubview(imageView)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        let imageView = context.coordinator.imageView
        imageView.image = image
        imageView.accessibilityLabel = label
        if scroll.zoomScale == 1 { imageView.frame = scroll.bounds }
    }
}

@MainActor @Observable
final class PhotoImporter: NSObject {
    /// One memory card: the photos under one top-level folder (PTP storage) or one device (each mass-storage volume).
    struct Card { let id: ObjectIdentifier; var files: [ICCameraFile] }

    var cards: [Card] = []
    var cardIndex = 0
    var selected = Set<ICCameraFile>()
    var preview: ICCameraFile?
    var status = "Looking for camera…"
    var problem: String?
    var catalogReady = false
    var importing = false

    var currentFiles: [ICCameraFile] { cards.indices.contains(cardIndex) ? cards[cardIndex].files : [] }
    var allCurrentSelected: Bool { !currentFiles.isEmpty && currentFiles.allSatisfy(selected.contains) }

    static let pcRemoteMessage = "The camera's USB Connection is set to PC Remote, which only allows remote control. To import photos, set Setup → USB Connection to Mass Storage or MTP, then reconnect the cable."

    @ObservationIgnored private let browser = ICDeviceBrowser()
    @ObservationIgnored private var devices: [ICCameraDevice] = []
    @ObservationIgnored private var stopped = false
    /// The camera's embedded EXIF thumbnails as JPEG data (~10 KB each). Not observed: cells hold their own image.
    @ObservationIgnored private var thumbnailCache: [ICCameraFile: Data] = [:]

    func start() async {
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
            ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        // Contents: to list and download files. Control: for the GetDeviceInfo probe that detects PC Remote mode.
        guard await browser.requestContentsAuthorization() == .authorized,
              await browser.requestControlAuthorization() == .authorized else {
            problem = "Camera access denied. Allow Photos and Camera access in Settings → A7iii."
            return
        }
        guard !stopped else { return }
        browser.start()
        try? await Task.sleep(for: .seconds(5))  // enough for ImageCaptureCore to report a cable already plugged in
        if devices.isEmpty, !stopped, problem == nil {
            problem = "No camera found. Connect it by USB with USB Connection set to Mass Storage or MTP, then go back and open Import Photos again."
        }
    }

    func stop() {
        stopped = true
        browser.stop()
        devices.forEach { $0.requestCloseSession() }
    }

    func toggle(_ file: ICCameraFile) {
        if selected.remove(file) == nil { selected.insert(file) }
    }

    func toggleAll() {
        if allCurrentSelected { selected.subtract(currentFiles) } else { selected.formUnion(currentFiles) }
    }

    func cachedThumbnail(_ file: ICCameraFile) -> Data? { thumbnailCache[file] }

    /// The embedded EXIF thumbnail: the smallest version the camera has, so the fastest to fetch.
    func thumbnail(for file: ICCameraFile) async -> Data? {
        if let data = thumbnailCache[file] { return data }
        // The camera serves requests one at a time; skip cells that scroll past before this wait ends.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return nil }
        let data: Data? = await withCheckedContinuation { c in
            file.requestThumbnailData(options: nil) { data, _ in c.resume(returning: data) }
        }
        thumbnailCache[file] = data
        return data
    }

    /// Downloads the original to a temporary file and decodes it at full resolution (JPEG or ARW).
    func fullImage(_ file: ICCameraFile) async throws -> UIImage {
        let url = try await download(file, to: .temporaryDirectory)
        defer { try? FileManager.default.removeItem(at: url) }
        guard let image = await Task.detached(operation: { Self.decode(url) }).value else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return image
    }

    nonisolated private static func decode(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,  // decode the image itself, not its preview
                  kCGImageSourceCreateThumbnailWithTransform: true,    // apply EXIF orientation
                  kCGImageSourceThumbnailMaxPixelSize: 8192,           // above the A7 III's 6000 px, so full size
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Imports one file at a time: download to Documents, add to Photos, delete the download.
    /// If Photos refuses, the download stays in the app; the original is still on the card either way.
    func importSelected() async {
        let files = cards.flatMap(\.files).filter(selected.contains)
        importing = true
        defer { importing = false }
        var failures: [String] = []
        for (i, file) in files.enumerated() {
            status = "Importing \(i + 1) of \(files.count)…"
            do {
                let url = try await download(file)
                if let error = await SonyCamera.saveToPhotos(try Data(contentsOf: url), name: file.name ?? url.lastPathComponent) {
                    failures.append("\(file.name ?? "photo"): \(error); kept in the app")
                } else {
                    try? FileManager.default.removeItem(at: url)
                    selected.remove(file)
                }
            } catch {
                failures.append("\(file.name ?? "photo"): \(error.localizedDescription)")
            }
        }
        status = failures.isEmpty ? "Imported \(files.count) photo(s) to Photos."
            : "Imported \(files.count - failures.count) of \(files.count). Failed: " + failures.joined(separator: "; ")
    }

    private func download(_ file: ICCameraFile, to dir: URL = .documentsDirectory) async throws -> URL {
        return try await withCheckedThrowingContinuation { c in
            _ = file.requestDownload(options: [.downloadsDirectoryURL: dir, .overwrite: true]) { name, error in
                if let name { c.resume(returning: dir.appending(path: name)) }
                else { c.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
    }

    private func rebuildCards() {
        var cards: [Card] = []
        for device in devices {
            for case let file as ICCameraFile in device.mediaFiles ?? []
            where UTType(file.uti ?? "")?.conforms(to: .image) == true {
                var top = file.parentFolder
                while let parent = top?.parentFolder { top = parent }
                let id = top.map(ObjectIdentifier.init) ?? ObjectIdentifier(device)
                if let i = cards.firstIndex(where: { $0.id == id }) { cards[i].files.append(file) }
                else { cards.append(Card(id: id, files: [file])) }
            }
        }
        // Keep photos already shown where they are and add new ones at the end, so the grid never shifts while loading.
        let shown = Dictionary(self.cards.map { ($0.id, $0.files) }, uniquingKeysWith: { first, _ in first })
        for i in cards.indices {
            let current = Set(cards[i].files)
            let kept = (shown[cards[i].id] ?? []).filter(current.contains)
            let keptSet = Set(kept)
            cards[i].files = kept + cards[i].files.filter { !keptSet.contains($0) }
        }
        self.cards = cards
        cardIndex = min(cardIndex, max(cards.count - 1, 0))
        selected.formIntersection(cards.flatMap(\.files))
        if let preview, !cards.contains(where: { $0.files.contains(preview) }) { self.preview = nil }
    }
}

// ImageCaptureCore delivers delegate messages on the main thread.
extension PhotoImporter: @preconcurrency ICDeviceBrowserDelegate, @preconcurrency ICCameraDeviceDelegate {
    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        // Sony on PTP/MTP (skips iPhones), or any mass-storage volume: with two cards that's one device per card.
        guard let cam = device as? ICCameraDevice,
              cam.usbVendorID == 0x054C || cam.transportType == ICDeviceTransport.transportTypeMassStorage.rawValue else { return }
        devices.append(cam)
        cam.delegate = self
        status = "Opening \(cam.name ?? "camera")…"
        cam.requestOpenSession()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        devices.removeAll { $0 == device }
        rebuildCards()
        if devices.isEmpty, !importing { problem = "Camera disconnected. Go back and open Import Photos again." }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error { problem = "Couldn't open the camera: \(error.localizedDescription)"; return }
        guard let cam = device as? ICCameraDevice, cam.transportType != ICDeviceTransport.transportTypeMassStorage.rawValue else { return }
        status = "Reading memory cards…"
        // In PC Remote mode the camera lists SDIO_Connect (0x9201) and shows no cards.
        Task {
            if let (code, info) = try? await cam.sendPTP(0x1001, transactionID: 1), code == 0x2001,
               supportedOperations(info)?.contains(0x9201) == true {
                problem = Self.pcRemoteMessage
            }
        }
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        rebuildCards()
        catalogReady = true
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) { rebuildCards() }
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) { rebuildCards() }
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}
    func didRemove(_ device: ICDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
