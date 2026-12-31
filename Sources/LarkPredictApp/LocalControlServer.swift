import Darwin
import Foundation
import LarkPredictCore

/// Loopback-only HTTP control & diagnostics endpoint (`127.0.0.1:43912`) used by the `lark-predict` CLI.
final class LocalControlServer {
    var statusJSONProvider: (() -> Data)?
    var onTrigger: (() -> Void)?
    var onToggleEnabled: (() -> Void)?
    var onSetMockMode: ((Bool) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenModelSettings: (() -> Void)?
    var onAddCurrentToWhitelist: (() -> String?)?
    var onRemoveCurrentFromWhitelist: (() -> String?)?
    var onSetWhitelistOnly: ((Bool) -> Void)?
    var onReloadConfig: (() -> Void)?
    var metricsJSONProvider: (() -> Data)?
    var evolutionJSONProvider: (() -> Data)?
    var axProbeJSONProvider: (() -> Data)?
    var onTriggerEvolution: (() -> Void)?
    var onOpenEvolutionCenter: (() -> Void)?
    var onRollbackPolicy: (() -> String?)?
    var onCheckUpdates: (() -> Void)?
    var onRequestQuit: (() -> Void)?

    private let port: UInt16
    private var listenFD: Int32 = -1
    private var running = false
    private var thread: Thread?

    init(port: Int) {
        self.port = UInt16(clamping: port)
    }

    func start() {
        guard !running else { return }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var yes: Int32 = 1
        Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(fd, 8) == 0 else {
            AppLog.error("LocalControlServer failed to bind 127.0.0.1:\(port) errno=\(errno)")
            Darwin.close(fd)
            return
        }

        listenFD = fd
        running = true
        let t = Thread { [weak self] in self?.loop() }
        t.name = "LarkPredict.ControlHTTP"
        t.qualityOfService = .utility
        thread = t
        t.start()
        AppLog.info("LocalControlServer listening on 127.0.0.1:\(port)")
    }

    func stop() {
        running = false
        if listenFD >= 0 {
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
            listenFD = -1
        }
    }

    private func loop() {
        while running && listenFD >= 0 {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                if !running { break }
                usleep(20_000)
                continue
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.handle(fd: clientFD)
            }
        }
    }

    private func handle(fd: Int32) {
        defer {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        guard n > 0 else { return }
        let req = String(decoding: buf.prefix(n), as: UTF8.self)
        let firstLine = req.split(separator: "\r\n", maxSplits: 1).first ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0])
        let path = String(parts[1])

