import Foundation

/// The fbdcli command vocabulary, shared between the executable and the
/// parser. Raw values match the CLI verbatim. Lives in a library target so
/// parsing is unit-testable (SwiftPM test targets cannot import executable
/// targets).
///
/// The library deliberately has no FBDCore dependency: it carries plain
/// values only, so the parsers stay testable on their own.
public enum Command: String, CaseIterable {
    case list
    case info
    case brightness
    case contrast
    case volume
    case mute
    case input
    case caps
    case modes
    case setMode = "set-mode"
    case ddcTest = "ddc-test"
    case xdr
    case preset
    case hdr
    case virtual
    case rotate
    case filter
    case disable
    case enable
    case layout
    case group
    case edid
    case profile
    case underscan
    case protect
    case http
    case authToken = "auth-token"
    case settings
    case pip
    case stream
    case automation
    case osd
    case sysvolume
    case nightshift
    case truetone
    case darkMode = "dark-mode"
    case dpcd
    case ambientLight = "ambient-light"
    case hidpi
    case gammaFloor = "gamma-floor"
    case display
    case tv
    case config
    case report
    case skill
    case help
}

/// Result of `CLICommandLine.parse`.
public enum ParseResult: Equatable {
    /// No arguments left after stripping `--direct` (bare invocation).
    case usage
    /// The `help` command.
    case help
    /// An unrecognized command word (carried for the error message).
    case unknown(String)
    /// A recognized command with the remaining arguments (including the
    /// command word itself, mirroring the historical CLI semantics).
    case command(Command, raw: [String], direct: Bool)
}

/// Pure argument parsing for fbdcli.
public enum CLICommandLine {
    /// Parse raw CLI arguments (already dropped from the process name).
    /// `--direct` is a top-level flag: it may appear anywhere among the
    /// command's own arguments, but never inside a free-form payload
    /// (`automation add <id> <event> shell|url|notify <payload…>`), where it
    /// is part of the user's script and must reach the rule verbatim.
    public static func parse(_ arguments: [String]) -> ParseResult {
        let limit = payloadStart(arguments) ?? arguments.count
        var direct = false
        var args: [String] = []
        for (index, argument) in arguments.enumerated() {
            if index < limit, argument == "--direct" {
                direct = true
            } else {
                args.append(argument)
            }
        }
        guard let raw = args.first else { return .usage }
        if raw == "help" { return .help }
        guard let command = Command(rawValue: raw) else { return .unknown(raw) }
        return .command(command, raw: args, direct: direct)
    }

    /// Index of the first free-form payload token, or nil when the arguments
    /// carry none. Only `automation add … <shell|url|notify> <payload…>` has one.
    static func payloadStart(_ arguments: [String]) -> Int? {
        let words = arguments.enumerated().filter { $0.element != "--direct" }
        guard words.count >= 2, words[0].element == "automation", words[1].element == "add" else {
            return nil
        }
        let kinds: Set<String> = ["shell", "url", "notify"]
        return words.dropFirst(2).first { kinds.contains($0.element) }?.offset
    }

    /// True when the invocation asks for `--json` output. Only `list` and
    /// `info` implement JSON, and only in direct mode (the HTTP-routed
    /// versions print the human format), so for those two the flag selects
    /// direct execution. For every other command `--json` is not a flag and
    /// must not change how the command is routed.
    public static func wantsDirectJSON(_ command: Command, raw: [String]) -> Bool {
        (command == .list || command == .info) && raw.dropFirst().contains("--json")
    }

    /// True when the invocation asks for the local ladder preview.
    ///
    /// The preview prints the scaled modes a display would carry, which are
    /// computed from the display's own modes — there is no HTTP route for
    /// it, so the flag selects the direct path. It is a read: nothing is
    /// installed.
    public static func wantsDirectPreview(_ command: Command, raw: [String]) -> Bool {
        command == .hidpi && raw.dropFirst().contains("--preview")
    }
}

/// Validated `fbdcli tv` command (pure parsing, no controller access).
public struct TVCommand: Equatable {
    public enum Brand: String, CaseIterable {
        case lg, samsung, philips, yamaha
    }

    public enum Action: Equatable {
        case power
        case volume(Int)
        case input(String)
    }

