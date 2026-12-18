import Foundation

/// The HTTP request a routed CLI command maps to (method, path, JSON body).
/// Equatable via NSDictionary comparison so tests can assert payloads.
public struct HTTPRoutingPlan: Equatable {
    public let method: String
    public let path: String
    public let payload: [String: Any]?

    public init(method: String, path: String, payload: [String: Any]?) {
        self.method = method
        self.path = path
        self.payload = payload
    }

    public static func == (lhs: HTTPRoutingPlan, rhs: HTTPRoutingPlan) -> Bool {
        lhs.method == rhs.method
            && lhs.path == rhs.path
            && NSDictionary(dictionary: lhs.payload ?? [:]).isEqual(to: rhs.payload ?? [:])
    }
}

/// Usage/validation error carrying the CLI's exact message.
public struct HTTPRoutingError: Error, Equatable {
    public let message: String
    public init(message: String) { self.message = message }
}

/// Pure mapping from CLI command arguments to the app's HTTP API requests.
///
/// The routed CLI commands (`fbdcli list`, `fbdcli brightness 1 60`, …) all
/// translate to a GET/POST on the app's local API. This builder is the
/// single source of that mapping — extracted from `fbdcli/HTTPRouting.swift`
/// so the URL/method/payload derivation and its validation are unit-tested
/// without a running app. Failures carry the exact usage message the CLI
/// prints.
public enum HTTPRoutingPlanBuilder {
    /// The commands the HTTP routing supports — the single source for "can
    /// this command go over the app API?" The routed CLI path consults this
    /// directly, so a command added here needs a plan case and a routed
    /// handler (HTTPRouting asserts on drift).
    public static let supportedCommands: Set<Command> = [
        .list, .info, .brightness, .contrast, .volume, .mute, .input,
        .caps, .modes, .setMode, .xdr, .virtual, .rotate, .filter,
        .hidpi, .gammaFloor, .display,
    ]

    /// Whether *this* invocation has an HTTP route.
    ///
    /// `supportedCommands` says which commands can go over the app's API;
    /// this says whether the invocation at hand can. Three of them have a
    /// form the app's API does not expose, and those answer locally from
    /// the settings the app and the CLI share:
    ///
    /// - `hidpi … --preview` prints the ladder, which is computed from the
    ///   display's own modes;
    /// - the bare `gamma-floor <id>` reports the blend's state;
    /// - `display --list-remembered` lists the remembered displays.
    public static func hasRoute(_ command: Command, args: [String]) -> Bool {
        guard supportedCommands.contains(command) else { return false }
        switch command {
        case .hidpi:
            return !args.contains("--preview")
        case .gammaFloor:
            guard case .success(let parsed) = GammaFloorArgs.parse(args) else { return false }
            if case .set = parsed.action { return true }
            return false
        case .display:
            return !args.contains("--list-remembered")
        default:
            return true
        }
    }

    /// Plan the request for a routable command. `args` are the CLI arguments
    /// after the command word (same shape `HTTPRouting.route` receives).
    /// `.failure(message)` means invalid arguments; the message is the CLI's
    /// usage text.
    /// Validate a display ID segment before placing it into `/api/displays/<id>`
    /// so untrusted CLI arguments cannot inject extra path segments (`1/controls`).
    private static func validatedDisplayID(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.hasPrefix("0x") || raw.hasPrefix("0X") {
            guard UInt32(raw.dropFirst(2), radix: 16) != nil else { return nil }
            return raw
        }
        guard UInt32(raw) != nil else { return nil }
        return raw
    }

