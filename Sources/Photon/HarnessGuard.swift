import Foundation

/// Keeps the test harness out of the installed app.
///
/// Settings are stored under the app's bundle identifier, so `--harness` run from Photon.app reads
/// and writes the settings of the person who uses it (the last folder, for one). The build in
/// `.build` has no bundle and keeps its own.
enum HarnessGuard {
    static let appID = "com.ishansachdeva.photon"

    static func refuses(arguments: [String], bundleID: String?) -> Bool {
        arguments.contains("--harness") && bundleID == appID
    }

    /// Called before anything in the app is made, so nothing has been read or written yet.
    static func check() {
        guard refuses(arguments: CommandLine.arguments, bundleID: Bundle.main.bundleIdentifier) else { return }
        FileHandle.standardError.write(Data("--harness doesn't run in the installed Photon: it would change your settings. Use .build/debug/Photon or .build/release/Photon.\n".utf8))
        exit(64)
    }
}
