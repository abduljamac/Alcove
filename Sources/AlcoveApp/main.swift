import AppKit

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = App()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { application.run() }
}
