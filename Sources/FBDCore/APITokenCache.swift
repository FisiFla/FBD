import Foundation

/// The HTTP API token, resolved off the main actor and served from memory.
///
/// `Settings.httpAPIToken` reads the login Keychain, and `SecItemCopyMatching`
/// blocks on a modal "allow access?" prompt when the calling binary is not in
/// the item's access control list. On the main actor that prompt freezes the
/// whole app — the menu bar, the settings window, and the HTTP API, because
/// every request waits for the main actor to answer it.
///
/// So the token is read once, off the main actor, and cached; afterwards the
/// Keychain is not touched at all.
///
/// `resolve()` may block on that prompt. **Never call it from the main
/// actor** — call `peek()` there instead, which fails closed when the token
/// has not been resolved yet.
public final class APITokenCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: String?
    private var isWarming = false
    private var lastInvalidation: Date = .distantPast
    private let read: () -> String

    /// - Parameter read: how the token is fetched. The default reads the
    ///   Keychain; tests inject a closure.
    public init(read: @escaping () -> String = { Settings.httpAPIToken }) {
        self.read = read
    }

    /// The token if it has already been resolved — never touches the Keychain,
    /// so it is safe to call from the main actor or a non-blocking HTTP handler.
    /// `nil` means "not resolved yet": a caller that cannot wait must fail closed.
    public func peek() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    /// Kick off at most one background `resolve()` if the cache is empty so
    /// callers can fail closed with 401 immediately while a Keychain prompt is
    /// waiting for the user without blocking the HTTP server queue.
    public func warmInBackground() {
        lock.lock()
        if cached != nil || isWarming {
            lock.unlock()
            return
        }
        isWarming = true
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            _ = self.resolve()
            self.lock.lock()
            self.isWarming = false
            self.lock.unlock()
        }
    }

    /// The token, resolving it on a miss.
    ///
    /// May block on a Keychain access prompt, so it must not run on the main
    /// actor. The read happens under the lock, so at most one prompt is ever
    /// outstanding: a second caller waits for the first instead of raising a
    /// second dialog.
    public func resolve() -> String {
        lock.lock()
        if let cached {
            lock.unlock()
            return cached
        }
        // Deliberately under the lock — one prompt at a time.
        let token = read()
        cached = token
        lock.unlock()
        return token
    }

    /// Drop the cached token — the item was deleted or rotated.
    public func invalidate() {
        lock.lock()
        cached = nil
        lastInvalidation = Date()
        lock.unlock()
    }

    /// Rate-limited invalidation for 401 responses: prevents an unauthenticated
    /// local client from triggering repeated Keychain IPC/prompts on every bad
    /// request while still picking up genuine token rotations.
    public func invalidateIfAllowed(minInterval: TimeInterval = 30, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard now.timeIntervalSince(lastInvalidation) >= minInterval else { return }
        cached = nil
        lastInvalidation = now
    }
}
