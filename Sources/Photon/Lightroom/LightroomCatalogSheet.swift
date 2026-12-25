import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Import from Lightroom Catalog…: the catalog, what it holds, what to bring over and what that writes; then
/// how it went and what couldn't come.
struct LightroomCatalogSheet: View {
    @Bindable var model: LibraryModel
    @Bindable var session: LightroomCatalogSession

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if let r = session.report { result(r) } else if session.catalog != nil { choices } else { empty }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 900, height: 640)
        .background(Color(white: 0.13))
        .preferredColorScheme(.dark)
    }

    // MARK: Top: the catalog

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("LIGHTROOM CLASSIC CATALOG").font(.caption2.bold()).foregroundStyle(.secondary)
                Text(session.url?.deletingPathExtension().lastPathComponent ?? "None chosen").font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    .help(session.url?.path ?? "")
            }
            Spacer()
            if session.stage != .done {
                Menu("Catalog") {
                    ForEach(session.found) { f in
                        Button(f.url.deletingPathExtension().lastPathComponent + (f.isLast ? "  (opened last)" : "")) { session.read(f.url) }
                    }
                    if session.found.isEmpty { Text("None found in the usual places") }
                    Divider()
                    Button("Choose Catalog…") { session.chooseCatalog() }
                }
                .fixedSize().disabled(session.busy)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            if session.stage == .reading {
                ProgressView("Reading a copy of the catalog…")
            } else {
                Image(systemName: "books.vertical").font(.system(size: 44, weight: .light)).foregroundStyle(.secondary)
                Text(session.found.isEmpty ? "No Lightroom Classic catalog in the usual places" : "Choose a catalog").foregroundStyle(.secondary)
                Button("Choose Catalog…") { session.chooseCatalog() }
            }
        }
    }

    // MARK: Before: what's there and what to bring

    private var choices: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView { holds.padding(18).frame(maxWidth: .infinity, alignment: .leading) }.frame(width: 400)
            Divider()
            ScrollView { options.padding(18).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .disabled(session.stage == .importing)
    }

    @ViewBuilder private var holds: some View {
        if let c = session.catalog {
            VStack(alignment: .leading, spacing: 14) {
                if c.isOpenInLightroom {
                    Label("Lightroom has this catalog open. Changes it hasn't saved yet may be missing.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("In the Catalog").font(.headline)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        row("Photos", c.photos.filter { $0.master == nil }.count)
                        row("Virtual copies", c.photos.filter { $0.master != nil }.count)
                        row("Folders", c.folderCount)
                        row("Collections", c.collections.filter { $0.kind != .smart && $0.kind != .quick && $0.kind != .set }.count)
                        row("Smart collections", c.collections.filter { $0.kind == .smart }.count)
                        if !c.publishServices.isEmpty { row("Publish services", c.publishServices.count) }
                        row("Keywords", c.keywords.filter { !$0.name.isEmpty }.count)
                    }
                }
                if let p = session.plan {
                    if !p.missingFolders.isEmpty { missing(p) }
                    if !p.dropped.isEmpty { counts("Won't Come Across", p.dropped, "These stay in Lightroom. Some, like Point Color, Photon has too, but can't read from a catalog: set them again there.") }
                    if !p.approximate.isEmpty { counts("May Look a Little Different", p.approximate, nil) }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(session.progress.total > 0 ? "Looking at photo \(session.progress.done) of \(session.progress.total)…" : "Looking for the photos…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func row(_ name: String, _ n: Int) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary)
            Text(n.formatted()).monospacedDigit().gridColumnAlignment(.trailing)
        }
    }

    private func missing(_ r: LightroomImportReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Not Found").font(.headline)
            Text("These folders aren't where the catalog says. Say where they are now, or connect the drive and import again later.").font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(r.missingFolders.prefix(60)) { f in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text((f.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text("\(f.photos) photo\(f.photos == 1 ? "" : "s")" + (f.offline.map { ", on “\($0)”, which isn't connected" } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if session.report == nil { Button("Locate…") { session.chooseFolder(for: f) }.controlSize(.small) }
                }
                .help(f.path)
            }
            if r.missingFolders.count > 60 { Text("and \(r.missingFolders.count - 60) more").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func counts(_ title: String, _ list: [LightroomImportReport.Count], _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                ForEach(list) { c in
                    GridRow(alignment: .top) {
                        Text(c.name).font(.callout).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        Text(c.count.formatted()).font(.callout).monospacedDigit().foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    }
                }
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Into Photon's Library").font(.headline)
                Toggle("Collections", isOn: $session.options.collections)
                Toggle("Smart Collections", isOn: $session.options.smartCollections)
                Toggle("Publish Services", isOn: $session.options.publishServices)
                    .help("Services that publish to a hard drive go on in Photon, with what they've published. Others come as collections.")
                Toggle("Keyword List", isOn: $session.options.keywords)
                Toggle("Folders", isOn: $session.options.folders).help("Smart collections look for photos in these folders")
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Text("With the Photos").font(.headline)
                Toggle("Write a small file beside each photo", isOn: $session.options.writeSidecars).fontWeight(.medium)
                Text(consent).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 7) {
                    Toggle("Develop Settings", isOn: $session.options.develop)
                    Toggle("Stars, Flags, Labels, Keywords, Titles and Locations", isOn: $session.options.marks)
                    Toggle("Virtual Copies", isOn: $session.options.virtualCopies)
                    Toggle("Snapshots", isOn: $session.options.snapshots)
                    Toggle("Stacks", isOn: $session.options.stacks)
                    Toggle("Lightroom's starting settings for photos you never edited", isOn: $session.options.startingSettings)
                        .disabled(!session.options.develop)
                        .help("Lightroom gives every RAW some sharpening and colour noise reduction. Off, photos you never edited start as Photon's do.")
                }
                .padding(.leading, 18).disabled(!session.options.writeSidecars)
            }
        }
        .toggleStyle(.checkbox)
        // (these change how many files there would be)
        .onChange(of: session.options) { old, new in
            var a = old; a.writeSidecars = new.writeSidecars
            if a != new, old.moved == new.moved { session.tryOut() }
        }
    }

    /// What saying yes writes, in plain words.
    private var consent: String {
        let n = session.plan.map { p in p.sidecars == 0 ? "No new files are needed now." : "This would write \(p.sidecars.formatted()) file\(p.sidecars == 1 ? "" : "s") in \(p.folderCount.formatted()) folder\(p.folderCount == 1 ? "" : "s")." } ?? "Counting them…"
        return "Photon keeps a photo's edits, stars, titles, virtual copies and snapshots in a small file next to it, like “photo.ARW.photon.json”. \(n) Your photos and the catalog aren't changed, and a file Photon already has keeps the changes you made in Photon. Without this, those stay in Lightroom and only what's above comes over."
    }

    // MARK: After

    private func result(_ r: LightroomImportReport) -> some View {
        ScrollView {
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 14) {
                    Label(r.cancelled ? "Stopped Before the End" : "Imported", systemImage: r.cancelled ? "pause.circle" : "checkmark.circle").font(.title3.weight(.semibold))
                    if r.cancelled { Text("What came over stays. Import again to go on from there.").font(.caption).foregroundStyle(.secondary) }
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        row("Collections", r.collections + r.sets)
                        row("Photos added to collections", r.collectionPhotos)
                        row("Smart collections", r.smartCollections)
                        if r.publishServices + r.publishFolders > 0 {
                            row("Publish services", r.publishServices)
                            row("Published folders", r.publishFolders)
                            row("Photos already published", r.publishedPhotos)
                        }
                        row("Keywords", r.keywords)
                        if session.options.writeSidecars {
                            row("Files beside photos", r.sidecars)
                            row("Photos with edits", r.edited)
                            row("Photos with stars, labels or other marks", r.marked)
                            row("Virtual copies", r.copies)
                            row("Snapshots", r.snapshots)
                            row("Stacks", r.stacks)
                            if r.kept > 0 { row("Edited in Photon too, left alone", r.kept) }
                            if r.unchanged > 0 { row("Already up to date", r.unchanged) }
                        }
                    }
                    if r.failureCount > 0 {
                        Text("\(r.failureCount) couldn't be written").font(.headline).foregroundStyle(.orange)
                        ForEach(r.failures, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                .frame(width: 380, alignment: .leading)
                VStack(alignment: .leading, spacing: 18) {
                    if !r.missingFolders.isEmpty { missing(r) }
                    if !r.dropped.isEmpty { counts("Didn't Come Across", r.dropped, "These stay in Lightroom. Some, like Point Color, Photon has too, but can't read from a catalog: set them again there.") }
                    if !r.approximate.isEmpty { counts("May Look a Little Different", r.approximate, nil) }
                    if r.missingFolders.isEmpty, r.dropped.isEmpty, r.approximate.isEmpty { Text("Everything came across.").foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(18)
        }
    }

    // MARK: Bottom

    private var footer: some View {
        HStack(spacing: 12) {
            if session.stage == .importing {
                ProgressView(value: Double(session.progress.done), total: Double(max(1, session.progress.total))).frame(width: 260)
                Text(session.stopping ? "Stopping…" : session.progress.total > 0 ? "\(session.progress.done) of \(session.progress.total)" : "Importing…").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else if let p = session.problem {
                Text(p).font(.caption).foregroundStyle(.orange).lineLimit(2)
            } else if session.stage != .done {
                Text("The catalog is only read, from a private copy.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if session.stage == .done {
                Button("Done") { model.lightroomCatalog = nil }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel") { session.cancel(model) }.keyboardShortcut(.cancelAction).disabled(session.stopping)
                Button("Import") { session.run(into: model) }.keyboardShortcut(.defaultAction).disabled(!session.canImport)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }
}
