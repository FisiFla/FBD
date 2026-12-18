import AppKit
import CoreGraphics
import Foundation
import UserNotifications
import os

/// Delivers a notification action.
///
/// A seam like `AutomationExecuting`, so a test can assert that a notification
/// *would* be delivered without one appearing on the user's screen.
public protocol AutomationNotifying: AnyObject, Sendable {
    /// Hand the notification to the notification centre. Returns false when that
    /// could not happen, so a rule that does nothing is visible in the run log
    /// instead of looking like a success.
    func deliver(title: String, body: String) -> Bool
}

/// The shipped notifier, over `UNUserNotificationCenter`.
public final class UserNotificationDeliverer: AutomationNotifying {
    public init() {}

    /// Whether this process can talk to the notification centre at all.
    ///
    /// It needs a bundle identity. A bare SwiftPM binary — which `fbdcli` is — has
    /// none, and asking `UNUserNotificationCenter` for its centre there **raises**
    /// rather than returning nil, so an unguarded call terminates the process.
    /// That is not hypothetical: it crashed `fbdcli automation add` before this
    /// guard existed.
    public static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil
    }

    /// Ask for permission to show notifications.
    ///
    /// Called only when a notification rule actually exists, and only from a
    /// process that can have the conversation. A user who never configures a
    /// notification is never prompted, which is the same opt-in posture the rules
    /// themselves take. Without this the action would be inert: a request added to
    /// the notification centre while authorisation is undetermined shows nothing.
    public static func requestAuthorization() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    public func deliver(title: String, body: String) -> Bool {
        // Refuse rather than raise: a caller in a process with no bundle identity
        // cannot deliver, and the honest answer is "could not", not a crash.
        guard Self.isAvailable else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // A nil trigger delivers immediately.
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        // `add` reports failure asynchronously, so this is an *acceptance* rather
        // than a confirmation — which is why the wording everywhere is "handed to
        // Notification Centre" and the run record says the same. If the user has
        // denied permission the request is accepted here and then dropped by the
        // system, which no synchronous call can see.
        UNUserNotificationCenter.current().add(request)
        return true
    }
}

/// The real executor: one process per action, with a hard timeout and a cap on
/// captured output.
///
/// Writes are gated nowhere else — the rule layer decides *whether* to run, and
/// this decides only *how*.
public final class ProcessAutomationExecutor: AutomationExecuting {
    /// Cap on captured output so a runaway script cannot fill memory.
    public static let maxOutputBytes = 16 * 1024

    /// A lock-protected flag, since the timeout fires on another queue while
    /// the caller is blocked in `waitUntilExit`.
    private final class Flag {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    public init() {}

    public func execute(
        _ invocation: AutomationInvocation,
        timeout: TimeInterval
    ) -> (exitCode: Int32, output: String, timedOut: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: invocation.executable)
        process.arguments = invocation.arguments
        // Inherit the app's environment so PATH etc. behave as the user
        // expects, then layer the FBD_* variables on top.
        process.environment = ProcessInfo.processInfo.environment
            .merging(invocation.environment) { _, ruleValue in ruleValue }
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return (-1, "failed to launch \(invocation.executable): \(error.localizedDescription)", false)
        }
        // Close parent's copy of the write end so EOF arrives once child exits.
        try? pipe.fileHandleForWriting.close()

        // Bounded incremental drain on a helper queue: keeps at most
        // `maxOutputBytes` in memory and cannot hang forever if a backgrounded
        // grandchild inherits the pipe write descriptor after timeout.
        let readLock = NSLock()
        var captured = Data()
        var wasTruncated = false
        let drainDone = DispatchSemaphore(value: 0)
        let reader = pipe.fileHandleForReading
        let readFD = reader.fileDescriptor

