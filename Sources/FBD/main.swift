import AppKit

// App entry point. The full menu-bar UI lives in this target.
// Top-level code runs on the main thread, so the MainActor-isolated
// setup below is safe. Keep `delegate` alive for the lifetime of the run loop
// because `NSApplication.delegate` is weak.
let appDelegate: AppDelegate = MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    return delegate
}
withExtendedLifetime(appDelegate) {
    _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
}
