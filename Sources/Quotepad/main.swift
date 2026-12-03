import Cocoa

guard acquireSingleInstanceLock() else {
    fputs("Quotepad is already running.\n", stderr)
    exit(0)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() } // top-level code runs on the main thread
app.delegate = delegate
app.run()
