import AppKit

#if DEBUG
if let report = PillFrames.Report.requested(by: CommandLine.arguments) { exit(report.run()) }
#endif

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
    let delegate: any NSApplicationDelegate = PillDemo.requested(by: CommandLine.arguments) ?? AppDelegate()
    #else
    let delegate = AppDelegate()
    #endif
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
