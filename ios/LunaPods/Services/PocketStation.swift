import Darwin
import Combine
import Foundation
import Network
import Security

struct StationResponse {
    var status: Int
    var type = "text/plain; charset=utf-8"
    var data = Data()
    var file: URL?
    var attachment = false
}

struct StationRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    // nil means more bytes are needed. An invalid request is closed immediately.
    static func read(_ data: Data) throws -> Self? {
        guard data.count <= 75_776 else { throw URLError(.dataLengthExceedsMaximum) }
        guard let boundary = data.range(of: Data([13,10,13,10])) else { return nil }
        guard let head = String(data: data[..<boundary.lowerBound], encoding: .utf8) else { throw URLError(.cannotParseResponse) }
        let lines = head.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        guard first.count == 3, first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0" else { throw URLError(.badURL) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw URLError(.badURL) }
            let name = String(line[..<colon]).lowercased()
            guard headers[name] == nil else { throw URLError(.badURL) }
            headers[name] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        let bodyLimit = first[0] == "POST" && first[1] == "/api/director/result" ? 65_536 : 2048
        guard boundary.lowerBound < 10_240, headers["transfer-encoding"] == nil, let length = Int(headers["content-length"] ?? "0"),
              (0...bodyLimit).contains(length) else { throw URLError(.dataLengthExceedsMaximum) }
        let rest = data[boundary.upperBound...]
        guard rest.count >= length else { return nil }
        return .init(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(rest.prefix(length)))
    }
}

@MainActor
final class PocketStation: ObservableObject {
    @Published private(set) var addresses: [String] = []
    @Published private(set) var code = ""
    @Published private(set) var error = ""
    @Published private(set) var fingerprint = ""
    let previews = StationPreviews()
    var handle: ((StationRequest) async -> StationResponse)?
    private var listener: NWListener?
    private var clients: [UUID: NWConnection] = [:]
    private var failures: [Date] = []
    private var deadlines: [UUID: Date] = [:]
    private var tickets: [String: (URL, Date)] = [:]

    private var fileClient: UUID?
    private var activeTicket: String?
    private var outcomes: [String: (state: String, expiry: Date)] = [:]
    var transferring: Bool { fileClient != nil || tickets.values.contains { $0.1 > Date() } }

    func ticket(for file: URL) -> StationResponse {
        tickets = tickets.filter { $0.value.1 > Date() }
        outcomes = outcomes.filter { $0.value.expiry > Date() }
        guard !transferring else { return .init(status: 429) }
        let ticket = "/file/" + UUID().uuidString
        tickets[ticket] = (file, Date().addingTimeInterval(45))
        return .init(status: 200, type: "application/json", data: (try? JSONEncoder().encode(["url": ticket])) ?? Data())
    }
    var enabled: Bool { listener != nil }
    private(set) var listeningPort: UInt16?

    @Published var includeVPN = false