    public let brand: Brand
    public let host: String
    public let action: Action
}

/// Argument validation for `fbdcli tv <brand> <host> [volume <0-100>|power|input <name>]`.
/// Extracted so the CLI's largest free-form validator is unit-tested.
public enum TVCommandValidation {
    public struct Failure: Error, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    public static func parse(_ args: [String]) -> Result<TVCommand, Failure> {
        guard args.count >= 2 else {
            return .failure(Failure("expected <lg|samsung|philips|yamaha> <host> [volume <0-100>|power|input <name>]"))
        }
        // Brands are matched case-insensitively ("LG", "Samsung" work).
        guard let brand = TVCommand.Brand(rawValue: args[0].lowercased()) else {
            return .failure(Failure("unknown brand '\(args[0])' (expected lg, samsung, philips, or yamaha)"))
        }
        let host = args[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidTVHost(host) else {
            return .failure(Failure("invalid host '\(args[1])' (expected a hostname or LAN IP without scheme, port, or path)"))
        }
        var actionWord = "power"
        var value = ""
        if args.count >= 3 {
            actionWord = args[2].lowercased()
            if args.count >= 4 { value = args[3] }
        }
        switch actionWord {
        case "power":
            return .success(TVCommand(brand: brand, host: host, action: .power))
        case "volume":
            guard let level = Int(value), (0...100).contains(level) else {
                return .failure(Failure("volume: expected a number between 0 and 100 (got '\(value)')"))
            }
            return .success(TVCommand(brand: brand, host: host, action: .volume(level)))
        case "input":
            guard !value.isEmpty else {
                return .failure(Failure("input: expected an input name (e.g. 'HDMI1', 'HDMI 1', 'WatchTV')"))
            }
            return .success(TVCommand(brand: brand, host: host, action: .input(value)))
        default:
            return .failure(Failure("unknown action '\(actionWord)' (expected volume, power, or input)"))
        }
    }

    private static func isValidTVHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        guard !host.contains("://") else { return false }
        guard host.rangeOfCharacter(from: CharacterSet(charactersIn: "/@#?\\ \t\n\r")) == nil else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.:-_[]")
        guard host.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        guard !host.hasPrefix("."), !host.hasPrefix("-"), !host.hasSuffix(".") else { return false }
        let lower = host.lowercased()
        if lower == "localhost" || lower.hasSuffix(".localhost") || lower == "127.0.0.1" || lower == "::1" || lower == "[::1]" {
            return false
        }
        return true
    }
}

/// Parsed `fbdcli auth-token` arguments.
///
/// The local HTTP API token grants full control of the user's displays, so it
/// is a secret: the command prints how to obtain it, never the token itself,
/// unless `--reveal` is given explicitly.
public enum AuthTokenArgs: Equatable {
    /// Print guidance, not the token.
    case instructions
    /// Print the token itself.
    case reveal
    /// A usage error, with the message to show.
    case invalid(String)

    /// Parse the command's arguments. `--reveal` is the only accepted flag;
    /// anything else is a usage error, so a typo can never silently change
    /// what is printed.
    public static func parse(_ args: [String]) -> AuthTokenArgs {
        var reveal = false
        for argument in args {
            guard argument == "--reveal" else {
                return .invalid("unknown argument '\(argument)' (expected --reveal)")
            }
            reveal = true
        }
        return reveal ? .reveal : .instructions
    }
}

/// Parsed `WxH[@Hz]` display-mode spec (used by `set-mode` and
/// `virtual create`). Width/height must be positive; the refresh rate is
/// optional and must be positive when present.
public struct ModeSpec: Equatable {
    public let width: Int32
    public let height: Int32
    public let hz: Double?

    public static func parse(_ spec: String) -> ModeSpec? {
        // omittingEmptySubsequences: false so "1920x1080@" and "1920x"
        // are rejected instead of silently dropping the trailing part.
        let parts = spec.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let hz: Double?
        if parts.count > 1 {
            guard let parsed = Double(parts[1]), parsed.isFinite, parsed > 0 else { return nil }
            hz = parsed
        } else {
            hz = nil
        }
        let dimensions = parts[0].split(separator: "x", maxSplits: 1, omittingEmptySubsequences: false)
        guard dimensions.count == 2,
              let width = Int32(dimensions[0]), width > 0,
              let height = Int32(dimensions[1]), height > 0 else {
            return nil
        }
        return ModeSpec(width: width, height: height, hz: hz)
    }
}

