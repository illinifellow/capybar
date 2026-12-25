/// capybar: one menu bar program with five instruments side by side in one status item, left to
/// right Claude, CPU and RAM, network, ping, microphone (`Sources/bar.swift` keeps that order).
/// It also owns the microphone key (remapped to F5 for the session). Installed by install.sh as the launchd agent BUNDLE_IDENTIFIER.
///
/// Arguments: `--version` prints the version; `--remove-key-remaps` takes the key remap out
/// (uninstall.sh). Each exits.
import AppKit

private let ARGUMENT_ACTIONS: [String: () -> Void] = [
    "--version": { print(CAPYBAR_VERSION) },
    "--remove-key-remaps": { removeSpecialKeyRemaps() },
]

/// Delivers SIGTERM on the main queue once the default action is ignored.
private let terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)

if let argument = CommandLine.arguments.dropFirst().first {
    guard let action = ARGUMENT_ACTIONS[argument] else {
        FileHandle.standardError.write(Data("unknown argument \(argument); known: \(ARGUMENT_ACTIONS.keys.sorted().joined(separator: ", "))\n".utf8))
        exit(EXIT_FAILURE)
    }
    action()
    exit(EXIT_SUCCESS)
}

// Top-level code runs on the main thread.
MainActor.assumeIsolated {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    applySpecialKeyRemaps()
    // The remap belongs to the running capybar: Quit takes them out, and so does SIGTERM
    // (logout, `launchctl bootout`), which is routed through the same orderly termination.
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in removeSpecialKeyRemaps() }
    signal(SIGTERM, SIG_IGN)
    terminationSignal.setEventHandler { MainActor.assumeIsolated { NSApplication.shared.terminate(nil) } }
    terminationSignal.resume()
    startMicrophone()
    startPing()
    startNetwork()
    startSystemLoad()
    startClaude()
    application.run()
}