    func start() {
        guard listener == nil else { return }
        do {
            let hosts = Self.urls(1, includeVPN: includeVPN).compactMap { URL(string: $0)?.host } + ["127.0.0.1"]
            let local = try StationIdentity.load(hosts: hosts)
            guard let identity = sec_identity_create(local.identity) else { throw URLError(.secureConnectionFailed) }
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            if !includeVPN { parameters.prohibitedInterfaceTypes = [.cellular, .other] }
            let server = try NWListener(using: parameters)
            fingerprint = local.fingerprint
            listener = server
            code = String(format: "%08d", Int.random(in: 0...99_999_999))
            error = ""; failures = []
            server.newConnectionHandler = { [weak self, weak server] connection in
                MainActor.assumeIsolated {
                    guard let self, let server, self.listener === server, self.clients.count < 12 else { connection.cancel(); return }
                    let id = UUID()
                    self.clients[id] = connection
                    connection.start(queue: .main)
                    self.read(connection, id: id, prefix: Data())
                    self.deadlines[id] = Date().addingTimeInterval(10)
                    self.watch(id)
                }
            }
            server.stateUpdateHandler = { [weak self, weak server] state in
                MainActor.assumeIsolated {
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready:
                        if let port = server.port, port.rawValue != 0 {
                            self.listeningPort = port.rawValue; self.addresses = Self.urls(port.rawValue, includeVPN: self.includeVPN)
                        }
                        if self.addresses.isEmpty { self.error = LP.text("请连接可供电脑访问的 Wi-Fi 后重开联动。", "Connect to Wi-Fi reachable from the computer, then restart pairing.") }
                    case .failed(let error):
                        self.stop(); self.error = error.localizedDescription
                    default: break
                    }
                }
            }
            server.start(queue: .main)
        } catch { stop(); self.error = error.localizedDescription }
    }

    func stop() {
        listener?.cancel(); listener = nil; listeningPort = nil
        for connection in clients.values { connection.cancel() }
        StationDirector.shared.reset()
        activeTicket = nil; outcomes.removeAll(); fileClient = nil; clients.removeAll(); tickets.removeAll(); deadlines.removeAll(); fingerprint = ""
        addresses = []; code = ""; failures = []
    }

    private func close(_ id: UUID) {
        if fileClient == id {
            if let ticket = activeTicket, outcomes[ticket] == nil { outcomes[ticket] = ("failed", Date().addingTimeInterval(180)) }
            activeTicket = nil; fileClient = nil
        }
        clients.removeValue(forKey: id)?.cancel()
        deadlines.removeValue(forKey: id)
    }

    private func watch(_ id: UUID) {
        guard let end = deadlines[id] else { return }
        let left = end.timeIntervalSinceNow
        if left <= 0 { close(id); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in self?.watch(id) }
    }

    private func read(_ connection: NWConnection, id: UUID, prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, done, error in
            MainActor.assumeIsolated {
                guard let self, self.clients[id] != nil else { return }
                guard error == nil, let bytes, !bytes.isEmpty else { self.close(id); return }
                var all = prefix; all.append(bytes)
                do {
                    if let request = try StationRequest.read(all) {
                        Task { @MainActor in
                            guard self.clients[id] === connection else { return }
                            let reply = await self.route(request, id: id)
                            guard self.clients[id] === connection else { return }
                            self.write(reply, connection: connection, id: id)
                        }
                    } else if done { self.close(id) }
                    else { self.read(connection, id: id, prefix: all) }
                } catch { self.write(.init(status: 400), connection: connection, id: id) }
            }
        }
    }

    private func route(_ r: StationRequest, id: UUID) async -> StationResponse {
        if r.method == "GET" {
            let assets = ["/": ("index", "html", "text/html; charset=utf-8"),
                          "/station.js": ("station", "js", "text/javascript; charset=utf-8"),
                          "/station.css": ("station", "css", "text/css; charset=utf-8")]
            if let (name, ext, mime) = assets[r.path],
               let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "StationWeb"),
               let bytes = try? Data(contentsOf: url) { return .init(status: 200, type: mime, data: bytes) }
        }
        if r.method == "GET", r.path.hasPrefix("/file/"),
           let (file, expires) = tickets.removeValue(forKey: r.path), expires > Date() {
            guard fileClient == nil else { return .init(status: 429) }
            fileClient = id; activeTicket = r.path
            return .init(status: 200, type: "application/octet-stream", file: file, attachment: true)
        }
        guard r.path.hasPrefix("/api/"), r.method == "GET" || r.method == "POST" else { return .init(status: 404) }
        if let origin = r.headers["origin"], origin != "https://" + (r.headers["host"] ?? "") { return .init(status: 403) }
        failures.removeAll { Date().timeIntervalSince($0) > 60 }
        guard failures.count < 12 else { return .init(status: 429) }
        guard !code.isEmpty, r.headers["x-luna-code"] == code else {
            failures.append(Date()); return .init(status: 401)
        }
        if r.path.hasPrefix("/api/director/") { return StationDirector.shared.handle(r) }
        if r.method == "GET", r.path.hasPrefix("/api/transfer?ticket=") {
            let token = String(r.path.dropFirst("/api/transfer?ticket=".count))
            guard UUID(uuidString: token) != nil else { return .init(status: 400) }
            let ticket = "/file/" + token
            let pending = tickets[ticket].map { $0.1 > Date() } ?? false
            let state = ticket == activeTicket ? "sending" : (pending ? "pending" : outcomes[ticket]?.state ?? "expired")
            let data = (try? JSONEncoder().encode(["state": state])) ?? Data()
            return .init(status: 200, type: "application/json", data: data)
        }
        if r.method == "GET", r.path == "/api/transfer" {
            return .init(status: 200, type: "application/json", data: Data((transferring ? #"{"busy":true}"# : #"{"busy":false}"#).utf8))
        }
        return await handle?(r) ?? .init(status: 503)
    }

    private func write(_ response: StationResponse, connection: NWConnection, id: UUID) {
        if response.file != nil, fileClient != id {
            guard !transferring else { write(.init(status: 429), connection: connection, id: id); return }
            fileClient = id
        }
        let names = [200:"OK", 202:"Accepted", 204:"No Content", 400:"Bad Request", 401:"Unauthorized", 403:"Forbidden",
                     404:"Not Found", 409:"Conflict", 429:"Too Many Requests", 503:"Unavailable"]
        let fileSize = response.file.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.size] as? NSNumber }
        if response.file != nil && fileSize == nil { write(.init(status: 404), connection: connection, id: id); return }
        let disposition = response.attachment ? "Content-Disposition: attachment; filename=\"LunaPods-\(response.file?.lastPathComponent ?? "media")\"\r\n" : ""
        let head = "HTTP/1.1 \(response.status) \(names[response.status] ?? "Error")\r\nContent-Type: \(response.type)\r\nContent-Length: \(fileSize?.int64Value ?? Int64(response.data.count))\r\n\(disposition)Connection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\n\r\n"
        if let file = response.file, let handle = try? FileHandle(forReadingFrom: file) {
            connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
                DispatchQueue.main.async { if error == nil { self?.writeFile(handle, connection, id) } else { try? handle.close(); self?.close(id) } }
            })
            return
        }
        if response.file != nil { close(id); return }
        var result = Data(head.utf8); result.append(response.data)
        connection.send(content: result, completion: .contentProcessed { [weak self] _ in
            DispatchQueue.main.async { self?.close(id) }
        })
    }

    private func writeFile(_ handle: FileHandle, _ connection: NWConnection, _ id: UUID) {
        guard clients[id] === connection else { try? handle.close(); return }
        deadlines[id] = Date().addingTimeInterval(20)
        Task {
            let bytes = await Task.detached(priority: .utility) { () -> Data? in
                do { return try handle.read(upToCount: 128 * 1024) ?? Data() } catch { return nil }
            }.value
            guard clients[id] === connection, let data = bytes else { try? handle.close(); close(id); return }
            if data.isEmpty {
                if let ticket = activeTicket, fileClient == id { outcomes[ticket] = ("complete", Date().addingTimeInterval(180)) }
                try? handle.close(); close(id); return
            }
            connection.send(content: data, completion: .contentProcessed { [weak self] error in
                DispatchQueue.main.async {
                    if error != nil { try? handle.close(); self?.close(id) }
                    else { self?.writeFile(handle, connection, id) }
                }
            })
        }
    }

    private static func urls(_ port: UInt16, includeVPN: Bool) -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var urls: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let entry = current.pointee
            cursor = entry.ifa_next
            let name = String(cString: entry.ifa_name)
            let tunnel = name.hasPrefix("utun")
            guard name.hasPrefix("en") || name.hasPrefix("bridge") || (includeVPN && tunnel),
                  let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: buffer)
                if tunnel {
                    let octets = ip.split(separator: ".").compactMap { Int($0) }
                    guard octets.count == 4, octets[0] == 100, (64...127).contains(octets[1]) else { continue }
                }
                urls.append("https://\(ip):\(port)")
            }
        }
        return urls
    }
}