    public static func plan(for command: Command, args: [String]) -> Result<HTTPRoutingPlan, HTTPRoutingError> {
        switch command {
        case .list:
            return .success(HTTPRoutingPlan(method: "GET", path: "/api/displays", payload: nil))

        case .info, .caps, .modes:
            guard let id = validatedDisplayID(args.first) else {
                return .failure(HTTPRoutingError(message: "fbdcli: \(command.rawValue): display id required"))
            }
            let path = "/api/displays/\(id)"
            let suffix = command == .caps ? "/caps" : ""
            return .success(HTTPRoutingPlan(method: "GET", path: path + suffix, payload: nil))

        case .brightness, .contrast, .volume:
            guard let id = validatedDisplayID(args.first) else {
                return .failure(HTTPRoutingError(message: "fbdcli: \(command.rawValue): display id required"))
            }
            guard args.count >= 2 else {
                // Read-back: the app's display JSON carries brightness;
                // contrast/volume live under /controls.
                let path = command == .brightness
                    ? "/api/displays/\(id)"
                    : "/api/displays/\(id)/controls"
                return .success(HTTPRoutingPlan(method: "GET", path: path, payload: nil))
            }
            guard let value = Double(args[1]), value.isFinite, (0...100).contains(value) else {
                return .failure(HTTPRoutingError(message: "fbdcli: \(command.rawValue): expected 0-100"))
            }
            return .success(HTTPRoutingPlan(
                method: "POST",
                path: "/api/displays/\(id)/\(command.rawValue)",
                payload: ["value": value / 100.0]
            ))

        case .mute:
            guard let id = validatedDisplayID(args.first) else {
                return .failure(HTTPRoutingError(message: "fbdcli: mute: display id required"))
            }
            guard args.count >= 2 else {
                return .success(HTTPRoutingPlan(method: "GET", path: "/api/displays/\(id)/controls", payload: nil))
            }
            let muted: Bool
            switch args[1] {
            case "on": muted = true
            case "off": muted = false
            default:
                return .failure(HTTPRoutingError(message: "fbdcli: mute: expected on or off (got '\(args[1])')"))
            }
            return .success(HTTPRoutingPlan(
                method: "POST",
                path: "/api/displays/\(id)/mute",
                payload: ["muted": muted]
            ))

        case .input:
            guard let id = validatedDisplayID(args.first) else {
                return .failure(HTTPRoutingError(message: "fbdcli: input: display id required"))
            }
            guard args.count >= 2 else {
                return .success(HTTPRoutingPlan(method: "GET", path: "/api/displays/\(id)/controls", payload: nil))
            }
            guard let source = UInt16(args[1]) else {
                return .failure(HTTPRoutingError(message: "fbdcli: input: source must be a number (got '\(args[1])')"))
            }
            return .success(HTTPRoutingPlan(
                method: "POST",
                path: "/api/displays/\(id)/input",
                payload: ["source": source]
            ))

        case .setMode:
            guard let id = validatedDisplayID(args.first), args.count >= 2 else {
                return .failure(HTTPRoutingError(message: "fbdcli: set-mode: expected <id> <W>x<H>[@<hz>]"))
            }
            let spec = args[1]
            let parts = spec.lowercased().split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
            let dims = parts[0].split(separator: "x")
            guard dims.count == 2, let width = Int(dims[0]), width > 0, let height = Int(dims[1]), height > 0 else {
                return .failure(HTTPRoutingError(message: "fbdcli: set-mode: expected <W>x<H>[@<hz>] (got '\(spec)')"))
            }
            var payload: [String: Any] = ["width": width, "height": height]
            if parts.count > 1 {
                guard let parsed = Double(parts[1]), parsed.isFinite, parsed > 0 else {
                    return .failure(HTTPRoutingError(message: "fbdcli: set-mode: hz must be a positive number (got '\(parts[1])')"))
                }
                payload["hz"] = parsed
            }
            return .success(HTTPRoutingPlan(method: "POST", path: "/api/displays/\(id)/mode", payload: payload))

        case .xdr:
            guard let id = validatedDisplayID(args.first) else {
                return .failure(HTTPRoutingError(message: "fbdcli: xdr: display id required"))
            }
            guard args.count >= 2 else {
                return .success(HTTPRoutingPlan(method: "GET", path: "/api/displays/\(id)", payload: nil))
            }
            if args[1] == "off" {
                return .success(HTTPRoutingPlan(method: "POST", path: "/api/displays/\(id)/xdr", payload: ["enabled": false]))
            }
            guard let nits = Int(args[1]), nits > 0 else {
                return .failure(HTTPRoutingError(message: "fbdcli: xdr: expected a nits value or 'off' (got '\(args[1])')"))
            }
            return .success(HTTPRoutingPlan(method: "POST", path: "/api/displays/\(id)/xdr", payload: ["nits": nits]))

        case .rotate:
            guard let id = validatedDisplayID(args.first) else {
                return .failure(HTTPRoutingError(message: "fbdcli: rotate: display id required"))
            }
            guard args.count >= 2, let degrees = Int(args[1]), [0, 90, 180, 270].contains(degrees) else {
                return .failure(HTTPRoutingError(message: "fbdcli: rotate: expected <0|90|180|270> (got '\(args.count >= 2 ? args[1] : "")')"))
            }
            return .success(HTTPRoutingPlan(method: "POST", path: "/api/displays/\(id)/rotate", payload: ["degrees": degrees]))

        case .filter:
            guard let id = validatedDisplayID(args.first) else {
                return .failure(HTTPRoutingError(message: "fbdcli: filter: display id required"))
            }
            let filterArgs = Array(args.dropFirst())
            if filterArgs.first == "off" {
                return .success(HTTPRoutingPlan(method: "POST", path: "/api/displays/\(id)/filter", payload: ["off": true]))
            }
            switch ScreenFilterArgs.parse(filterArgs) {
            case .failure(let failure):
                return .failure(HTTPRoutingError(message: "fbdcli: filter: \(failure.message)"))
            case .success(let parsed):
                return .success(HTTPRoutingPlan(method: "POST", path: "/api/displays/\(id)/filter", payload: parsed.payload))
            }

        case .virtual:
            guard let action = args.first else {
                return .failure(HTTPRoutingError(message: "fbdcli: virtual: action required (list|create|destroy)"))
            }
            switch action {
            case "list":
                return .success(HTTPRoutingPlan(method: "GET", path: "/api/virtual", payload: nil))
            case "create":
                guard args.count >= 3 else {
                    return .failure(HTTPRoutingError(message: "fbdcli: virtual create: expected <name> <W>x<H>[@<hz>]"))
                }
                let name = args[1]
                let spec = args[2]
                let parts = spec.lowercased().split(separator: "@")
                let dims = parts[0].split(separator: "x")
                guard dims.count == 2, let width = UInt32(dims[0]), let height = UInt32(dims[1]) else {
                    return .failure(HTTPRoutingError(message: "fbdcli: virtual create: expected <W>x<H>[@<hz>] (got '\(spec)')"))
                }
                // Validated rather than left optional: `Double(parts[1])` returns
                // nil for a non-numeric rate, and coercing that into the payload's
                // Any sends something JSONSerialization cannot encode — a confusing
                // runtime failure instead of a message naming the bad argument.
                let hz: Double
                if parts.count > 1 {
                    guard let parsed = Double(parts[1]), parsed.isFinite, parsed > 0 else {
                        return .failure(HTTPRoutingError(message: "fbdcli: virtual create: hz must be a number (got '\(parts[1])')"))
                    }
                    hz = parsed
                } else {
                    hz = 60
                }
                var payload: [String: Any] = ["name": name, "width": width, "height": height, "hz": hz]
                if args.contains("--hdr") { payload["isHDR"] = true }
                return .success(HTTPRoutingPlan(method: "POST", path: "/api/virtual/create", payload: payload))
            case "destroy":
                guard args.count >= 2 else {
                    return .failure(HTTPRoutingError(message: "fbdcli: virtual destroy: expected <id-or-name>"))
                }
                return .success(HTTPRoutingPlan(method: "POST", path: "/api/virtual/destroy", payload: ["id": args[1]]))
            default:
                return .failure(HTTPRoutingError(message: "fbdcli: virtual: unknown action '\(action)' (list|create|destroy)"))
            }

        case .hidpi:
            switch HiDPIArgs.parse(args) {
            case .failure(let failure):
                return .failure(HTTPRoutingError(message: "fbdcli: hidpi: \(failure.message)"))
            case .success(let parsed):
                guard !parsed.preview else {
                    // The preview prints the ladder and installs nothing; it
                    // is answered locally, never over the API.
                    return .failure(HTTPRoutingError(message: "fbdcli: hidpi: --preview is answered locally"))
                }
                return .success(HTTPRoutingPlan(
                    method: "POST",
                    path: "/api/displays/\(parsed.displayID)/hidpi",
                    payload: ["operation": parsed.operation.rawValue]
                ))
            }

        case .gammaFloor:
            switch GammaFloorArgs.parse(args) {
            case .failure(let failure):
                return .failure(HTTPRoutingError(message: "fbdcli: gamma-floor: \(failure.message)"))
            case .success(let parsed):
                guard case .set(let enabled, let thresholdPercent) = parsed.action else {
                    // The bare form reports the state; there is no route for it.
                    return .failure(HTTPRoutingError(message: "fbdcli: gamma-floor: the bare form is answered locally"))
                }
                var payload: [String: Any] = ["enabled": enabled]
                // The threshold is a fraction on the wire and a percentage on
                // the command line — the same conversion the other percentage
                // commands do.
                if let thresholdPercent {
                    payload["threshold"] = thresholdPercent / 100.0
                }
                return .success(HTTPRoutingPlan(
                    method: "POST",
                    path: "/api/displays/\(parsed.displayID)/gamma-floor",
                    payload: payload
                ))
            }

        case .display:
            switch DisplayArgs.parse(args) {
            case .failure(let failure):
                return .failure(HTTPRoutingError(message: "fbdcli: display: \(failure.message)"))
            case .success(let parsed):
                let action: String
                let remember: Bool
                switch parsed.action {
                case .disconnect(let flag):
                    action = "disconnect"
                    remember = flag
                case .reconnect:
                    action = "reconnect"
                    remember = false
                case .listRemembered:
                    return .failure(HTTPRoutingError(message: "fbdcli: display: --list-remembered is answered locally"))
                }
                guard let displayID = parsed.displayID else {
                    return .failure(HTTPRoutingError(message: "fbdcli: display: display id required"))
                }
                return .success(HTTPRoutingPlan(
                    method: "POST",
                    path: "/api/displays/\(displayID)/\(action)",
                    payload: ["remember": remember]
                ))
            }

        default:
            // Non-routable commands are not planned here.
            return .failure(HTTPRoutingError(message: "fbdcli: \(command.rawValue): not routable"))
        }
    }
}