/// Strict hex-string parsing for `edid apply` (whitespace tolerated, even
/// length required, hex digits only).
public enum EDIDHex {
    public static func parse(_ string: String) -> Data? {
        let cleaned = string.filter { !$0.isWhitespace }
        guard !cleaned.isEmpty, cleaned.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    /// 16-bytes-per-line hex dump ("%04X: xx xx ...") as used by
    /// `fbdcli edid export`.
    public static func dump(_ data: Data) -> String {
        let bytes = [UInt8](data)
        var lines: [String] = []
        lines.reserveCapacity(bytes.count / 16 + 1)
        var offset = 0
        while offset < bytes.count {
            let chunk = bytes[offset..<min(offset + 16, bytes.count)]
            let hex = chunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            lines.append(String(format: "%04X: %@", UInt32(offset), hex))
            offset += 16
        }
        return lines.joined(separator: "\n")
    }
}

/// Parsed `pip <id> [brightness] [contrast] [saturation]` filter arguments
/// (each a non-negative Double; default 1.0 = no adjustment).
public enum VideoFilterArgs {
    public static func parse(_ args: [String]) -> Result<[Double], TVCommandValidation.Failure> {
        guard args.count <= 3 else {
            return .failure(TVCommandValidation.Failure("too many arguments (expected [brightness] [contrast] [saturation])"))
        }
        var values = [1.0, 1.0, 1.0]
        for (index, string) in args.enumerated() {
            guard let value = Double(string), value.isFinite, value >= 0 else {
                return .failure(TVCommandValidation.Failure("filter values must be non-negative numbers (got '\(string)')"))
            }
            values[index] = value
        }
        return .success(values)
    }
}

/// Parsed `filter` arguments: the four positional colour values plus the
/// optional sharpening / geometry / LUT flags.
///
/// Deliberately produces plain values instead of `ScreenFilterParams` so this
/// library keeps its FBDCore-free dependency graph — `ScreenFilterParams`'s
/// initialiser remains the single source of truth for the numeric ranges, and
/// clamps whatever arrives here.
public struct ScreenFilterArgs: Equatable, Sendable {
    public var contrast: Double
    public var saturation: Double
    public var gamma: Double
    public var temperature: Double
    public var invert: Bool
    public var sharpness: Double?
    public var unsharpRadius: Double?
    public var zoom: Double?
    public var offsetX: Double?
    public var offsetY: Double?
    public var lutPath: String?

    public init(
        contrast: Double,
        saturation: Double,
        gamma: Double,
        temperature: Double,
        invert: Bool = false,
        sharpness: Double? = nil,
        unsharpRadius: Double? = nil,
        zoom: Double? = nil,
        offsetX: Double? = nil,
        offsetY: Double? = nil,
        lutPath: String? = nil
    ) {
        self.contrast = contrast
        self.saturation = saturation
        self.gamma = gamma
        self.temperature = temperature
        self.invert = invert
        self.sharpness = sharpness
        self.unsharpRadius = unsharpRadius
        self.zoom = zoom
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.lutPath = lutPath
    }

    /// Body for `POST /api/displays/<id>/filter`. Only the values the caller
    /// actually supplied are sent, so an omitted flag never overwrites a
    /// default with a stale one.
    public var payload: [String: Any] {
        var payload: [String: Any] = [
            "contrast": contrast,
            "saturation": saturation,
            "gamma": gamma,
            "temperature": temperature,
        ]
        if invert { payload["invert"] = true }
        if let sharpness { payload["sharpness"] = sharpness }
        if let unsharpRadius { payload["unsharpRadius"] = unsharpRadius }
        if let zoom { payload["zoom"] = zoom }
        if let offsetX { payload["offsetX"] = offsetX }
        if let offsetY { payload["offsetY"] = offsetY }
        if let lutPath { payload["lutPath"] = lutPath }
        return payload
    }

