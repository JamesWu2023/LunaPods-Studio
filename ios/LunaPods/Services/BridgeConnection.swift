import Foundation
import Network

final class BridgeConnection {
    var onState: ((BridgeState) -> Void)?

    private let queue = DispatchQueue(label: "com.example.LunaPods.bridge", qos: .userInteractive)
    private var connection: NWConnection?
    private var isReady = false

    func connect(host: String, port: UInt16) {
        disconnect()
        guard let networkPort = NWEndpoint.Port(rawValue: port) else {
            onState?(.failed(LP.text("端口无效", "Invalid port")))
            return
        }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: networkPort,
            using: parameters
        )
        self.connection = connection
        onState?(.connecting)

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.connection === connection else { return }
            switch state {
            case .ready:
                self.isReady = true
                self.onState?(.connected)
                self.send(HelloPacket())
                self.receive(on: connection)
            case .failed(let error):
                self.isReady = false
                self.onState?(.failed(LP.text("电脑连接失败：\(error.localizedDescription)", "Computer connection failed: \(error.localizedDescription)")))
            case .cancelled:
                self.isReady = false
                self.onState?(.disconnected)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func disconnect() {
        isReady = false
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        onState?(.disconnected)
    }

    func send<T: Encodable>(_ message: T) {
        guard isReady, let connection else { return }
        do {
            var data = try JSONEncoder().encode(message)
            data.append(0x0A)
            connection.send(content: data, completion: .contentProcessed { [weak self] error in
                if let error {
                    self?.onState?(.failed(error.localizedDescription))
                }
            })
        } catch {
            onState?(.failed(error.localizedDescription))
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) {
            [weak self, weak connection] _, _, isComplete, error in
            guard let self, let connection, self.connection === connection else { return }
            if let error {
                self.onState?(.failed(error.localizedDescription))
                return
            }
            if isComplete {
                self.onState?(.disconnected)
                return
            }
            self.receive(on: connection)
        }
    }
}