        let (code, bodyData): (String, Data)
        switch (method, path) {
        case ("GET", "/status"):
            code = "200 OK"
            bodyData = statusJSONProvider?() ?? Data("{}".utf8)
        case ("POST", "/trigger"):
            DispatchQueue.main.async { [weak self] in self?.onTrigger?() }
            code = "200 OK"
            bodyData = Data("{\"ok\":true}".utf8)
        case ("POST", "/toggle"):
            DispatchQueue.main.async { [weak self] in self?.onToggleEnabled?() }
            code = "200 OK"
            bodyData = Data("{\"ok\":true}".utf8)
        case ("POST", "/mock/on"):
            DispatchQueue.main.async { [weak self] in self?.onSetMockMode?(true) }
            code = "200 OK"
            bodyData = Data("{\"ok\":true,\"mockMode\":true}".utf8)
        case ("POST", "/mock/off"):
            DispatchQueue.main.async { [weak self] in self?.onSetMockMode?(false) }
            code = "200 OK"
            bodyData = Data("{\"ok\":true,\"mockMode\":false}".utf8)
        case ("POST", "/open"), ("GET", "/open"):
            DispatchQueue.main.async { [weak self] in self?.onOpenSettings?() }
            code = "200 OK"
            bodyData = Data("{\"ok\":true}".utf8)
        case ("POST", "/open/model"), ("GET", "/open/model"):
            DispatchQueue.main.async { [weak self] in self?.onOpenModelSettings?() }
            code = "200 OK"
            bodyData = Data("{\"ok\":true,\"tab\":\"modelBehavior\"}".utf8)
        case ("POST", "/reload"):
            DispatchQueue.main.async { [weak self] in self?.onReloadConfig?() }
            code = "200 OK"
            bodyData = Data("{\"ok\":true}".utf8)
        case ("POST", "/whitelist/on"):
            DispatchQueue.main.async { [weak self] in self?.onSetWhitelistOnly?(true) }
            code = "200 OK"
            bodyData = Data("{\"ok\":true,\"whitelistOnly\":true}".utf8)
        case ("POST", "/whitelist/off"):
            DispatchQueue.main.async { [weak self] in self?.onSetWhitelistOnly?(false) }
            code = "200 OK"
            bodyData = Data("{\"ok\":true,\"whitelistOnly\":false}".utf8)
        case ("POST", "/whitelist/add-current"):
            let chat = DispatchQueue.main.sync { onAddCurrentToWhitelist?() }
            if let chat, !chat.isEmpty {
                code = "200 OK"
                let escaped = Self.jsonEscape(chat)
                bodyData = Data("{\"ok\":true,\"chat\":\"\(escaped)\"}".utf8)
            } else {
                code = "400 Bad Request"
                bodyData = Data("{\"ok\":false,\"error\":\"no_active_chat\"}".utf8)
            }
        case ("POST", "/whitelist/remove-current"):
            let chat = DispatchQueue.main.sync { onRemoveCurrentFromWhitelist?() }
            if let chat, !chat.isEmpty {
                code = "200 OK"
                let escaped = Self.jsonEscape(chat)
                bodyData = Data("{\"ok\":true,\"chat\":\"\(escaped)\"}".utf8)
            } else {
                code = "400 Bad Request"
                bodyData = Data("{\"ok\":false,\"error\":\"no_active_chat\"}".utf8)
            }
        case ("GET", "/metrics"):
            code = "200 OK"
            bodyData = metricsJSONProvider?() ?? Data("{}".utf8)
        case ("GET", "/evolution"):
            code = "200 OK"
            bodyData = evolutionJSONProvider?() ?? Data("{}".utf8)
        case ("GET", "/debug/ax-probe"):
            code = "200 OK"
            bodyData = axProbeJSONProvider?() ?? Data("{}".utf8)
        case ("POST", "/evolve"):
            DispatchQueue.main.async { [weak self] in self?.onTriggerEvolution?() }
            code = "200 OK"
            bodyData = Data("{\"ok\":true,\"started\":true}".utf8)
        case ("POST", "/evolution/open"), ("GET", "/evolution/open"):
            DispatchQueue.main.async { [weak self] in self?.onOpenEvolutionCenter?() }
            code = "200 OK"
            bodyData = Data("{\"ok\":true}".utf8)
        case ("POST", "/policy/rollback"):
            let msg = DispatchQueue.main.sync { onRollbackPolicy?() }
            if let msg {
                code = "200 OK"
                let escaped = Self.jsonEscape(msg)
                bodyData = Data("{\"ok\":true,\"message\":\"\(escaped)\"}".utf8)
            } else {
                code = "400 Bad Request"
                bodyData = Data("{\"ok\":false,\"error\":\"rollback_failed\"}".utf8)
            }
        case ("POST", "/update/check"):
            DispatchQueue.main.async { [weak self] in self?.onCheckUpdates?() }
            code = "200 OK"
            bodyData = Data("{\"ok\":true}".utf8)
        case ("POST", "/quit"):
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.onRequestQuit?() }
            code = "200 OK"
            bodyData = Data("{\"ok\":true,\"quitting\":true}".utf8)
        default:
            code = "404 Not Found"
            bodyData = Data("{\"error\":\"not_found\"}".utf8)
        }

        let header = "HTTP/1.1 \(code)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(bodyData)
        response.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                _ = Darwin.send(fd, base, response.count, 0)
            }
        }
    }

    private static func jsonEscape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}
