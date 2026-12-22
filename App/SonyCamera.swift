#if os(iOS)
import UIKit
import Photos
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif
import ImageCaptureCore

struct PTPError: Error, CustomStringConvertible {
    let op: UInt16, code: UInt16
    var description: String { String(format: "PTP op 0x%04X failed: response 0x%04X", op, code) }
}

/// Finds a Sony camera on USB via ImageCaptureCore and drives it with Sony's PTP 2 vendor commands
/// (research/ptp2). ImageCaptureCore owns the USB connection and the PTP OpenSession.
@MainActor
final class SonyCamera: NSObject {
    var onStatus: (String) -> Void = { _ in }
    var onFrame: (PlatformImage) -> Void = { _ in }
    /// Every property the camera reports, after each poll. Changes still on their way show their new value; empty = disconnected.
    var onProps: ([UInt16: PropInfo]) -> Void = { _ in }
    /// No camera on USB or Wi-Fi, or the connection failed or dropped; onStatus says why first. We check once and don't rescan: the user reconnects and reopens.
    var onNotFound: () -> Void = {}
    /// Camera found, but its USB Connection setting doesn't allow remote control.
    var onWrongMode: (String) -> Void = { _ in }
    static let wrongModeMessage = "The camera's USB Connection is set to Mass Storage or MTP, which only allows importing photos. For live view and remote control, set Setup → USB Connection to PC Remote, then reconnect the cable."

    /// shortcut: fixed address of the camera's own Wi-Fi network (Wi-Fi Direct). SSDP discovery would find it on
    /// other networks too, but iOS needs Apple's multicast entitlement for that.
    static let wifiHost = "192.168.122.1"

    private let browser = ICDeviceBrowser()
    private var camera: ICCameraDevice?
    private var wifi: PTPIPSession?
    private var wifiFailed = false
    private var detectDeadlinePassed = false
    private var stopped = false
    private var wrongMode = false
    private var loop: Task<Void, Never>?
    private var transactionID: UInt32 = 0
    private var props: [UInt16: PropInfo] = [:]
    private var controls = Set<UInt16>()  // control codes this camera accepts
    private var targets: [UInt16: Int64] = [:]  // property changes asked for but not confirmed yet
    private var focusPoint: UInt32?
    private var shootRequested = false
    private var liveViewInfoFetched = false
    private var deviceInfo = ""

