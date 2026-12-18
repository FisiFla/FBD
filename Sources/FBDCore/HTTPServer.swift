import Foundation
import Network
import os

private let log = Logger(subsystem: "dev.fisifla.fbd", category: "HTTPServer")

/// Minimal HTTP/1.1 server (NWListener) exposing the FBD control API.
/// Endpoints (JSON):
///   GET  /api/displays                — display list
///   GET  /api/displays/<id>           — display info
///   POST /api/displays/<id>/brightness {"value": 0…1}
///   POST /api/displays/<id>/volume    {"value": 0…1}
///   POST /api/displays/<id>/mute      {"muted": bool}
///   POST /api/displays/<id>/input     {"source": n}
///   POST /api/displays/<id>/mode      {"width": n, "height": n, "hz": n}
///   POST /api/displays/<id>/xdr       {"nits": n} | {"enabled": false}
///   POST /api/virtual/create          {"name": s, "width": n, "height": n, "hz": n}
///   POST /api/virtual/destroy         {"id": s}
public final class HTTPServer {
    private let stateLock = NSLock()
    private var _listener: NWListener?
    private let queue = DispatchQueue(label: "dev.fisifla.fbd.http")
    /// Concurrent queue for invoking the request handler so one slow request
    /// (e.g. a DDC read or main-actor wait) never stalls `queue` or idle timers.
    private let handlerQueue = DispatchQueue(label: "dev.fisifla.fbd.http.handler", attributes: .concurrent)
    private var _handler: ((String, String, String?, [String: String]) -> (Int, String))?
    /// Requested port (0 = ephemeral); used until the listener reports its port.
    private var _requestedPort: UInt16 = 0
    private var _isRunning = false

    /// Connections that send no data for this long are dropped (idle
    /// resource hygiene — a local client can otherwise hold a connection
    /// forever).
    public var idleTimeout: TimeInterval = 10

    /// Hard total-request deadline (never reset on incoming chunks) to prevent
    /// slowloris clients from holding connection slots indefinitely.
    public var maxRequestDuration: TimeInterval = 15

