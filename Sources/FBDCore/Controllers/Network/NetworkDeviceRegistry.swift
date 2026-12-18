import Foundation

/// A saved network device — a TV or AVR the app can address by name instead of
/// repeating brand + host on every command.
///
/// BetterDisplay attaches its smart-device controllers to a display; FBD's
/// network devices are not displays (they have no `CGDirectDisplayID`), so they
/// are kept as a named registry the CLI and the UI both read. That is the honest
/// mapping of the same idea onto FBD's model.
public struct NetworkDevice: Codable, Equatable, Identifiable, Sendable {
    public enum Brand: String, Codable, CaseIterable, Sendable {
        case lg, samsung, philips, yamaha

        /// The word to show a user. FBD's own wording, not a vendor string.
        public var displayName: String {
            switch self {
            case .lg: return "LG webOS"
            case .samsung: return "Samsung"
            case .philips: return "Philips"
            case .yamaha: return "Yamaha"
            }
        }
    }

    /// Stable identifier derived from the name, so a rename is a remove+add
    /// rather than a silent id change.
    public let id: String
    public let name: String
    public let brand: Brand
    public let host: String
    /// Yamaha amplifier zone ("main", "2"…). Nil for the other brands, which
    /// have no zone concept.
    public let zone: String?

    public init(id: String, name: String, brand: Brand, host: String, zone: String? = nil) {
        self.id = id
        self.name = name
        self.brand = brand
        self.host = host
        self.zone = zone
    }
}

/// The saved-network-device registry, persisted as one JSON blob through
/// `Settings.defaults` — the single write path, shared by the app and the CLI.
///
/// The registry is deliberately pure: it validates and stores, and never talks
/// to a device. Reaching one stays the job of the `Network/` controllers.
public enum NetworkDeviceRegistry {
    public enum Failure: Error, Equatable {
        case emptyName
        case duplicateName(String)
        case invalidHost(String)
        case notFound(String)
        case tooMany(Int)

        /// A message suitable for printing to a user.
        public var message: String {
            switch self {
            case .emptyName:
                return "a device name is required"
            case .duplicateName(let name):
                return "a device named '\(name)' already exists"
            case .invalidHost(let host):
                return "'\(host)' is not a usable host — give a hostname or IP address, without a scheme, port or path"
            case .notFound(let name):
                return "no device named '\(name)'"
            case .tooMany(let limit):
                return "the device list is full (\(limit) entries)"
            }
        }
    }

    /// Bound on the persisted list, so a runaway loop cannot grow the blob.
    public static let limit = 32

    // MARK: - Reading

    public static func list(defaults: UserDefaults = Settings.defaults) -> [NetworkDevice] {
        guard let data = defaults.data(forKey: Settings.networkDevicesKey),
              let devices = try? JSONDecoder().decode([NetworkDevice].self, from: data) else {
            return []
        }
        return devices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Look a device up by name, case-insensitively.
    public static func device(named name: String, defaults: UserDefaults = Settings.defaults) -> NetworkDevice? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return list(defaults: defaults).first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    // MARK: - Writing

    public static func add(
        name: String,
        brand: NetworkDevice.Brand,
        host: String,
        zone: String? = nil,
        defaults: UserDefaults = Settings.defaults
    ) -> Result<NetworkDevice, Failure> {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return .failure(.emptyName) }
        guard validatedHost(host) != nil else { return .failure(.invalidHost(host)) }

        var devices = list(defaults: defaults)
        guard !devices.contains(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }) else {
            return .failure(.duplicateName(trimmedName))
        }
        guard devices.count < limit else { return .failure(.tooMany(limit)) }