    func start() {
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
            ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        #if os(iOS)
        // iOS asks the user before an app may send commands to a camera.
        browser.requestControlAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else {
                    self.onStatus("Camera access denied. Allow it in Settings.")
                    return self.onNotFound()
                }
                self.detect()
            }
        }
        #else
        detect()
        #endif
    }

    /// Tries USB and Wi-Fi once, in parallel. The first to connect wins.
    private func detect() {
        guard !stopped else { return }
        onStatus("Looking for camera…")
        browser.start()
        Task {
            let session = PTPIPSession()
            do {
                try await session.open(host: Self.wifiHost) {
                    self.onStatus("Approve this device on the camera (pairing prompt).")
                }
                guard !stopped, camera == nil, loop == nil else { return session.close() }  // USB already won
                wifi = session
                browser.stop()
                onStatus("Connected over Wi-Fi, authenticating…")
                loop = Task { await run() }
            } catch {
                wifiFailed = true
                reportIfNotFound()
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(5))  // enough for ImageCaptureCore to report a cable already plugged in
            detectDeadlinePassed = true
            reportIfNotFound()
        }
    }

    private func reportIfNotFound() {
        guard detectDeadlinePassed, wifiFailed, camera == nil, !wrongMode, !stopped else { return }
        browser.stop()
        onStatus("No camera found.")
        onNotFound()
    }

    func stop() {
        stopped = true
        browser.stop()
        loop?.cancel()
        camera?.requestCloseSession()
        wifi?.close()
    }

    func shoot() { shootRequested = true }

    /// Changes a property to one of the options the camera reported.
    func set(_ code: UInt16, to value: Int64) {
        guard let p = props[code], p.isEnabled == 1, p.options.contains(value) else { return }
        targets[code] = value
        publish()
    }

    /// AF Area Position (0xD2DC) is only in the PTP 3 reference, so go by what the camera itself lists.
    var canSetFocusPoint: Bool { controls.contains(0xD2DC) }

    /// x and y are fractions of the image. The camera uses it when its focus area is a movable spot.
    func setFocusPoint(x: Double, y: Double) {
        func scaled(_ v: Double, _ limit: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * limit).rounded()) }
        focusPoint = scaled(x, 639) << 16 | scaled(y, 479)
    }

    // MARK: PTP transport

    @discardableResult
    private func send(_ op: UInt16, _ params: [UInt32] = [], data: Data? = nil) async throws -> Data {
        let (code, inData): (UInt16, Data)
        if let wifi { (code, inData) = try await wifi.send(op, params, data: data) }
        else if let camera { transactionID &+= 1; (code, inData) = try await camera.sendPTP(op, params, data: data, transactionID: transactionID) }
        else { throw PTPError(op: op, code: 0) }
        guard code == 0x2001 else { throw PTPError(op: op, code: code) }
        return inData
    }

    private func control(_ code: UInt16, _ value: UInt16) async throws {
        var d = Data(); d.le(value)
        try await send(0x9207, [UInt32(code)], data: d)  // SDIO_ControlDevice
    }

    // MARK: Properties

    private func publish() {
        var p = props
        for (code, value) in targets { p[code]?.current = value }
        onProps(p)
    }

    private func refreshProps() async throws {
        if let p = parsePropInfo(try await send(0x9209)) { props = p }  // SDIO_GetAllExtDevicePropInfo
        publish()
    }

    private func disconnected() {
        props = [:]; targets = [:]; controls = []; liveViewInfoFetched = false
        publish()
    }

    /// PTP 2 can't write these directly: the camera only takes a signed number of steps from the current value.
    private static let stepped: Set<UInt16> = [0x5007, 0x5010, 0xD20D, 0xD21E]

    /// Moves a property to its target and reads it back until it gets there, stops moving, or runs out of tries.
    /// Always drops the target at the end, so the UI falls back to what the camera really has.
    private func applyTarget(_ code: UInt16) async throws {
        defer { targets[code] = nil; publish() }
        var tries = 0, lastTarget: Int64?
        while let target = targets[code], let p = props[code], p.isEnabled == 1, p.current != target {
            tries = target == lastTarget ? tries + 1 : 0  // the user may still be turning the dial
            lastTarget = target
            guard tries < 8 else { return }
            var data = Data()
            do {
                if Self.stepped.contains(code) {
                    guard let from = p.options.firstIndex(of: p.current), let to = p.options.firstIndex(of: target) else { return }
                    data.le(Int8(clamping: to - from))
                    try await send(0x9207, [UInt32(code)], data: data)  // SDIO_ControlDevice
                } else {
                    data.le(target)
                    try await send(0x9205, [UInt32(code)], data: data.prefix(intSize(p.dataType)))  // SDIO_SetExtDevicePropValue
                }
            } catch let error as PTPError where error.code == 0x2019 {  // Device_Busy
                try await Task.sleep(for: .milliseconds(200))
                try await refreshProps()
                continue
            }
            // Several steps can pass through values in between: wait until two reads in a row agree.
            var last = p.current
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline {
                try await showFrame()
                try await Task.sleep(for: .milliseconds(100))
                try await refreshProps()
                let now = props[code]?.current ?? p.current
                if now == target || (now != p.current && now == last) { break }
                last = now
            }
            if props[code]?.current == p.current, targets[code] == target { return }  // the camera won't go there
        }
    }

    // MARK: Session

    private func run() async {
        do {
            // Sony lists SDIO_Connect only in PC Remote mode; in MTP mode the handshake below would just fail.
            if camera != nil, let ops = (try? await send(0x1001)).flatMap(supportedOperations), !ops.contains(0x9201) {
                return reportWrongMode()
            }
            onStatus("Authenticating…")
            try await send(0x9201, [1, 0, 0])  // SDIO_Connect phase 1
            try await send(0x9201, [2, 0, 0])  // phase 2
            var info = Data()
            for _ in 0..<50 where info.isEmpty {  // SDIO_GetExtDeviceInfo: empty data = not ready, retry
                info = (try? await send(0x9202, [0x00C8])) ?? Data()
                if info.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
            }
            var r = Reader(info)
            guard let version = r.int(2) else { throw PTPError(op: 0x9202, code: 0) }
            _ = r.codes()  // property codes
            controls = r.codes() ?? []
            try await send(0x9201, [3, 0, 0])  // phase 3
            deviceInfo = "\(camera?.name ?? "Camera (Wi-Fi)") · ext v\(String(format: "%.2f", Double(version) / 100))"

            var lastPoll = Date.distantPast
            while !Task.isCancelled {
                do {
                    if Date().timeIntervalSince(lastPoll) > 1 {
                        lastPoll = Date()
                        try await refreshProps()
                        onStatus(props.isEmpty ? "Waiting for the camera's settings…" : statusLine())
                        try await downloadPendingFiles()
                    }
                    for code in Array(targets.keys) { try await applyTarget(code) }
                    if let point = focusPoint {
                        focusPoint = nil
                        var d = Data(); d.le(point)
                        try await send(0x9207, [0xD2DC], data: d)
                    }
                    if shootRequested {
                        shootRequested = false
                        try await takePhoto()
                        lastPoll = .distantPast
                    }
                    try await showFrame()
                } catch let error as PTPError {
                    // The camera answered but refused, e.g. Device_Busy while it writes a shot taken on the body.
                    // Only a lost connection (didRemove, Wi-Fi error) should end the session, so retry.
                    onStatus("Camera busy (\(error)), retrying…")
                    try await Task.sleep(for: .milliseconds(500))
                }
            }
        } catch is CancellationError {
        } catch {
            // Network errors describe themselves in code, not words.
            let reason = error is PTPError || error is PTPIPSession.Failure ? "\(error)" : "connection lost"
            onStatus("The connection to the camera failed: \(reason).")
            disconnected()
            onNotFound()
        }
    }

    /// Fetches one live view frame if there is one, then waits as long as the camera needs before the next.
    private func showFrame() async throws {
        guard props[0xD221]?.current == 1 else { return try await Task.sleep(for: .milliseconds(200)) }  // Live View Status
        if !liveViewInfoFetched {  // doc: GetObjectInfo on the live-view handle once only
            liveViewInfoFetched = (try? await send(0x1008, [0xFFFF_C002])) != nil
        }
        if let frame = try? await send(0x1009, [0xFFFF_C002]), let img = liveViewImage(frame) { onFrame(img) }
        try await Task.sleep(for: .milliseconds(34))  // doc: max 30 fps
    }

    /// LiveView dataset: UINT32 offset to JPEG, UINT32 JPEG size, … JPEG.
    private func liveViewImage(_ d: Data) -> PlatformImage? {
        var r = Reader(d)
        guard let offset = r.int(4), let size = r.int(4), size > 0,
              d.startIndex + Int(offset) + Int(size) <= d.endIndex else { return nil }
        let start = d.startIndex + Int(offset)
        return PlatformImage(data: d[start..<start + Int(size)])
    }

    private func takePhoto() async throws {
        onStatus("Shooting…")
        try await control(0xD2C1, 2)  // S1 down (half press / AF)
        try await Task.sleep(for: .milliseconds(300))
        try await control(0xD2C2, 2)  // S2 down
        try await Task.sleep(for: .milliseconds(100))
        try await control(0xD2C2, 1)  // S2 up
        try await control(0xD2C1, 1)  // S1 up
    }

    /// If the camera saves to PC, captured files queue up (Shooting File Info 0xD215) until fetched.
    private func downloadPendingFiles() async throws {
        guard let pending = props[0xD215]?.current, pending != 0 else { return }
        let info = try await send(0x1008, [0xFFFF_C001])  // GetObjectInfo first: without it the camera sends 0 bytes
        let file = try await send(0x1009, [0xFFFF_C001])  // GetObject: first pending file
        guard !file.isEmpty else {
            var r = Reader(info); _ = r.int(4); _ = r.int(4)  // skip StorageID, format + protection
            onStatus("Camera sent an empty file (it reported \(r.int(4).map(String.init) ?? "?") bytes)")
            return
        }
        let ext = file.starts(with: [0xFF, 0xD8]) ? "jpg" : "arw"
        let name = "A7iii-\(Int(Date().timeIntervalSince1970 * 1000)).\(ext)"
        #if os(iOS)
        guard let photosError = await Self.saveToPhotos(file, name: name) else { onStatus("Saved \(name) to Photos"); return }
        // Fallback so the photo isn't lost. iOS apps can't write to Pictures; Documents is theirs.
        let dir = URL.documentsDirectory
        #else
        let dir = URL.picturesDirectory.appending(path: "A7iii")
        #endif
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: name)
        try file.write(to: url)
        #if os(iOS)
        onStatus("Photos failed (\(photosError)); saved \(name) in the app")
        #else
        onStatus("Saved \(url.path)")
        #endif
    }

    #if os(iOS)
    /// Returns nil on success, else why it failed. nonisolated: Photos runs the change block off the main thread.
    nonisolated static func saveToPhotos(_ file: Data, name: String) async -> String? {
        let auth = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard auth == .authorized || auth == .limited else { return "no access, allow it in Settings → A7iii → Photos" }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = name
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: file, options: options)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
    #endif

    private func statusLine() -> String {
        func v(_ code: UInt16) -> Int64? { props[code]?.value }
        var parts = [deviceInfo]
        if let b = v(0xD218), b >= 0 { parts.append("Battery \(b)%") }
        if let f = v(0x5007) { parts.append(valueText(0x5007, f)) }
        if let s = v(0xD20D) { parts.append(valueText(0xD20D, s)) }
        if let iso = v(0xD21E) { parts.append("ISO \(valueText(0xD21E, iso))") }
        switch v(0xD221) {
        case 1: parts.append("Live view on")
        case 2: parts.append("Live view not supported")
        default: parts.append("Live view off")
        }
        return parts.joined(separator: " · ")
    }

    private func reportWrongMode() {
        wrongMode = true
        onStatus(Self.wrongModeMessage)
        onWrongMode(Self.wrongModeMessage)
    }

    private func beginIfNeeded() {
        guard !stopped, loop == nil, camera != nil, wifi == nil else { return }
        loop = Task { await run() }
    }
}