    /// True while a listener is active. start() is restart-safe: calling it
    /// while running stops the previous listener first.
    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isRunning
    }

    /// Open connections (thread-confined to `queue`); extras are refused so a
    /// local client cannot exhaust file descriptors.
    private var openConnections = 0
    public var maxConnections = 32

    /// Per-connection bookkeeping (thread-confined to `queue`).
    private final class ConnectionState {
        var sentContinue = false
        var idleWorkItem: DispatchWorkItem?
        var deadlineWorkItem: DispatchWorkItem?
        func cancelTimers() {
            idleWorkItem?.cancel()
            idleWorkItem = nil
            deadlineWorkItem?.cancel()
            deadlineWorkItem = nil
        }
    }

    public var port: UInt16 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _listener?.port?.rawValue ?? _requestedPort
    }

    public init() {}

    /// Start listening on 127.0.0.1. `handler(requestMethod, requestPath, requestBody, requestHeaders) -> (statusCode, responseBody)`.
    /// `onReady` is invoked once the listener is ready (immediately for fixed
    /// ports; after binding for ephemeral port 0) with the actual port.
    @discardableResult
    public func start(
        port: UInt16 = 0,
        handler: @escaping (String, String, String?, [String: String]) -> (Int, String),
        onReady: ((UInt16) -> Void)? = nil
    ) -> Bool {
        // Restart-safe: replace any existing listener (port changes).
        if isRunning {
            stop()
        }
        stateLock.lock()
        _handler = handler
        _requestedPort = port
        stateLock.unlock()
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? 0)
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    onReady?(listener.port?.rawValue ?? port)
                case .failed(let error):
                    log.error("listener failed: \(error)")
                default:
                    break
                }
            }
            listener.start(queue: queue)
            stateLock.lock()
            _listener = listener
            _isRunning = true
            stateLock.unlock()
            log.info("HTTP server listening on 127.0.0.1:\(listener.port?.rawValue ?? 0)")
            return true
        } catch {
            log.error("HTTP server start failed: \(error)")
            return false
        }
    }

    public func stop() {
        stateLock.lock()
        let listener = _listener
        _listener = nil
        _isRunning = false
        stateLock.unlock()
        listener?.cancel()
    }

    // MARK: - Connection handling

    private func accept(_ connection: NWConnection) {
        guard openConnections < maxConnections else {
            log.warning("too many connections — refusing")
            connection.cancel()
            return
        }
        openConnections += 1
        let state = ConnectionState()
        connection.stateUpdateHandler = { [weak self, weak state] newState in
            switch newState {
            case .cancelled:
                state?.cancelTimers()
                self?.openConnections -= 1
            case .failed:
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
        let deadlineWork = DispatchWorkItem { [weak connection] in
            connection?.cancel()
        }
        state.deadlineWorkItem = deadlineWork
        queue.asyncAfter(deadline: .now() + maxRequestDuration, execute: deadlineWork)
        scheduleIdleTimeout(connection, state: state)
        receive(connection, buffer: Data(), state: state)
    }

    /// Reset the idle timer: the connection is dropped when no data arrives
    /// within `idleTimeout`.
    private func scheduleIdleTimeout(_ connection: NWConnection, state: ConnectionState) {
        state.idleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak connection] in
            connection?.cancel()
        }
        state.idleWorkItem = work
        queue.asyncAfter(deadline: .now() + idleTimeout, execute: work)
    }

    /// Cap request buffering so a local client cannot grow memory without bound.
    private static let maxRequestBytes = 1_048_576
    /// Cap header section size separately so header floods are rejected early.
    private static let maxHeaderBytes = 16 * 1024

    private func receive(_ connection: NWConnection, buffer: Data, state: ConnectionState, head: RequestHead? = nil) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if data != nil {
                // Data arrived: keep the connection alive.
                self.scheduleIdleTimeout(connection, state: state)
            }
            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }
            if let error {
                log.debug("connection error: \(error)")
                connection.cancel()
                return
            }
            if accumulated.count > Self.maxRequestBytes {
                log.warning("request too large — closing connection")
                connection.cancel()
                return
            }
            // Headers and body can arrive in separate TCP segments: only
            // respond once the full Content-Length body has been received.
            var resolvedHead = head
            if let headerRange = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerLength = accumulated.distance(from: accumulated.startIndex, to: headerRange.lowerBound)
                if headerLength > Self.maxHeaderBytes {
                    self.sendResponse(connection, status: 431, body: #"{"error":"request header fields too large"}"#)
                    return
                }
                // Parse the header block exactly once and carry the result
                // through the receive loop — a request split over several TCP
                // segments must not re-parse the same headers per segment.
                if resolvedHead == nil {
                    guard let headerText = String(data: accumulated[..<headerRange.lowerBound], encoding: .utf8) else {
                        self.sendResponse(connection, status: 400, body: #"{"error":"malformed headers"}"#)
                        return
                    }
                    switch self.parseHead(headerText) {
                    case .success(let parsed):
                        resolvedHead = parsed
                    case .failure(let error):
                        self.sendResponse(connection, status: 400, body: #"{"error":"\#(error.message)"}"#)
                        return
                    }
                }
                let head = resolvedHead!
                let receivedBody = accumulated.distance(from: headerRange.upperBound, to: accumulated.endIndex)
                let bodyComplete = receivedBody >= head.contentLength

                // Reject declared-oversized bodies immediately instead of
                // buffering toward the cap (memory + slow-loris hygiene).
                if head.contentLength > Self.maxRequestBytes {
                    log.warning("declared Content-Length \(head.contentLength) exceeds limit")
                    sendResponse(connection, status: 413, body: #"{"error":"payload too large"}"#)
                    return
                }

                // Honor Expect: 100-continue so clients send the body (curl
                // and URLSession otherwise wait for the interim response).
                if !state.sentContinue, !bodyComplete, !isComplete,
                   head.headers["expect"]?.lowercased() == "100-continue" {
                    connection.send(
                        content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),
                        completion: .contentProcessed { _ in
                            state.sentContinue = true
                            self.receive(connection, buffer: accumulated, state: state, head: head)
                        }
                    )
                    return
                }

                if bodyComplete {
                    state.cancelTimers()
                    self.respond(connection, request: accumulated, headerRange: headerRange, head: head)
                    return
                }
                if isComplete {
                    // Premature EOF before declared Content-Length arrived.
                    self.sendResponse(connection, status: 400, body: #"{"error":"incomplete request body"}"#)
                    return
                }
            } else {
                if accumulated.count > Self.maxHeaderBytes {
                    self.sendResponse(connection, status: 431, body: #"{"error":"request header fields too large"}"#)
                    return
                }
                if isComplete {
                    self.respond(connection, request: accumulated, headerRange: nil, head: resolvedHead)
                    return
                }
            }
            self.receive(connection, buffer: accumulated, state: state, head: resolvedHead)
        }
    }

    /// Parsed request head: lowercased header names + declared body length.
    private struct RequestHead {
        let headers: [String: String]
        let contentLength: Int
    }

    private struct HeadParseError: Error {
        let message: String
    }

    private static let uniqueHeaders: Set<String> = ["host", "origin", "content-length"]

    private func parseHead(_ headerText: String) -> Result<RequestHead, HeadParseError> {
        var headers: [String: String] = [:]
        var contentLength = 0
        for line in headerText.split(separator: "\r\n", omittingEmptySubsequences: false).dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let name = String(pair[0]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(pair[1]).trimmingCharacters(in: .whitespaces)
            if name == "transfer-encoding" {
                return .failure(HeadParseError(message: "transfer-encoding is not supported"))
            }
            if Self.uniqueHeaders.contains(name), headers[name] != nil {
                return .failure(HeadParseError(message: "duplicate \(name) header"))
            }
            headers[name] = value
            if name == "content-length" {
                guard let parsed = Int(value), parsed >= 0 else {
                    return .failure(HeadParseError(message: "invalid content-length"))
                }
                contentLength = parsed
            }
        }
        return .success(RequestHead(headers: headers, contentLength: contentLength))
    }

    private func respond(_ connection: NWConnection, request: Data, headerRange: Range<Data.Index>?, head: RequestHead?) {
        let headData = headerRange.map { request[..<$0.lowerBound] } ?? request[...]
        guard let headText = String(data: headData, encoding: .utf8) else {
            connection.cancel()
            return
        }
        let lines = headText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            connection.cancel()
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            connection.cancel()
            return
        }
        let method = String(parts[0])
        var path = String(parts[1])
        var body: String?
        let headers = head?.headers ?? [:]
        if let headerRange {
            let rawBody = request[headerRange.upperBound...]
            let expectedLength = head?.contentLength ?? rawBody.count
            let bodySlice = rawBody.prefix(expectedLength)
            if !bodySlice.isEmpty {
                guard let bodyText = String(data: bodySlice, encoding: .utf8) else {
                    sendResponse(connection, status: 400, body: #"{"error":"body must be UTF-8"}"#)
                    return
                }
                body = bodyText
            }
        }
        // Strip query string.
        if let q = path.firstIndex(of: "?") {
            path = String(path[..<q])
        }

        // DNS-rebinding / browser defence: only accept requests addressed to
        // this server's loopback authority, and refuse anything tagged with
        // an Origin header (even an empty one; fbdcli and curl never send one).
        // No CORS headers are emitted, so pages cannot read responses either.
        guard hostIsLoopbackAuthority(headers["host"]) else {
            sendResponse(connection, status: 403, body: #"{"error":"forbidden host"}"#)
            return
        }
        if headers["origin"] != nil {
            sendResponse(connection, status: 403, body: #"{"error":"cross-origin requests are not allowed"}"#)
            return
        }

        stateLock.lock()
        let activeHandler = _handler
        stateLock.unlock()

        let started = Date()
        handlerQueue.async { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            let (status, responseBody) = activeHandler?(method, path, body, headers) ?? (404, #"{"error":"not found"}"#)
            let latencyMs = Int(Date().timeIntervalSince(started) * 1000)
            log.debug("\(method) \(path) -> \(status) (\(latencyMs) ms)")
            self.queue.async {
                self.sendResponse(connection, status: status, body: responseBody)
            }
        }
    }

    /// Write a complete JSON response and close the connection.
    private func sendResponse(_ connection: NWConnection, status: Int, body: String) {
        let statusText: String
        switch status {
        case 200: statusText = "OK"
        case 201: statusText = "Created"
        case 204: statusText = "No Content"
        case 400: statusText = "Bad Request"
        case 401: statusText = "Unauthorized"
        case 403: statusText = "Forbidden"
        case 404: statusText = "Not Found"
        case 405: statusText = "Method Not Allowed"
        case 413: statusText = "Payload Too Large"
        case 431: statusText = "Request Header Fields Too Large"
        case 503: statusText = "Service Unavailable"
        default: statusText = "Error"
        }
        let response = """
        HTTP/1.1 \(status) \(statusText)\r
        Content-Type: application/json\r
        Content-Length: \(body.utf8.count)\r
        Connection: close\r
        \r
        \(body)
        """
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// True when `host` is exactly 127.0.0.1, localhost or [::1] on this
    /// server's port.
    private func hostIsLoopbackAuthority(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        let p = port
        return ["127.0.0.1:\(p)", "localhost:\(p)", "[::1]:\(p)"].contains(host)
    }
}