        DispatchQueue.global(qos: .utility).async {
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(readFD, &chunk, chunk.count)
                if n <= 0 { break }
                readLock.lock()
                if captured.count < Self.maxOutputBytes {
                    let take = min(n, Self.maxOutputBytes - captured.count)
                    captured.append(contentsOf: chunk[0..<take])
                    if take < n { wasTruncated = true }
                } else {
                    wasTruncated = true
                }
                readLock.unlock()
            }
            drainDone.signal()
        }

        let exitDone = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitDone.signal()
        }

        let timedOutFlag = Flag()
        if exitDone.wait(timeout: .now() + timeout) == .timedOut {
            timedOutFlag.set()
            if process.isRunning {
                process.terminate()
            }
            if exitDone.wait(timeout: .now() + 2) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = exitDone.wait(timeout: .now() + 1)
            }
        }

        // Wait briefly for buffered pipe data; close reader if a grandchild is
        // still holding the pipe open so the serial automation queue never hangs.
        if drainDone.wait(timeout: .now() + 0.5) == .timedOut {
            try? reader.close()
            _ = drainDone.wait(timeout: .now() + 0.5)
        } else {
            try? reader.close()
        }

        readLock.lock()
        var output = String(decoding: captured, as: UTF8.self)
        let truncated = wasTruncated
        readLock.unlock()
        if truncated { output += "\n… (output truncated)" }
        let exitCode: Int32 = process.isRunning ? -1 : process.terminationStatus
        return (exitCode, output, timedOutFlag.isSet)
    }
}

/// Per-display automation: run a user-defined shell script or URL when a
/// display connects or disconnects, or when the system sleeps or wakes.
///
/// **Security posture.** This is the one place FBD executes arbitrary
/// code, and it is deliberately the narrowest shape that is useful:
///
/// - A rule exists only because someone created one; `enabled` gates it
///   further, and nothing is ever inferred or inherited.
/// - A rule fires on its event only once it is **approved in the app**
///   (`AutomationSeal`): the rule store is plain UserDefaults, so a rule that
///   merely appears there — written by `fbdcli` or by anything else running
///   as the user — is listed but not run.
/// - Rules are addressed to one display's `identityKey`, or to "any display".
/// - Every action is killed at `AutomationLimits.timeout` and rate-limited to
///   one run per `minimumInterval`, because topology changes arrive in bursts.
/// - Execution happens on a **serial** queue, so one action is in flight at a
///   time and an event storm cannot stampede the machine.
/// - The executor is a seam, so tests assert what *would* run without ever
///   starting a process.
///
/// MainActor, like `DisplayController` and `ConfigProtectionController`: the
/// observers run on the main queue.
@MainActor
public final class DisplayAutomationController {
    private let log = Logger(subsystem: "dev.fisifla.fbd", category: "DisplayAutomation")
    private let executor: AutomationExecuting
    private let notifier: AutomationNotifying
    private let limits: AutomationLimits
    /// Serial by design — a concurrency limit of one.
    private let queue = DispatchQueue(label: "dev.fisifla.fbd.automation")

    private var rules: [AutomationRule]
    /// Whether rules added through this instance are approved as they are
    /// added. True in the app, whose Settings UI is the approval; false in
    /// `fbdcli`, which never touches the sealing key.
    private let approvesOwnRules: Bool
    /// The sealing key once read from the Keychain. Cached so approval checks
    /// on the main actor never wait on a Keychain prompt.
    private var sealKey: Data?
    /// Last run per rule, for the rate limit.
    private var lastRun: [UUID: Date] = [:]
    private var runLog: [AutomationRunRecord] = []
    private static let maxLogEntries = 50

    private var observers: [NSObjectProtocol] = []
    /// Displays online at the last topology tick, with what we need to name
    /// them after they have gone.
    private struct KnownDisplay: Equatable {
        let identityKey: String
        let name: String
    }
    private var knownOnline: [CGDirectDisplayID: KnownDisplay] = [:]
    private var started = false