    /// Parse the arguments that follow the display id.
    ///
    ///        <contrast> <saturation> <gamma> <temperature>
    ///        [--invert] [--sharpness n] [--radius px] [--zoom n]
    ///        [--pan x y] [--lut path.cube]
    public static func parse(_ args: [String]) -> Result<ScreenFilterArgs, TVCommandValidation.Failure> {
        guard args.count >= 4 else {
            return .failure(TVCommandValidation.Failure(
                "expected <contrast> <saturation> <gamma> <temperature> [--invert] [--sharpness n] [--radius px] [--zoom n] [--pan x y] [--lut path.cube]"
            ))
        }
        guard let contrast = number(args[0]),
              let saturation = number(args[1]),
              let gamma = number(args[2]),
              let temperature = number(args[3]) else {
            return .failure(TVCommandValidation.Failure("filter values must be non-negative numbers"))
        }

        var parsed = ScreenFilterArgs(
            contrast: contrast, saturation: saturation, gamma: gamma, temperature: temperature
        )
        var index = 4
        while index < args.count {
            let flag = args[index]
            switch flag {
            case "--invert":
                parsed.invert = true
                index += 1

            case "--sharpness", "--radius", "--zoom":
                guard let raw = token(args, at: index + 1), let value = number(raw) else {
                    return .failure(TVCommandValidation.Failure("\(flag) expects a non-negative number"))
                }
                // Zooming out would drag the clamp-to-edge sampler into view.
                if flag == "--zoom", value < 1 {
                    return .failure(TVCommandValidation.Failure("--zoom must be at least 1 (zooming out would show smeared borders)"))
                }
                switch flag {
                case "--sharpness": parsed.sharpness = value
                case "--radius": parsed.unsharpRadius = value
                default: parsed.zoom = value
                }
                index += 2

            case "--pan":
                guard let rawX = token(args, at: index + 1), let rawY = token(args, at: index + 2),
                      let x = Double(rawX), let y = Double(rawY), x.isFinite, y.isFinite else {
                    return .failure(TVCommandValidation.Failure("--pan expects <x> <y> numbers"))
                }
                parsed.offsetX = x
                parsed.offsetY = y
                index += 3

            case "--lut":
                guard let path = token(args, at: index + 1), !path.isEmpty else {
                    return .failure(TVCommandValidation.Failure("--lut expects a path to a .cube file"))
                }
                parsed.lutPath = path
                index += 2

            default:
                return .failure(TVCommandValidation.Failure("unknown filter option '\(flag)'"))
            }
        }
        return .success(parsed)
    }

    private static func token(_ args: [String], at index: Int) -> String? {
        index < args.count ? args[index] : nil
    }

    private static func number(_ raw: String) -> Double? {
        guard let value = Double(raw), value.isFinite, value >= 0 else { return nil }
        return value
    }
}

/// Where a PiP stream gets its pixels, as plain values — this library stays
/// free of an FBDCore dependency, and the CLI maps these onto
/// `PiPCaptureSource`.
public enum PiPSourceArgs: Equatable, Sendable {
    case display(UInt32)
    case window(UInt32)
    case application(String)
}

/// Parsed `pip` arguments.
/// Options shared by `pip` and `stream` that are not filter values (#14).
public struct StreamOptions: Equatable, Sendable {
    /// The capture rates the parser accepts. Mirrors FBDCore's
    /// `StreamFrameRate.range`; this library has no FBDCore dependency, so
    /// the parser tests assert the two agree.
    public static let allowedFrameRates = 1...120

    /// Requested capture rate; nil leaves the stream at `StreamFrameRate.default`.
    public var fps: Int?
    /// Ask for the pointer to be kept off the stream's display. Honoured only
    /// when the experimental setting allows it.
    public var containCursor: Bool

    public init(fps: Int? = nil, containCursor: Bool = false) {
        self.fps = fps
        self.containCursor = containCursor
    }

