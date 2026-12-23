import AppKit
import PhotonCore

/// `--ps-notes`: the Note and Count tools through their canvas events on a scratch document. Prints
/// PASS or FAIL per check and leaves notes, markers and the panel up for the picture.
enum NotesHarness {
    @MainActor static func run(_ a: [String]) async {
        let session = DocumentSession.shared
        guard a.contains("--ps-notes"), let doc = session.active else { return }
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func wait(_ ms: Int = 200) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func event(_ x: Double, _ y: Double, _ m: NSEvent.ModifierFlags = []) -> CanvasEvent {
            let p = CGPoint(x: x, y: y); return CanvasEvent(point: p, viewPoint: doc.mapping.toView(p), modifiers: m)
        }
        func go(_ t: any CanvasToolHandler, _ from: (Double, Double), _ to: (Double, Double)? = nil, _ m: NSEvent.ModifierFlags = []) {
            t.down(event(from.0, from.1, m), doc: doc, session: session)
            if let to { for k in [0.5, 1.0] { t.drag(event(from.0 + (to.0 - from.0) * k, from.1 + (to.1 - from.1) * k, m), doc: doc, session: session) } }
            let e = to ?? from
            t.up(event(e.0, e.1, m), doc: doc, session: session)
        }
        var notes: [DocNote] { doc.document.notes }
        var counts: [CountGroup] { doc.document.counts }
        let note = NoteToolHandler.shared, count = CountToolHandler.shared, ui = NotesUI.shared
        ui.author = "Tester"

        session.tool = .note
        await wait(400)
        go(note, (200, 150))
        check("a click leaves a note", notes.count == 1 && notes[0].point == CGPoint(x: 200, y: 150) && notes[0].author == "Tester")
        check("and opens the Notes panel", WorkspaceController.shared.layout.isShowing(PanelID.notes))
        if let n = notes.first { doc.editNote(n.id) { $0.text = "Brighten" }; doc.editNote(n.id) { $0.text = "Brighten this window" } }
        go(note, (500, 300))
        check("typing is one step of its own", notes.count == 2 && notes[0].text == "Brighten this window")
        doc.undo(); doc.undo()
        check("undone in one", notes.count == 1 && notes[0].text.isEmpty)
        doc.redo(); doc.redo()
        go(note, (504, 304), (604, 354))
        check("a drag moves a note", notes.count == 2 && notes[1].point == CGPoint(x: 600, y: 350))
        ui.step(1, in: doc)
        check("Next goes round", ui.index(doc) == 0)
        go(note, (-40, 20))
        check("none off the canvas", notes.count == 2)
        go(note, (300, 420))
        doc.deleteNote(notes[2].id)
        check("Delete, and the one before is shown", notes.count == 2 && ui.index(doc) == 1)

        session.tool = .count
        for p in [(100.0, 400.0), (180, 420), (260, 400)] { go(count, p) }
        check("clicks count up in a group", counts.count == 1 && counts[0].markers.count == 3 && counts[0].name == "Count Group 1")
        go(count, (180, 420), (180, 480))
        check("a drag moves a marker", counts[0].markers.count == 3 && counts[0].markers[1].point == CGPoint(x: 180, y: 480))
        go(count, (100, 400), nil, .option)
        check("⌥-click deletes one", counts[0].markers.count == 2 && counts[0].markers[0].point == CGPoint(x: 180, y: 480))
        doc.undo()
        check("undo brings it back", counts[0].markers.count == 3)
        go(count, (700, 100), nil, .option)
        check("⌥-click on nothing adds none", counts[0].markers.count == 3)
        doc.change(label: "New Count Group") { $0.addCountGroup() }
        go(count, (650, 480)); go(count, (740, 500), (760, 520))
        check("a new group counts from 1", counts.count == 2 && counts[1].markers.count == 2 && counts[1].color != counts[0].color)
        check("a marker follows the drag that made it", counts[1].markers[1].point == CGPoint(x: 760, y: 520))
        let was = doc.document
        doc.change(label: "Crop") { $0 = DocumentOps.crop($0, to: CGRect(x: 50, y: 50, width: 800, height: 500)) }
        check("a crop carries them along", notes[0].point == CGPoint(x: 150, y: 100) && counts[0].markers[0].point == CGPoint(x: 50, y: 350))
        doc.undo()
        check("and undo puts them back", doc.document == was)
        if a.contains("--ps-notes-tool-note") {
            session.tool = .note
            go(note, (400, 100))
            await wait(700)
            let text = NSApp.windows.compactMap { $0.firstResponder as? NSTextView }.first
            check("a new note's text has the keyboard", text != nil)
            text?.insertText("Straighten this wall", replacementRange: NSRange(location: 0, length: 0))
            await wait()
            check("and typing goes into it", notes.last?.text == "Straighten this wall")
        }
        await wait(500)
        print("notes suite: \(passed) passed, \(failed) failed")
    }
}