// ImageCaptureCore delivers delegate messages on the main thread.
extension SonyCamera: @preconcurrency ICDeviceBrowserDelegate, @preconcurrency ICCameraDeviceDelegate {
    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        // 0x054C = Sony. Skips iPhones and other cameras that also appear here.
        guard camera == nil, wifi == nil, let cam = device as? ICCameraDevice, cam.usbVendorID == 0x054C else { return }
        if cam.transportType == ICDeviceTransport.transportTypeMassStorage.rawValue { return reportWrongMode() }
        camera = cam
        cam.delegate = self
        onStatus("Found \(cam.name ?? "Sony camera"), opening session…")
        cam.requestOpenSession()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        guard device == camera else { return }
        loop?.cancel(); loop = nil; camera = nil
        disconnected()
        onStatus("Camera disconnected.")
        onNotFound()
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error { onStatus("Open session failed: \(error.localizedDescription)"); return onNotFound() }
        // Prefer the "ready" callback; fall back in case catalog enumeration never reports.
        Task { try? await Task.sleep(for: .seconds(3)); beginIfNeeded() }
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { beginIfNeeded() }
    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}
    func didRemove(_ device: ICDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}  // we poll instead (doc rule 2)
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

@MainActor  // as before the move: ImageCaptureCore is driven from the main thread
extension ICCameraDevice {
    /// One PTP transaction over USB (ImageCaptureCore owns the session). Returns (response code, data-in payload).
    func sendPTP(_ op: UInt16, _ params: [UInt32] = [], data: Data? = nil, transactionID: UInt32) async throws -> (UInt16, Data) {
        var cmd = Data()
        cmd.le(UInt32(12 + 4 * params.count)); cmd.le(UInt16(1)); cmd.le(op); cmd.le(transactionID)
        params.forEach { cmd.le($0) }

        let (inData, response): (Data, Data) = try await withCheckedThrowingContinuation { c in
            requestSendPTPCommand(cmd, outData: data) { inData, response, error in
                if let error { c.resume(throwing: error) } else { c.resume(returning: (inData, response)) }
            }
        }
        let code = response.count >= 8 ? UInt16(response[6]) | UInt16(response[7]) << 8 : 0
        // Strip a data-container header if ImageCaptureCore left one on (length matches, type 2).
        if inData.count >= 12, Reader(inData).peekU32() == inData.count, inData[4] == 2 { return (code, inData.dropFirst(12)) }
        return (code, inData)
    }
}

extension Data {
    mutating func le<T: FixedWidthInteger>(_ v: T) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}

extension Reader {
    func peekU32() -> Int { var c = self; return Int(c.int(4) ?? -1) }
}
