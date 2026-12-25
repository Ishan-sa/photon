import AppKit
import PhotonCore
import SwiftUI

/// Lightroom Classic's Import window (⇧⌘I): the source on the left, its photos with check marks
/// in the middle, Add or Copy at the top and the copy's options on the right.
struct ImportSheet: View {
    @Bindable var model: LibraryModel
    @Bindable var session: ImportSession
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sourceColumn.frame(width: 210)
                Divider()
                VStack(spacing: 0) {
                    grid
                    Divider()
                    gridBar
                }
                Divider()
                optionsColumn.frame(width: 250)
            }
            Divider()
            footer
        }
        .frame(width: 1120, height: 720)
        .background(Color(white: 0.13))
        .preferredColorScheme(.dark)
        // ⌘A / ⌘D (check all / none) are handled with the window's keys (ContentView.handleKey)
    }

    // MARK: Top: From, Add / Copy, To

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("FROM").font(.caption2.bold()).foregroundStyle(.secondary)
                Text(session.source?.title ?? "Choose a source").font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            }
            .frame(width: 300, alignment: .leading)
            Spacer()
            Picker("", selection: $session.copy) {
                Text("Add").tag(false).help("Use the photos where they are")
                Text("Copy").tag(true).help("Copy the photos into a folder, then use the copies")
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.large)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("TO").font(.caption2.bold()).foregroundStyle(.secondary)
                Text(session.copy ? (session.destination?.lastPathComponent ?? "Choose a destination") : "Where they are")
                    .font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(session.copy && session.destination == nil ? .orange : .primary)
            }
            .frame(width: 300, alignment: .trailing)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    // MARK: Left: the source

    private var sourceColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Source").font(.headline)
            Button { session.chooseFolder() } label: { Label("Choose Folder…", systemImage: "folder") }
                .help("A folder, a memory card or a drive")
            Button { session.choosePhotos() } label: { Label("Choose Photos…", systemImage: "photo.on.rectangle") }
                .help("Pick one photo or a few")
            Toggle("Include Subfolders", isOn: $session.includeSubfolders)
                .disabled(session.source?.folder == nil)
                .help("Also list the photos in folders inside this one (a card's DCIM folders)")
            Divider()
            Text("Recent").font(.caption.bold()).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(session.availableRecents, id: \.self) { u in
                        let on = session.source?.folder?.standardizedFileURL == u.standardizedFileURL
                        Button { session.setSource(.folder(u)) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isVolume(u) ? "sdcard" : "folder").foregroundStyle(.secondary)
                                Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .background(on ? Color.accentColor.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(u.path)
                    }
                    if session.availableRecents.isEmpty {
                        Text("Folders you import from show up here.").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    private func isVolume(_ u: URL) -> Bool { u.deletingLastPathComponent().path == "/Volumes" }

    // MARK: Middle: the photos

    @ViewBuilder private var grid: some View {
        if session.loading {
            ProgressView("Looking for photos…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.source == nil {
            VStack(spacing: 12) {
                Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 44, weight: .light)).foregroundStyle(.secondary)
                Text("Choose a folder, card or drive, or pick photos").foregroundStyle(.secondary)
                HStack {
                    Button("Choose Folder…") { session.chooseFolder() }
                    Button("Choose Photos…") { session.choosePhotos() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.candidates.isEmpty {
            Text(session.problem ?? "No photos here\(session.includeSubfolders ? "" : ". Try Include Subfolders").")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 138, maximum: 170), spacing: 8)], spacing: 8) {
                    ForEach(session.candidates) { c in
                        ImportCell(session: session, candidate: c, checked: session.checked.contains(c.id),
                                   duplicate: session.duplicates[c.id])
                            .onTapGesture { session.toggle(c.id, range: NSEvent.modifierFlags.contains(.shift)) }
                    }
                }
                .padding(12)
            }
            .background(Color(white: 0.1))
        }
    }

    private var gridBar: some View {
        HStack(spacing: 10) {
            Button("Check All") { session.checkAll() }.help("⌘A")
            Button("Uncheck All") { session.uncheckAll() }.help("⌘D")
            Spacer()
            Text("\(session.checked.count) of \(session.candidates.count) selected").monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Picker("Sort", selection: $session.sort) {
                ForEach(ImportSort.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .fixedSize()
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    // MARK: Right: what happens to the files

    private var optionsColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("File Handling").font(.headline)
                if session.copy {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Destination").font(.caption.bold()).foregroundStyle(.secondary)
                        HStack {
                            Text(session.destination?.path(percentEncoded: false) ?? "None chosen")
                                .font(.caption).lineLimit(2).truncationMode(.head)
                                .foregroundStyle(session.destination == nil ? .orange : .primary)
                            Spacer(minLength: 0)
                        }
                        Button("Choose…") { session.chooseDestination() }.controlSize(.small)
                    }
                    Toggle("Into subfolders by date", isOn: $session.byDate)
                        .help("yyyy/yyyy-mm-dd folders, from each photo's capture date (or the file's date)")
                    if let ex = session.destinationExample {
                        Text("e.g. \(ex)").font(.caption).foregroundStyle(.tertiary)
                    }
                    Toggle("Don't import suspected duplicates", isOn: $session.skipDuplicates)
                        .help("A file with the same name and size already in the destination folder is skipped")
                    Toggle("Also copy the JPEG next to each RAW", isOn: $session.withPartner)
                        .help("Off: only the RAW of a RAW+JPEG pair is copied. Photon edits the RAW either way.")
                    Text("The originals are only read: nothing on the source is moved, changed or deleted, and no file in the destination is replaced.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("The photos stay where they are. Your edits are saved next to each photo (photo.photon.json); the photo itself is never changed.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if session.sourceIsRemovable {
                        Label("This is a removable disk. Choose Copy to keep the photos after it's ejected.", systemImage: "sdcard")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider()
                applying
                Divider()
                Text("RAW + JPEG").font(.caption.bold()).foregroundStyle(.secondary)
                Text("A RAW shot with a JPEG shows as one photo, marked RAW: the RAW is the one you edit, and the JPEG is its partner.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                Toggle("Add to the photos already open", isOn: $session.addToOpen)
                    .disabled(model.items.isEmpty)
                    .help("Off: the window shows just the imported photos (Previous Import)")
            }
            .padding(14)
        }
    }

    /// Lightroom's Apply During Import panel.
    @ViewBuilder private var applying: some View {
        Text("Apply During Import").font(.headline)
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Text("Develop Settings").font(.caption).foregroundStyle(.secondary)
                Picker("", selection: $session.developPreset) {
                    Text("None").tag(UUID?.none)
                    ForEach(session.developPresets) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .labelsHidden()
            }
            GridRow {
                Text("Metadata").font(.caption).foregroundStyle(.secondary)
                MetadataPresetPicker(chosen: $session.metadataPreset).labelsHidden()
            }
        }
        .controlSize(.small)
        Text("Keywords").font(.caption).foregroundStyle(.secondary)
        TextField("Commas between", text: $session.keywords, axis: .vertical).textFieldStyle(.roundedBorder).controlSize(.small).lineLimit(2...5)
            .focused($typing)
            .onAppear { DispatchQueue.main.async { typing = false } }      // the keys are the photos' (⌘A, ⌘D) until it's clicked
        if session.developPreset != nil {
            Text("Photos that are edited already keep their edits.").font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Bottom

    private var footer: some View {
        HStack(spacing: 10) {
            if session.running {
                if session.progress.done < session.progress.total {
                    ProgressView(value: Double(session.progress.done), total: Double(max(session.progress.total, 1))).frame(width: 200)
                    Text("Copying \(session.progress.done) of \(session.progress.total)…").font(.caption)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Applying…").font(.caption)
                }
            } else if let p = session.problem, !session.candidates.isEmpty {
                Text(p).font(.caption).foregroundStyle(.red).lineLimit(2)
            } else if session.copy, session.skipDuplicates, !session.duplicates.isEmpty {
                Text("\(session.duplicates.count) already in the destination: they'll be skipped").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { model.importSession = nil }.keyboardShortcut(.cancelAction).disabled(session.running)
            Button(importTitle) { session.run(into: model) }
                .keyboardShortcut(.defaultAction)
                .disabled(!session.canImport || session.importCount == 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var importTitle: String {
        let n = session.importCount
        return "Import \(n) Photo\(n == 1 ? "" : "s")"
    }
}

/// One photo in the Import grid: its thumbnail, Lightroom's check mark and its kind.
private struct ImportCell: View {
    let session: ImportSession
    let candidate: ImportCandidate
    let checked: Bool
    /// The file already at the destination, for a suspected duplicate.
    let duplicate: URL?
    @State private var image: NSImage?

    var body: some View {
        let item = candidate.item
        VStack(spacing: 4) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Rectangle().fill(Color(white: 0.22))
                }
            }
            .frame(width: 128, height: 96)
            .opacity(checked && duplicate == nil ? 1 : 0.4)
            Text(candidate.name).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(checked ? .primary : .secondary)
            Text(candidate.date == .distantPast ? " " : candidate.date.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(6)
        .frame(maxWidth: .infinity)
        .background(checked && duplicate == nil ? Color.white.opacity(0.09) : Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 5))
        .overlay(alignment: .topLeading) {
            // a suspected duplicate is skipped whatever its check mark says: show it greyed, as Lightroom does
            let skipped = duplicate != nil
            Image(systemName: skipped ? "minus.square" : checked ? "checkmark.square.fill" : "square")
                .font(.system(size: 15))
                .foregroundStyle(skipped ? Color.white.opacity(0.35) : checked ? Color.white : Color.white.opacity(0.5),
                                 checked && !skipped ? Color.accentColor : .clear)
                .padding(4)
                .help(skipped ? "Already in the destination: it won't be copied again (turn off “Don't import suspected duplicates” to copy it anyway)"
                      : checked ? "Will be imported: click to leave it out (⇧-click for a range)" : "Left out: click to import it")
        }
        .overlay(alignment: .topTrailing) {
            if let badge = item.badge {
                Text(badge).font(.system(size: 8, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white)
                    .padding(6)
                    .help(item.editingNote)
            }
        }
        .overlay(alignment: .bottom) {
            if duplicate != nil {
                Text("Already there").font(.system(size: 9, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.orange.opacity(0.85), in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.black)
                    .padding(.bottom, 34)
                    .help("A file with this name and size is already at \(duplicate?.path ?? ""): it won't be copied again")
            }
        }
        .contentShape(Rectangle())
        .help(item.editingNote)
        .task(id: candidate.id) { image = await session.thumbnail(candidate) }
    }
}
