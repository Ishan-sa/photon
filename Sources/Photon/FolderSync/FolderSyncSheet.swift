import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Sync Through a Folder…
struct FolderSyncSheet: View {
    @Bindable var c = FolderSyncController.shared
    var height: CGFloat = 660
    @State var showsEarlier = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sync Through a Folder").font(.headline).padding([.horizontal, .top], 18)
            Form {
                if c.settings.on {
                    state
                    question
                    conflicts
                    waiting
                    if c.status.question != .emptied { macs }
                } else {
                    off
                }
                people
                if c.settings.on || !c.earlier.isEmpty { earlier }
            }
            .formStyle(.grouped)
            HStack {
                if let t = c.trouble { Label(t, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 18).padding(.top, 8)
        }
        .frame(width: 600, height: height)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(.dark)
    }

    private func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Sync Here"; p.message = "Choose a folder your other Mac can reach too: in iCloud Drive or Dropbox, or on a drive you share."
        if p.runModal() == .OK, let u = p.url { c.turnOn(u) }
    }

    // MARK: Off

    private var off: some View {
        Section {
            LabeledContent("Sync is off") { Button("Turn On…") { choose() } }
            note("Edit the same photos on two or more Macs. Choose a folder they all reach, such as one in iCloud Drive or Dropbox or on a shared drive, and do the same on the other Mac. There's no account, and nothing goes anywhere but that folder.")
            note(Self.what)
        }
    }
    static let what = "What syncs: develop settings, masks, snapshots, virtual copies, ratings, flags, labels, keywords, titles and other texts, places, and collections. Your photos don't: each Mac needs its own copy of the same files. A photo is recognised by its contents, so its name and folder can differ."

    // MARK: On

    private var look: (String, Color) {
        if c.syncing { return ("arrow.triangle.2.circlepath", .accentColor) }
        switch c.status.state {
        case .upToDate: return ("checkmark.circle.fill", .green)
        case .paused: return ("pause.circle.fill", .secondary)
        case .waiting: return ("clock.fill", .secondary)
        case .needsYou: return ("questionmark.circle.fill", .orange)
        case .problem: return ("exclamationmark.triangle.fill", .orange)
        case .off: return ("circle", .secondary)
        }
    }

    private var state: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: look.0).foregroundStyle(look.1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.syncing ? (c.progress.isEmpty ? "Syncing…" : c.progress + "…") : c.status.message).fixedSize(horizontal: false, vertical: true)
                    if let d = c.status.lastSync { Text("Last synced \(d.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if c.settings.paused { Button("Resume") { c.setPaused(false) } } else {
                    Button("Pause") { c.setPaused(true) }
                    Button("Sync Now") { c.syncNow() }.disabled(c.syncing)
                }
            }
            LabeledContent("Folder") {
                HStack {
                    Text((c.settings.folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(c.settings.folder)
                    Button("Change…") { choose() }
                }
            }
            LabeledContent("Every file here and in the folder stays as it is") { Button("Stop Syncing") { c.stopSyncing() } }.font(.callout).foregroundStyle(.secondary)
        } footer: { note(Self.what) }
    }

    @ViewBuilder private var question: some View {
        switch c.status.question {
        case .emptied:
            Section("Emptied on purpose, or a new folder in its place?") {
                Button("Put This Mac's Edits Back") { c.syncNow(FolderSyncRequest(refill: true)) }.disabled(c.syncing)
            }
        case .resets:
            Section("Many edits are gone from this Mac") {
                note("If their files were deleted by accident, bring the edits back from the sync folder. If you did reset those photos, reset them on the other Macs too.")
                HStack {
                    Button("Bring Them Back") { c.syncNow(FolderSyncRequest(resets: .bringBack)) }
                    Button("Reset Them Everywhere") { c.syncNow(FolderSyncRequest(resets: .accept)) }
                }.disabled(c.syncing)
            }
        case nil: EmptyView()
        }
    }

    // MARK: Changed on two Macs

    @ViewBuilder private var conflicts: some View {
        if !c.conflicts.isEmpty {
            Section("Changed on two Macs at once") {
                note("Both versions are kept. A photo's other look is one of its snapshots, named after the Mac. Keep one to settle it everywhere.")
                ForEach(c.conflicts.prefix(50)) { x in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(x.item).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(x.path ?? x.item)
                            Text(x.what).foregroundStyle(.secondary).lineLimit(1)
                        }
                        ForEach(x.choices) { v in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(v.value).lineLimit(2)
                                    Text("\(v.mac), \(v.date.formatted(date: .abbreviated, time: .shortened))\(v.shown ? " · shown now" : "")").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Keep This") { c.settle(x, v) }.controlSize(.small).disabled(c.syncing)
                                    .accessibilityLabel("Keep \(v.mac)'s \(x.what) of \(x.item)")
                            }
                        }
                    }
                }
                if c.conflicts.count > 50 { note("And \(c.conflicts.count - 50) more.") }
            }
        }
    }

    // MARK: Waiting, uncertain, wrong

    @ViewBuilder private var waiting: some View {
        let s = c.status
        if s.problems.contains(where: { $0 != s.message }) {
            Section("Problems") { ForEach(s.problems.prefix(20), id: \.self) { p in Label(p, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true) } }
        }
        if s.photosWaiting > 0 || s.photosToRead > 0 || s.filesArriving > 0 || !s.uncertain.isEmpty {
            Section("Waiting") {
                if s.filesArriving > 0 { note("\(s.filesArriving) file\(s.filesArriving == 1 ? " is" : "s are") still arriving in the folder.") }
                if s.photosToRead > 0 { note("\(s.photosToRead) photo\(s.photosToRead == 1 ? "" : "s") still to be read on this Mac.") }
                if s.photosWaiting > 0 {
                    note("\(s.photosWaiting) edited photo\(s.photosWaiting == 1 ? " isn't" : "s aren't") on this Mac. The edits wait until \(s.photosWaiting == 1 ? "it is" : "they are"): \(s.waitingNames.prefix(6).joined(separator: ", "))\(s.photosWaiting > min(6, s.waitingNames.count) ? "…" : "").")
                }
                ForEach(s.uncertain.prefix(20), id: \.self) { note($0) }
            }
        }
    }

    @ViewBuilder private var macs: some View {
        Section("Other Macs") {
            if c.status.macs.isEmpty { note("None yet. Turn sync on there with the same folder.") }
            ForEach(c.status.macs) { m in LabeledContent(m.name) { Text(m.date.formatted(date: .abbreviated, time: .shortened)) } }
        }
    }

    // MARK: People

    private var people: some View {
        Section {
            Toggle("Sync names of people and where their faces are", isOn: Binding(get: { c.settings.people }, set: { c.setPeople($0) }))
            note("Off, because who is in a photo is biometric information, and whoever can open the folder could read it. Turning it off again stops sending; names already in the folder stay there, and on the other Macs. What Photon uses to recognise a face never leaves this Mac either way.")
        }
    }

    // MARK: Earlier versions

    private var earlier: some View {
        Section {
            DisclosureGroup("Earlier versions (\(c.earlier.count))", isExpanded: $showsEarlier) {
                note("Before sync replaces a file of edits here, it keeps the one that was there for 90 days.")
                ForEach(c.earlier.prefix(100)) { e in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Self.name(e)).lineLimit(1).truncationMode(.middle).help(e.path)
                            Text(e.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Put Back") { c.restore(e) }.controlSize(.small)
                    }
                }
                if c.earlier.count > 100 { note("And \(c.earlier.count - 100) more, in photon-cli folder-sync earlier.") }
            }
        }
    }
    static func name(_ e: FolderSyncEarlier) -> String {
        switch e.name {
        case "collections.json": "Collections"
        case "keywords.json": "Keyword list"
        default: e.name.replacingOccurrences(of: Sidecar.suffix, with: "").replacingOccurrences(of: Sidecar.legacySuffix, with: "")
        }
    }
}
