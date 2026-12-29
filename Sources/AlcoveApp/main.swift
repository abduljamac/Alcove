import AppKit

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = App(memory: .standard)
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { application.run() }
}
