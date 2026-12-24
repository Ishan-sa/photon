import AppKit

/// Numbers every step that can be undone in Photos, on photos, the library and the modules' settings
/// alike, so that ⌘Z takes back whichever came last.
@MainActor enum StepClock { static var now = 0 }

/// ⌘Z and ⇧⌘Z for a module's own settings.
@MainActor protocol ModuleUndoing: AnyObject {
    /// "Undo Print Layout".
    var undoName: String { get }
    var undoStamp: Int? { get }
    var redoStamp: Int? { get }
    func undo()
    func redo()
}

/// The settings a module had. A slider's drag, or words typed without a pause, are one step.
@MainActor final class ModuleUndo<State> {
    private var undos: [(stamp: Int, state: State)] = [], redos: [(stamp: Int, state: State)] = []
    private var last: (key: String, at: Date, stamp: Int)?
    /// Its own changes aren't steps.
    private var quiet = false

    var undoStamp: Int? { undos.last?.stamp }
    var redoStamp: Int? { redos.last?.stamp }

    /// The settings are changing from `old`. Changes with different `key`s never join.
    func note(_ old: State, key: String = "") {
        guard !quiet else { return }
        if let last, last.key == key, last.stamp == StepClock.now, joins(Date().timeIntervalSince(last.at)) { self.last!.at = Date() } else {
            StepClock.now += 1
            undos.append((StepClock.now, old))
            if undos.count > 100 { undos.removeFirst() }
            last = (key, Date(), StepClock.now)
        }
        redos = []
    }
    /// Whether a change belongs with the one `since` seconds before it.
    private func joins(_ since: TimeInterval) -> Bool {
        if LRSystem.harness { return since < 1 }
        if CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) < since { return false }          // pressed again since
        return since < 1 || NSEvent.pressedMouseButtons & 1 == 1
    }
    /// The next change is a step of its own.
    func close() { last = nil }
    func clear() { undos = []; redos = []; last = nil }
    /// Changes every state kept: what another program did to the same file.
    func rebase(_ f: (State) -> State) {
        for i in undos.indices { undos[i].state = f(undos[i].state) }
        for i in redos.indices { redos[i].state = f(redos[i].state) }
    }

    /// Goes back a step (or, with `forward`, makes it again): `set` is given the settings to have.
    func step(from now: State, forward: Bool = false, _ set: (State) -> Void) {
        guard let s = forward ? redos.popLast() : undos.popLast() else { return }
        if forward { undos.append((s.stamp, now)) } else { redos.append((s.stamp, now)) }
        last = nil
        quiet = true
        set(s.state)
        quiet = false
    }
}
