import Foundation
import Network

/// PTP-IP (CIPA DC-005) client: PTP over TCP 15740. Used when the phone/Mac is joined to the camera's Wi-Fi.
/// Sequence: command connection Init → event connection Init → OpenSession (research/ptp2/01, 02).
final class PTPIPSession {
    struct Failure: Error, CustomStringConvertible { let description: String }

    private let queue = DispatchQueue(label: "ptpip")
    private var command: NWConnection!
    private var event: NWConnection!

    /// Opens both TCP connections and the PTP session. `onPairing` fires if the camera is waiting for the user
    /// to approve this device (first connection only; the camera remembers our GUID).
    func open(host: String, onPairing: @escaping @MainActor () -> Void) async throws {
        command = try await connect(host)
        var req = Data(); req.le(UInt32(1))  // Init Command Request
        req.append(Self.guid)
        for u in "A7iii".utf16 { req.le(u) }; req.le(UInt16(0))  // friendly name, UTF-16 null-terminated
        req.le(UInt32(0x0001_0000))  // protocol version 1.0
        try await sendPacket(command, req)

        let pairingHint = Task { try await Task.sleep(for: .seconds(2)); await onPairing() }
        let (type, ack) = try await receivePacket(command)
        pairingHint.cancel()
        if type == 5 { throw Failure(description: "Camera refused the connection (Init Fail, reason \(Reader(ack).peekU32()))") }
        guard type == 2, ack.count >= 4 else { throw Failure(description: "Unexpected PTP-IP reply type \(type)") }
        let connectionNumber = ack.prefix(4)

        event = try await connect(host)
        try await sendPacket(event, Data([3, 0, 0, 0]) + connectionNumber)  // Init Event Request
        guard try await receivePacket(event).type == 4 else { throw Failure(description: "Event channel refused") }
        drainEvents()  // we poll properties instead (doc rule 2), but keep the socket buffer empty

        _ = try await send(0x1002, [1])  // OpenSession; ImageCaptureCore does this for us on USB
    }

    func close() {
        command?.cancel(); event?.cancel()
    }

    private var transactionID: UInt32 = 0

    /// One PTP transaction. Returns (response code, data-in payload).
    func send(_ op: UInt16, _ params: [UInt32], data: Data? = nil) async throws -> (UInt16, Data) {
        transactionID &+= 1
        let tid = transactionID
        var req = Data(); req.le(UInt32(6)); req.le(UInt32(data == nil ? 1 : 2)); req.le(op); req.le(tid)
        params.forEach { req.le($0) }
        try await sendPacket(command, req)
        if let data {
            var start = Data(); start.le(UInt32(9)); start.le(tid); start.le(UInt64(data.count))
            try await sendPacket(command, start)
            var end = Data(); end.le(UInt32(12)); end.le(tid); end.append(data)
            try await sendPacket(command, end)
        }
        var payload = Data()
        while true {
            let (type, body) = try await receivePacket(command)
            switch type {
            case 9: break                                   // Start Data (total length; not needed)
            case 10, 12: payload.append(body.dropFirst(4))  // Data / End Data: skip transaction ID
            case 7: return (UInt16(body[body.startIndex]) | UInt16(body[body.startIndex + 1]) << 8, payload)  // Operation Response
            default: throw Failure(description: "Unexpected PTP-IP packet type \(type)")
            }
        }
    }

    // MARK: Packets: UINT32 length (incl. header), UINT32 type, payload

    private func sendPacket(_ c: NWConnection, _ typeAndPayload: Data) async throws {
        var packet = Data(); packet.le(UInt32(4 + typeAndPayload.count)); packet.append(typeAndPayload)
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            c.send(content: packet, completion: .contentProcessed { error in
                if let error { k.resume(throwing: error) } else { k.resume() }
            })
        }
    }

    private func receivePacket(_ c: NWConnection) async throws -> (type: UInt32, body: Data) {
        let header = try await receive(c, 8)
        var r = Reader(header)
        let length = Int(r.int(4)!), type = UInt32(r.int(4)!)
        guard length >= 8 else { throw Failure(description: "Bad PTP-IP packet length \(length)") }
        return (type, try await receive(c, length - 8))
    }

    private func receive(_ c: NWConnection, _ n: Int) async throws -> Data {
        if n == 0 { return Data() }
        return try await withCheckedThrowingContinuation { k in
            c.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, error in
                if let error { k.resume(throwing: error) }
                else if let data, data.count == n { k.resume(returning: data) }
                else { k.resume(throwing: Failure(description: "Camera closed the Wi-Fi connection")) }
            }
        }
    }

    private func drainEvents() {
        event.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, done, error in
            if error == nil && !done { self?.drainEvents() }
        }
    }

    /// Connects or fails fast: "waiting" (no route, refused, local network permission pending) counts as failure.
    private func connect(_ host: String) async throws -> NWConnection {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 3
        tcp.noDelay = true
        let c = NWConnection(host: NWEndpoint.Host(host), port: 15740, using: NWParameters(tls: nil, tcp: tcp))
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            // Runs on the serial `queue`; clearing the handler guarantees a single resume.
            c.stateUpdateHandler = { state in
                switch state {
                case .ready: c.stateUpdateHandler = nil; k.resume()
                case .failed(let e), .waiting(let e): c.stateUpdateHandler = nil; c.cancel(); k.resume(throwing: e)
                default: break
                }
            }
            c.start(queue: queue)
        }
        return c
    }

    /// Stable per-install GUID, so the camera only asks for pairing approval once.
    private static var guid: Data {
        let key = "ptpipGUID"
        if let d = UserDefaults.standard.data(forKey: key) { return d }
        let u = UUID().uuid
        let d = withUnsafeBytes(of: u) { Data($0) }
        UserDefaults.standard.set(d, forKey: key)
        return d
    }
}