    /// Strip `--fps <n>` and `--contain-cursor` out of a positional argument
    /// list, returning them alongside whatever remains for `VideoFilterArgs`.
    ///
    /// An out-of-range rate is a **failure, not a clamp**: a typo should be
    /// reported rather than silently become some other frame rate.
    public static func extract(
        _ args: [String]
    ) -> Result<(options: StreamOptions, rest: [String]), TVCommandValidation.Failure> {
        var options = StreamOptions()
        var rest: [String] = []
        var index = 0
        while index < args.count {
            switch args[index] {
            case "--fps":
                guard index + 1 < args.count, let fps = Int(args[index + 1]) else {
                    return .failure(TVCommandValidation.Failure("--fps expects a whole number of frames per second"))
                }
                guard Self.allowedFrameRates.contains(fps) else {
                    return .failure(TVCommandValidation.Failure(
                        "--fps must be \(Self.allowedFrameRates.lowerBound)...\(Self.allowedFrameRates.upperBound) (got \(fps))"
                    ))
                }
                options.fps = fps
                index += 2
            case "--contain-cursor":
                options.containCursor = true
                index += 1
            default:
                rest.append(args[index])
                index += 1
            }
        }
        return .success((options, rest))
    }
}

public struct PiPArgs: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case list
        case stop
        case start
    }

    public var action: Action
    /// Every capture source this invocation opens, in order. One source is the
    /// original form; more than one is what opens several windows at once.
    public var sources: [PiPSourceArgs]
    /// The first source. Kept as a name because the single-source form is still the
    /// common one, and a caller that passes one should not have to say so.
    public var source: PiPSourceArgs? { sources.first }
    /// brightness, contrast, saturation — 1 = no adjustment.
    public var filter: [Double]
    /// Requested capture rate; nil leaves the stream at `StreamFrameRate.default`.
    public var fps: Int?
    /// Ask for the pointer to be kept off the captured display.
    public var containCursor: Bool

    public init(
        action: Action,
        sources: [PiPSourceArgs] = [],
        filter: [Double] = [1, 1, 1],
        fps: Int? = nil,
        containCursor: Bool = false
    ) {
        self.action = action
        self.sources = sources
        self.filter = filter
        self.fps = fps
        self.containCursor = containCursor
    }

    /// Parse `pip` arguments:
    ///
    ///     list | stop
    ///     <display-id>  [brightness] [contrast] [saturation] [--fps N] [--contain-cursor]
    ///     --window <id> [brightness] [contrast] [saturation] [--fps N]
    ///     --app <bundle-id> [brightness] [contrast] [saturation] [--fps N]
    ///
    /// The filter tail reuses `VideoFilterArgs`, so the one parser keeps
    /// covering both the display form and the new source forms.
    public static func parse(_ args: [String]) -> Result<PiPArgs, TVCommandValidation.Failure> {
        guard let first = args.first else {
            return .failure(TVCommandValidation.Failure(
                "expected <display-id>, --window <id>, --app <bundle-id>, list or stop"
            ))
        }
        if first == "list" || first == "stop" {
            guard args.count == 1 else {
                return .failure(TVCommandValidation.Failure("'\(first)' takes no further arguments"))
            }
            return .success(PiPArgs(action: first == "list" ? .list : .stop))
        }

        let head: PiPSourceArgs
        let tail: [String]
        switch first {
        case "--window", "--app":
            guard args.count >= 2 else {
                return .failure(TVCommandValidation.Failure("\(first) expects an identifier"))
            }
            switch Self.parseSourceFlag(first, args[1]) {
            case .failure(let failure): return .failure(failure)
            case .success(let parsed): head = parsed
            }
            tail = Array(args.dropFirst(2))

        default:
            guard let displayID = UInt32(first) else {
                return .failure(TVCommandValidation.Failure(
                    "expected a numeric display id or --window/--app (got '\(first)')"
                ))
            }
            head = .display(displayID)
            tail = Array(args.dropFirst())
        }

        // Further sources may follow the first, which is what lets one invocation
        // open several windows. Everything else in the tail is the filter, and
        // `--window`/`--app` used to be rejected there, so nothing that parsed
        // before changes meaning.
        var sources: [PiPSourceArgs] = [head]
        var filterArgs: [String] = []
        var index = 0
        while index < tail.count {
            let token = tail[index]
            guard token == "--window" || token == "--app" else {
                filterArgs.append(token)
                index += 1
                continue
            }
            guard index + 1 < tail.count else {
                return .failure(TVCommandValidation.Failure("\(token) expects an identifier"))
            }
            switch Self.parseSourceFlag(token, tail[index + 1]) {
            case .failure(let failure): return .failure(failure)
            case .success(let parsed): sources.append(parsed)
            }
            index += 2
        }

        switch StreamOptions.extract(filterArgs) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let extracted):
            switch VideoFilterArgs.parse(extracted.rest) {
            case .failure(let failure):
                return .failure(failure)
            case .success(let values):
                return .success(PiPArgs(
                    action: .start,
                    sources: sources,
                    filter: values,
                    fps: extracted.options.fps,
                    containCursor: extracted.options.containCursor
                ))
            }
        }
    }

    /// One `--window <id>` / `--app <bundle-id>` source. Shared by the leading
    /// source and by any that follow it.
    private static func parseSourceFlag(
        _ flag: String,
        _ identifier: String
    ) -> Result<PiPSourceArgs, TVCommandValidation.Failure> {
        guard !identifier.isEmpty else {
            return .failure(TVCommandValidation.Failure("\(flag) expects a non-empty identifier"))
        }
        if flag == "--window" {
            guard let windowID = UInt32(identifier) else {
                return .failure(TVCommandValidation.Failure("--window expects a numeric window id (got '\(identifier)')"))
            }
            return .success(.window(windowID))
        }
        return .success(.application(identifier))
    }
}