        let trimmedZone = zone?.trimmingCharacters(in: .whitespacesAndNewlines)
        let device = NetworkDevice(
            id: identifier(for: trimmedName),
            name: trimmedName,
            brand: brand,
            host: validatedHost(host) ?? host,
            zone: (trimmedZone?.isEmpty == false) ? trimmedZone : nil
        )
        devices.append(device)
        save(devices, defaults: defaults)
        return .success(device)
    }

    /// Remove by name. Returns false when nothing matched.
    @discardableResult
    public static func remove(named name: String, defaults: UserDefaults = Settings.defaults) -> Bool {
        var devices = list(defaults: defaults)
        let before = devices.count
        devices.removeAll { $0.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }
        guard devices.count != before else { return false }
        save(devices, defaults: defaults)
        return true
    }

    // MARK: - Validation

    /// A host the controllers can safely interpolate into a URL.
    ///
    /// Fail-closed: this is a *host*, not a URL, so anything that could change
    /// the request's target is refused — a scheme, a path, credentials, a query,
    /// a fragment, whitespace, or a `:port` suffix (the port is the caller's
    /// parameter, not part of the host). Letters, digits, `.`, `-`, `_` and `:`
    /// are allowed so IPv6 literals still work.
    public static func validatedHost(_ raw: String) -> String? {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, host.count <= 253 else { return nil }
        guard !host.contains("://") else { return nil }
        guard host.rangeOfCharacter(from: CharacterSet(charactersIn: "/@#?\\ \t\n\r")) == nil else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.:-_[]")
        guard host.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard !host.hasPrefix("."), !host.hasPrefix("-"), !host.hasSuffix(".") else { return nil }

        // Brackets are only legal around a complete IPv6 literal (`[fe80::1]`), never mid-string.
        let hasOpen = host.contains("[")
        let hasClose = host.contains("]")
        if hasOpen || hasClose {
            guard host.hasPrefix("["), host.hasSuffix("]"), host.count > 2 else { return nil }
            let inner = String(host.dropFirst().dropLast())
            guard !inner.contains("["), !inner.contains("]") else { return nil }
            var addr6 = in6_addr()
            guard inet_pton(AF_INET6, inner, &addr6) == 1 else { return nil }
            guard !isDisallowedIPv6(addr6) else { return nil }
            return host
        }

        // Any bare host containing `:` must be a valid bare IPv6 literal (not `host:port` or `host:foo`).
        if host.contains(":") {
            var addr6 = in6_addr()
            guard inet_pton(AF_INET6, host, &addr6) == 1 else { return nil }
            guard !isDisallowedIPv6(addr6) else { return nil }
            return host
        }

        // Check IPv4 literal (reject loopback 127.0.0.0/8, unspecified 0.0.0.0, and link-local metadata 169.254.169.254).
        var addr4 = in_addr()
        if inet_pton(AF_INET, host, &addr4) == 1 {
            let ip = UInt32(bigEndian: addr4.s_addr)
            let firstOctet = (ip >> 24) & 0xFF
            if firstOctet == 127 || ip == 0 || ip == 0xA9FE_A9FE { return nil }
            return host
        }

        // Hostname: reject loopback names and malformed labels.
        let lowered = host.lowercased()
        if lowered == "localhost" || lowered.hasSuffix(".localhost") { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty, labels.allSatisfy({ label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
        }) else {
            return nil
        }
        return host
    }

    private static func isDisallowedIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return true }
        let allZero = bytes.allSatisfy { $0 == 0 }
        let isLoopback = bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1
        // IPv4-mapped IPv6 (::ffff:127.0.0.1 / ::ffff:0.0.0.0 / ::ffff:169.254.169.254)
        let isV4Mapped = bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF
        if isV4Mapped {
            let ip = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            if (ip >> 24) == 127 || ip == 0 || ip == 0xA9FE_A9FE { return true }
        }
        return allZero || isLoopback
    }

    /// A filesystem-and-UserDefaults-safe identifier derived from the name.
    static func identifier(for name: String) -> String {
        let lowered = name.lowercased()
        let mapped = lowered.map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        let collapsed = String(mapped).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? "device" : collapsed
    }

    private static func save(_ devices: [NetworkDevice], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        defaults.set(data, forKey: Settings.networkDevicesKey)
    }
}
