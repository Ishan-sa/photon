import AppKit

// The program inside a droplet that File ▸ Automate ▸ Create Droplet makes: it hands whatever is dropped on it, with the
// droplet's own settings first, to Photon, which does the work. With `PHOTON_DROPLET_PRINT=1` it prints that instead, for
// the files given as arguments.

final class Droplet: NSObject, NSApplicationDelegate {
    private var handed = false
    private let prints = ProcessInfo.processInfo.environment["PHOTON_DROPLET_PRINT"] != nil

    func application(_ application: NSApplication, open urls: [URL]) { hand(urls) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // files dropped on it have arrived by now; opened by itself, it lets Photon ask for them
        if prints, CommandLine.arguments.count > 1 { return drop(CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if !self.handed { self.hand([]) } }
    }

    private func hand(_ urls: [URL]) {
        handed = true
        guard let settings = Bundle.main.url(forResource: "Droplet", withExtension: "photondroplet") else { return fail("This droplet is damaged. Make it again with File ▸ Automate ▸ Create Droplet.") }
        let known = (Bundle.main.object(forInfoDictionaryKey: "PhotonApp") as? String).map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let photon = known ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.ishansachdeva.photon")
        if prints {
            print("photon:", photon?.path ?? "-")
            for u in [settings] + urls { print("open:", u.path) }
            exit(0)
        }
        guard let photon else { return fail("Photon isn't on this Mac.") }
        NSWorkspace.shared.open([settings] + urls, withApplicationAt: photon, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            DispatchQueue.main.async { if let error { self.fail(error.localizedDescription) } else { NSApp.terminate(nil) } }
        }
    }

    /// What the system sends a program when files are dropped on it, sent to this one by itself.
    private func drop(_ urls: [URL]) {
        let list = NSAppleEventDescriptor.list()
        for u in urls { list.insert(NSAppleEventDescriptor(fileURL: u), at: list.numberOfItems + 1) }
        let e = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenDocuments), targetDescriptor: .currentProcess(),
                                       returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        e.setParam(list, forKeyword: keyDirectObject)
        _ = try? e.sendEvent(options: .noReply, timeout: 5)
    }

    private func fail(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = message
        a.runModal()
        NSApp.terminate(nil)
    }
}

let delegate = Droplet()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