    public init(
        executor: AutomationExecuting = ProcessAutomationExecutor(),
        notifier: AutomationNotifying = UserNotificationDeliverer(),
        limits: AutomationLimits = .default,
        approvesOwnRules: Bool = Bundle.main.bundleIdentifier == "dev.fisifla.fbd"
    ) {
        self.executor = executor
        self.notifier = notifier
        self.limits = limits
        self.approvesOwnRules = approvesOwnRules
        self.rules = Settings.loadAutomationRules()
    }

    // MARK: - Rules

    public var allRules: [AutomationRule] { rules }

    /// Whether any stored rule needs notification permission. The app asks for it
    /// only when this is true, so configuring nothing never prompts.
    public var hasNotificationRule: Bool {
        rules.contains { $0.kind == .notification }
    }

    /// Recent runs, newest first — what ran and what it returned.
    public func recentRuns() -> [AutomationRunRecord] { runLog }

    @discardableResult
    public func addRule(
        displayIdentityKey: String,
        event: AutomationEvent,
        kind: AutomationActionKind,
        payload: String
    ) -> AutomationRule {
        let rule = AutomationRule(
            displayIdentityKey: displayIdentityKey,
            event: event,
            kind: kind,
            payload: payload
        )
        rules.append(rule)
        Settings.saveAutomationRules(rules)
        if approvesOwnRules {
            if sealKey != nil {
                approve(ruleID: rule.id)
            } else {
                approveAsync(ruleID: rule.id) { _ in }
            }
        }
        if rule.kind == .notification, UserNotificationDeliverer.isAvailable {
            // Ask the moment one is configured rather than at launch, so the prompt
            // arrives when its reason is on screen. Guarded, because the CLI shares
            // this path and has no bundle identity to ask with.
            UserNotificationDeliverer.requestAuthorization()
        }
        return rule
    }

