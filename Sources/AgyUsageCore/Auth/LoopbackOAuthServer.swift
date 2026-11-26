import Foundation
import Network

/// Ephemeral localhost HTTP loopback listener (`127.0.0.1:<port>`) for Google OAuth 2.0 PKCE callbacks.
public final class LoopbackOAuthServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.beomi.AgyUsageWidget.oauth-loopback")
    private var listener: NWListener?
    private var activeConnections: [NWConnection] = []
    private var continuation: CheckedContinuation<String, Error>?
    private var expectedState: String?
    private var timeoutWorkItem: DispatchWorkItem?
    private var isFinished = false

    public init() {}

    deinit {
        stop()
    }

    /// Starts listening on `127.0.0.1` with an ephemeral OS-assigned port and returns the port number.
    public func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: .any
        )

        let listener = try NWListener(using: params)
        self.listener = listener

        return try await withCheckedThrowingContinuation { portCont in
            let gate = OnceGate()
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue, gate.tryEnter() {
                        portCont.resume(returning: port)
                    }
                case .failed(let error):
                    if gate.tryEnter() {
                        portCont.resume(throwing: AuthError.oauthServerFailed(error.localizedDescription))
                    }
                    self.finish(with: .failure(AuthError.oauthServerFailed(error.localizedDescription)))
                case .cancelled:
                    if gate.tryEnter() {
                        portCont.resume(throwing: AuthError.oauthCancelled)
                    }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            listener.start(queue: queue)
        }
    }

    /// Waits for the single OAuth callback containing `code` and matching `state`.
    public func waitForCallback(expectedState: String, timeout: TimeInterval = 180) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: AuthError.oauthCancelled)
                    return
                }
                self.expectedState = expectedState
                self.continuation = cont

                let timeoutItem = DispatchWorkItem { [weak self] in
                    self?.finish(with: .failure(AuthError.oauthTimeout))
                }
                self.timeoutWorkItem = timeoutItem
                self.queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.cleanupLocked()
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        activeConnections.append(connection)
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var combined = buffer
            if let data {
                combined.append(data)
            }

            if let requestLineEnd = combined.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = combined[..<requestLineEnd.upperBound]
                self.processHTTPRequest(headerData, on: connection)
                return
            }

            if isComplete || error != nil || combined.count > 16_384 {
                if !combined.isEmpty {
                    self.processHTTPRequest(combined, on: connection)
                } else {
                    connection.cancel()
                }
                return
            }

            self.receiveRequest(on: connection, buffer: combined)
        }
    }

    private func processHTTPRequest(_ data: Data, on connection: NWConnection) {
        guard let raw = String(data: data, encoding: .utf8),
              let firstLine = raw.components(separatedBy: "\r\n").first else {
            sendHTTPResponse(
                on: connection,
                status: "400 Bad Request",
                title: "Invalid Request",
                body: "Malformed OAuth callback request."
            )
            return
        }

        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendHTTPResponse(
                on: connection,
                status: "400 Bad Request",
                title: "Invalid Request",
                body: "Malformed HTTP request line."
            )
            return
        }

        let target = String(parts[1])
        guard let components = URLComponents(string: "http://127.0.0.1\(target)") else {
            sendHTTPResponse(
                on: connection,
                status: "400 Bad Request",
                title: "Invalid Request",
                body: "Could not parse callback URL."
            )
            return
        }

        if components.path == "/favicon.ico" {
            sendHTTPResponse(on: connection, status: "404 Not Found", title: "Not Found", body: "")
            return
        }

        let queryItems = components.queryItems ?? []
        let query = Dictionary(queryItems.compactMap { item in
            item.value.map { (item.name, $0) }
        }, uniquingKeysWith: { first, _ in first })

        if let errorParam = query["error"] {
            let desc = query["error_description"] ?? errorParam
            sendHTTPResponse(
                on: connection,
                status: "400 Bad Request",
                title: "Sign-in Failed",
                body: "Google OAuth returned an error: \(desc). You can close this window."
            )
            let mappedError: AuthError = (errorParam == "access_denied")
                ? .oauthCancelled
                : .tokenExchangeFailed(desc)
            finish(with: .failure(mappedError))
            return
        }

        guard let state = query["state"], state == expectedState else {
            sendHTTPResponse(
                on: connection,
                status: "400 Bad Request",
                title: "Verification Failed",
                body: "OAuth state mismatch. Please retry sign-in from Agy Usage."
            )
            finish(with: .failure(AuthError.oauthStateMismatch))
            return
        }

        guard let code = query["code"], !code.isEmpty else {
            sendHTTPResponse(
                on: connection,
                status: "400 Bad Request",
                title: "Missing Code",
                body: "Authorization code missing from callback."
            )
            finish(with: .failure(AuthError.tokenExchangeFailed("Missing authorization code.")))
            return
        }

        sendHTTPResponse(
            on: connection,
            status: "200 OK",
            title: "Agy Usage Connected",
            body: "Google sign-in succeeded. You can close this tab and return to Agy Usage."
        )
        finish(with: .success(code))
    }

    private func sendHTTPResponse(
        on connection: NWConnection,
        status: String,
        title: String,
        body: String
    ) {
        let html = """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>\(title)</title>
        <style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;display:flex;align-items:center;justify-content:center;height:90vh;background:#111;color:#f5f5f7;margin:0}main{text-align:center;max-width:420px;padding:24px;border-radius:12px;background:#1c1c1e;border:1px solid #2c2c2e}h1{font-size:18px;margin:0 0 8px}p{font-size:13px;color:#aeaeb2;line-height:1.45;margin:0}</style>
        </head><body><main><h1>\(title)</h1><p>\(body)</p></main></body></html>
        """
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
        let data = Data(response.utf8)
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func finish(with result: Result<String, Error>) {
        queue.async { [weak self] in
            guard let self, !self.isFinished else { return }
            self.isFinished = true
            let cont = self.continuation
            self.continuation = nil
            self.timeoutWorkItem?.cancel()
            self.timeoutWorkItem = nil
            // Allow response flush before closing listener
            self.queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.cleanupLocked()
            }
            cont?.resume(with: result)
        }
    }

    private func cleanupLocked() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        for conn in activeConnections {
            conn.cancel()
        }
        activeConnections.removeAll()
        listener?.cancel()
        listener = nil
    }
}

private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false

    func tryEnter() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !entered else { return false }
        entered = true
        return true
    }
}