/// Parsed `stream` arguments — **local streaming**: redirecting one display's
/// contents onto another display, full-screen.
public struct StreamArgs: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case stop
        case start
    }

    public var action: Action
    public var sourceDisplayID: UInt32?
    public var targetDisplayID: UInt32?
    /// brightness, contrast, saturation — 1 = no adjustment.
    public var filter: [Double]
    /// Requested capture rate; nil leaves the stream at `StreamFrameRate.default`.
    public var fps: Int?
    /// Ask for the pointer to be kept off the target display (experimental).
    public var containCursor: Bool

    public init(
        action: Action,
        sourceDisplayID: UInt32? = nil,
        targetDisplayID: UInt32? = nil,
        filter: [Double] = [1, 1, 1],
        fps: Int? = nil,
        containCursor: Bool = false
    ) {
        self.action = action
        self.sourceDisplayID = sourceDisplayID
        self.targetDisplayID = targetDisplayID
        self.filter = filter
        self.fps = fps
        self.containCursor = containCursor
    }

    /// Parse `stream` arguments:
    ///
    ///     stop
    ///     <source-display-id> <target-display-id> [brightness] [contrast] [saturation] [--fps N] [--contain-cursor]
    ///
    /// Rejecting source == target up front, because redirecting a display onto
    /// itself captures the stream's own window and would feed back forever.
    public static func parse(_ args: [String]) -> Result<StreamArgs, TVCommandValidation.Failure> {
        guard let first = args.first else {
            return .failure(TVCommandValidation.Failure(
                "expected <source-display-id> <target-display-id> or stop"
            ))
        }
        if first == "stop" {
            guard args.count == 1 else {
                return .failure(TVCommandValidation.Failure("'stop' takes no further arguments"))
            }
            return .success(StreamArgs(action: .stop))
        }
        guard args.count >= 2 else {
            return .failure(TVCommandValidation.Failure(
                "expected <source-display-id> <target-display-id> [brightness] [contrast] [saturation]"
            ))
        }
        guard let sourceID = UInt32(args[0]) else {
            return .failure(TVCommandValidation.Failure("source must be a numeric display id (got '\(args[0])')"))
        }
        guard let targetID = UInt32(args[1]) else {
            return .failure(TVCommandValidation.Failure("target must be a numeric display id (got '\(args[1])')"))
        }
        guard sourceID != targetID else {
            return .failure(TVCommandValidation.Failure("source and target must be different displays"))
        }
        switch StreamOptions.extract(Array(args.dropFirst(2))) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let extracted):
            switch VideoFilterArgs.parse(extracted.rest) {
            case .failure(let failure):
                return .failure(failure)
            case .success(let values):
                return .success(StreamArgs(
                    action: .start,
                    sourceDisplayID: sourceID,
                    targetDisplayID: targetID,
                    filter: values,
                    fps: extracted.options.fps,
                    containCursor: extracted.options.containCursor
                ))
            }
        }
    }
}