    @discardableResult
    public func removeRule(id: UUID) -> Bool {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return false }
        rules.remove(at: index)
        Settings.saveAutomationRules(rules)
        var seals = Settings.loadAutomationSeals()
        if seals.removeValue(forKey: id.uuidString) != nil {
            Settings.saveAutomationSeals(seals)
        }
        return true
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool, ruleID: UUID) -> Bool {
        guard let index = rules.firstIndex(where: { $0.id == ruleID }) else { return false }
        rules[index].enabled = enabled
        Settings.saveAutomationRules(rules)
        return true
    }

    public func rule(withID id: UUID) -> AutomationRule? {
        rules.first { $0.id == id }
    }

    // MARK: - Approval

    /// Whether `rule` may fire on its event. False until the sealing key has
    /// been loaded (`loadApprovals`), and for any rule whose seal is missing
    /// or does not match what the rule says now.
    public func isApproved(_ rule: AutomationRule) -> Bool {
        AutomationSeal.isValid(
            Settings.loadAutomationSeals()[rule.id.uuidString],
            for: rule,
            key: sealKey
        )
    }

    /// Read the sealing key off the main actor (the Keychain may stop to ask
    /// the user), then call back on it. Immediate once the key is cached.
    public func loadApprovals(_ completion: @escaping @MainActor () -> Void) {
        guard sealKey == nil else { return completion() }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let key = AutomationSeal.key(store: Settings.secretStore, create: false)
            Task { @MainActor in
                self?.sealKey = key
                completion()
            }
        }
    }

    /// Approve a rule as it stands. The user's action in the app: this is the
    /// only place the sealing key is created, and it may wait on a Keychain
    /// prompt. False when the rule is unknown or the Keychain is unavailable —
    /// the rule then stays unapproved.
    @discardableResult
    public func approve(ruleID: UUID) -> Bool {
        guard let rule = rule(withID: ruleID),
              let key = sealKey ?? AutomationSeal.key(store: Settings.secretStore, create: true) else {
            return false
        }
        sealKey = key
        var seals = Settings.loadAutomationSeals()
        seals[ruleID.uuidString] = AutomationSeal.seal(rule, key: key)
        Settings.saveAutomationSeals(seals)
        return true
    }

    /// Approve a rule off the main actor so a Keychain ACL prompt never
    /// freezes the Settings window.
    public func approveAsync(ruleID: UUID, completion: @escaping @MainActor (Bool) -> Void) {
        guard let rule = rule(withID: ruleID) else {
            completion(false)
            return
        }
        if let key = sealKey {
            var seals = Settings.loadAutomationSeals()
            seals[ruleID.uuidString] = AutomationSeal.seal(rule, key: key)
            Settings.saveAutomationSeals(seals)
            completion(true)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let key = AutomationSeal.key(store: Settings.secretStore, create: true)
            Task { @MainActor in
                guard let self, let key, let latest = self.rule(withID: ruleID) else {
                    completion(false)
                    return
                }
                self.sealKey = key
                var seals = Settings.loadAutomationSeals()
                seals[ruleID.uuidString] = AutomationSeal.seal(latest, key: key)
                Settings.saveAutomationSeals(seals)
                completion(true)
            }
        }
    }

    // MARK: - Manual run

    /// Run one rule off the main actor on the serial automation queue and
    /// deliver the record back on `@MainActor`. Used by the Settings UI so
    /// slow scripts never freeze the app.
    public func runAsynchronously(
        _ rule: AutomationRule,
        completion: @escaping @MainActor (AutomationRunRecord) -> Void
    ) {
        let environment = AutomationCommand.environment(
            event: rule.event,
            displayIdentityKey: rule.displayIdentityKey.isEmpty ? nil : rule.displayIdentityKey
        )
        let effect = AutomationCommand.effect(
            kind: rule.kind,
            payload: rule.payload,
            environment: environment
        )
        let executor = self.executor
        let notifier = self.notifier
        let timeout = limits.timeout
        let ruleID = rule.id
        let event = rule.event
        queue.async { [weak self] in
            let outcome = effect.perform(executor: executor, notifier: notifier, timeout: timeout)
            let record = AutomationRunRecord(
                ruleID: ruleID,
                event: event,
                date: Date(),
                exitCode: outcome.exitCode,
                output: outcome.output,
                timedOut: outcome.timedOut
            )
            Task { @MainActor in
                self?.appendRun(record)
                completion(record)
            }
        }
    }

    /// Run one rule now, synchronously, bypassing the rate limit — the "test
    /// this rule" path, and the only way to exercise a rule without waiting for
    /// its event. Returns the record so the caller can show the output.
    @discardableResult
    public func runSynchronously(_ rule: AutomationRule) -> AutomationRunRecord {
        let environment = AutomationCommand.environment(
            event: rule.event,
            displayIdentityKey: rule.displayIdentityKey.isEmpty ? nil : rule.displayIdentityKey
        )
        let effect = AutomationCommand.effect(
            kind: rule.kind,
            payload: rule.payload,
            environment: environment
        )
        let outcome = effect.perform(executor: executor, notifier: notifier, timeout: limits.timeout)
        let record = AutomationRunRecord(
            ruleID: rule.id,
            event: rule.event,
            date: Date(),
            exitCode: outcome.exitCode,
            output: outcome.output,
            timedOut: outcome.timedOut
        )
        appendRun(record)
        return record
    }

    // MARK: - Observation

    /// Observe display topology and system sleep/wake. Idempotent.
    public func start(controller: DisplayController) {
        guard !started else { return }
        started = true
        // Seed with what is online now, so the first notification (posted by
        // the initial refresh) is not mistaken for a connect.
        knownOnline = Self.onlineDisplays(controller)

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .fbdDisplaysChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleDisplaysChanged(controller: controller) }
        })

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleSystemEvent(.systemSleep) }
        })
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleSystemEvent(.systemWake) }
        })
    }

    public func stop() {
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        for observer in observers {
            center.removeObserver(observer)
            workspace.removeObserver(observer)
        }
        observers.removeAll()
        started = false
    }

    private static func onlineDisplays(_ controller: DisplayController) -> [CGDirectDisplayID: KnownDisplay] {
        var result: [CGDirectDisplayID: KnownDisplay] = [:]
        for display in controller.displays where display.isOnline {
            result[display.id] = KnownDisplay(identityKey: display.identityKey, name: display.name)
        }
        return result
    }

    private func handleDisplaysChanged(controller: DisplayController) {
        let online = Self.onlineDisplays(controller)
        let appeared = online.filter { knownOnline[$0.key] == nil }
        let disappeared = knownOnline.filter { online[$0.key] == nil }
        knownOnline = online

        for (id, known) in appeared {
            fireEvent(.displayConnected, displayID: id, known: known)
        }
        for (id, known) in disappeared {
            // The display is gone from the controller by now, so the cached
            // name and identity are the only way to describe it.
            fireEvent(.displayDisconnected, displayID: id, known: known)
        }
    }

    private func handleSystemEvent(_ event: AutomationEvent) {
        fireEvent(event, displayID: nil, known: nil)
    }

    private func fireEvent(_ event: AutomationEvent, displayID: CGDirectDisplayID?, known: KnownDisplay?) {
        // Re-read before deciding: the CLI writes rules into the same shared
        // suite, so a rule added by `fbdcli automation add` takes effect
        // without restarting the app.
        rules = Settings.loadAutomationRules()
        // Nothing stored: no reason to touch the Keychain at all.
        guard !rules.isEmpty else { return }
        loadApprovals { [weak self] in
            self?.fireApproved(event, displayID: displayID, known: known)
        }
    }

    private func fireApproved(_ event: AutomationEvent, displayID: CGDirectDisplayID?, known: KnownDisplay?) {
        let approved = AutomationSeal.approved(rules, seals: Settings.loadAutomationSeals(), key: sealKey)
        if approved.count < rules.count {
            log.notice("automation: \(self.rules.count - approved.count) rule(s) not approved in the app, skipped")
        }
        let now = Date()
        let due = AutomationScheduler.dueRules(
            approved,
            event: event,
            identityKey: known?.identityKey,
            lastRun: lastRun,
            now: now,
            limits: limits
        )
        guard !due.isEmpty else { return }

        for rule in due {
            lastRun[rule.id] = now
            fire(
                rule,
                event: event,
                displayIdentifier: displayID.map(String.init),
                displayName: known?.name,
                identityKey: known?.identityKey
            )
        }
    }

    /// Execute one rule on the serial queue. Never blocks a caller, never
    /// traps: a failure is logged and recorded.
    private func fire(
        _ rule: AutomationRule,
        event: AutomationEvent,
        displayIdentifier: String?,
        displayName: String?,
        identityKey: String?
    ) {
        let environment = AutomationCommand.environment(
            event: event,
            displayIdentifier: displayIdentifier,
            displayName: displayName,
            displayIdentityKey: identityKey
        )
        let effect = AutomationCommand.effect(
            kind: rule.kind,
            payload: rule.payload,
            environment: environment
        )
        log.notice("automation \(rule.kind.rawValue) rule for \(event.rawValue) on \(displayName ?? "system")")

        let executor = self.executor
        let notifier = self.notifier
        let timeout = limits.timeout
        let ruleID = rule.id
        queue.async { [weak self] in
            let outcome = effect.perform(executor: executor, notifier: notifier, timeout: timeout)
            let record = AutomationRunRecord(
                ruleID: ruleID,
                event: event,
                date: Date(),
                exitCode: outcome.exitCode,
                output: outcome.output,
                timedOut: outcome.timedOut
            )
            if !record.succeeded {
                self?.log.error("automation rule failed: exit \(outcome.exitCode), timedOut \(outcome.timedOut)")
            }
            Task { @MainActor in self?.appendRun(record) }
        }
    }

    private func appendRun(_ record: AutomationRunRecord) {
        runLog.insert(record, at: 0)
        if runLog.count > Self.maxLogEntries {
            runLog.removeLast(runLog.count - Self.maxLogEntries)
        }
    }
}
