import Foundation
import RoomsmithCore

// What the key-hint bar says. Pure: a context (mode, tool, step, selection, drag) goes in, the list of hints comes out.
// Every hint must match a real handler: `SceneRenderer.keyDown` and `WalkController.tick` for 3D, `PlanNSView.keyDown`
// and the tool handlers for the plan. The view is `KeyHintBar`.

/// One keycap (or pointer action) of a hint.
enum HintKey: String, Hashable, CaseIterable {
    case a, c, d, e, f, h, q, r, s, v, w
    case left, right, up, down
    case space, shift, option, command, escape, delete, enter
    case digits
    case click, doubleClick, drag, scroll

    /// Text on the cap; nil for the arrows, which show `symbol`.
    var title: String? {
        switch self {
        case .left, .right, .up, .down: nil
        case .space: "Space"
        case .shift: "⇧ Shift"
        case .option: "⌥ Option"
        case .command: "⌘"
        case .escape: "Esc"
        case .delete: "⌫"
        case .enter: "↩ Enter"
        case .digits: "0–9"
        case .click: "Click"
        case .doubleClick: "Double-click"
        case .drag: "Drag"
        case .scroll: "Scroll"
        default: rawValue.uppercased()
        }
    }

    var symbol: String? {
        switch self {
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .up: "arrow.up"
        case .down: "arrow.down"
        default: nil
        }
    }

    /// Mouse and trackpad actions look different from keys.
    var isPointer: Bool {
        switch self {
        case .click, .doubleClick, .drag, .scroll: true
        default: false
        }
    }

    var spoken: String {
        switch self {
        case .left, .right, .up, .down: "\(rawValue) arrow"
        case .shift: "Shift"
        case .option: "Option"
        case .command: "Command"
        case .escape: "Escape"
        case .delete: "Delete"
        case .enter: "Enter"
        case .digits: "Digits"
        default: title ?? rawValue
        }
    }
}

/// Keycaps plus what they do. `priority` 0 stays longest when the pane gets narrow.
struct KeyHint: Equatable {
    var keys: [HintKey]
    var label: String
    var priority: Int

    init(_ keys: HintKey..., label: String, priority: Int) {
        self.keys = keys
        self.label = label
        self.priority = priority
    }
}

/// What the bar shows now. Published only when it changes.
struct KeyHintState: Equatable {
    var hints: [KeyHint] = []
    /// Keys that are down; their caps light up.
    var held: Set<HintKey> = []
    /// Plan only: a typed length or a reason why the tool cannot work here. Stays visible when the hints are off.
    var message: String?
}

/// What the editing keys can do with the current selection.
struct HintSelection: Equatable {
    var any = false
    var deletable = false
    var movable = false
    var rotatable = false
}

// MARK: - 3D

struct SceneHintContext: Equatable {
    enum Drag: Equatable {
        /// Furniture on the floor or along a gizmo axis.
        case move
        /// Gizmo ring.
        case rotate
    }

    var mode: SceneViewMode = .orbit
    var tool: EditorTool = .select
    var selection = HintSelection()
    var drag: Drag?
    /// Space held outside first person: temporary Hand tool.
    var spaceHand = false
    /// Points of the measurement: 0, 1 or 2 (done).
    var measurePoints = 0
    var pointerLocked = false
    /// Walk setting "collision": without it nothing blocks, so Space has nothing to do.
    var collision = true
    /// Snapping is on in the project settings, so Option has something to switch off.
    var snapping = true
    /// The 3D view has the keyboard focus. Walk and fly keys are named without it too: a click into the view is enough.
    var focused = true
}

extension KeyHint {
    static func scene(_ c: SceneHintContext) -> [KeyHint] {
        if let drag = c.drag { return sceneDrag(drag, snapping: c.snapping) }
        if c.mode == .firstPerson { return walk(c) }
        var out = camera(c.mode)
        if c.tool == .hand || c.spaceHand {
            if c.tool == .hand { out.append(KeyHint(.v, label: "Select tool", priority: 1)) }
            else { out.append(KeyHint(.space, label: "Look only", priority: 1)) }
            return out
        }
        if c.tool == .measure {
            out.insert(KeyHint(.click, label: c.measurePoints == 1 ? "Second point" : "First point", priority: 0), at: 0)
            out.append(KeyHint(.escape, label: c.measurePoints == 0 ? "Select tool" : "Clear", priority: 1))
            if c.focused { out.append(KeyHint(.space, label: "Look only", priority: 6)) }
            return out
        }
        out.append(KeyHint(.click, label: "Select", priority: 3))
        if c.selection.any {
            out.append(KeyHint(.shift, .click, label: "Add", priority: 6))
            if c.selection.deletable { out.append(KeyHint(.delete, label: "Delete", priority: 2)) }
            out.append(KeyHint(.escape, label: "Deselect", priority: 3))
        }
        if c.focused { out.append(KeyHint(.space, label: "Look only", priority: 6)) }
        return out
    }

    private static func camera(_ mode: SceneViewMode) -> [KeyHint] {
        switch mode {
        case .free:
            [KeyHint(.w, .a, .s, .d, label: "Fly", priority: 0), KeyHint(.q, .e, label: "Down / up", priority: 1),
             KeyHint(.shift, label: "Fly faster", priority: 1), KeyHint(.option, label: "Fly slower", priority: 4),
             KeyHint(.drag, label: "Look", priority: 3)]
        case .top:
            [KeyHint(.drag, label: "Pan", priority: 0), KeyHint(.shift, .drag, label: "Turn", priority: 4),
             KeyHint(.command, .scroll, label: "Zoom", priority: 4)]
        case .orbit, .aerial, .firstPerson:
            [KeyHint(.drag, label: "Orbit", priority: 0), KeyHint(.shift, .drag, label: "Pan", priority: 1),
             KeyHint(.command, .scroll, label: "Zoom", priority: 4)]
        }
    }

    private static func walk(_ c: SceneHintContext) -> [KeyHint] {
        var out = [KeyHint(.w, .a, .s, .d, label: "Walk", priority: 0), KeyHint(.shift, label: "Walk faster", priority: 0),
                   KeyHint(.option, label: "Walk slower", priority: 4), KeyHint(.left, .right, label: "Turn", priority: 5),
                   KeyHint(.c, label: "Crouch", priority: 1)]
        if c.collision { out.append(KeyHint(.space, label: "Through walls", priority: 1)) }
        out.append(KeyHint(.e, label: "Open / close", priority: 2))
        out.append(KeyHint(.shift, .e, label: "Tilt window", priority: 6))
        if c.pointerLocked {
            out.append(KeyHint(.escape, label: "Free mouse", priority: 0))
        } else {
            out.append(KeyHint(.click, label: "Capture mouse", priority: 3))
            out.append(KeyHint(.drag, label: "Look", priority: 4))
        }
        return out
    }

    private static func sceneDrag(_ drag: SceneHintContext.Drag, snapping: Bool) -> [KeyHint] {
        let cancel = KeyHint(.escape, label: "Cancel", priority: 0)
        switch drag {
        case .move:
            return [KeyHint(.space, label: "Fine move", priority: 0)] + (snapping ? [KeyHint(.option, label: "No snapping", priority: 1)] : []) + [cancel]
        case .rotate: return (snapping ? [KeyHint(.option, label: "Free angle", priority: 1)] : []) + [cancel]
        }
    }
}

// MARK: - Plan

struct PlanHintContext: Equatable {
    enum Drag: Equatable { case move, handle, rotate, marquee }

    var tool: EditorTool = .select
    var selection = HintSelection()
    var drag: Drag?
    /// Space held: the pointer only pans. (A pan with the Hand tool or the middle button needs no Space.)
    var spaceHeld = false
    /// The plan has the keyboard focus. In the split view the other pane may have it.
    var focused = true
    /// Corners or reference points set so far in the current tool.
    var points = 0
    /// A wall length is being typed.
    var typing = false
    /// Snapping is on in the project settings, so Option has something to switch off.
    var snapping = true
    /// Calibrate: there is a background image to work on.
    var hasCalibrationImage = true
    /// Shift and Command change the nudge step.
    var shift = false
    var command = false
    var unit: LengthUnit = .mm
}

extension KeyHint {
    static func plan(_ c: PlanHintContext) -> [KeyHint] {
        if let drag = c.drag { return planDrag(drag, snapping: c.snapping) }
        if c.spaceHeld { return [KeyHint(.space, .drag, label: "Pan", priority: 0)] }
        let hints = toolAndPan(c)
        if c.focused { return hints }
        let lost = c.tool == .select ? focusKeys : focusKeys.union([.delete, .escape])
        return hints.filter { lost.isDisjoint(with: $0.keys) }
    }

    /// Keys only the focused plan receives. Delete and Esc also act on the selection from elsewhere,
    /// but never reach a drawing tool without the focus.
    private static let focusKeys: Set<HintKey> = [.r, .f, .left, .right, .up, .down, .space, .enter, .digits]

    private static func toolAndPan(_ c: PlanHintContext) -> [KeyHint] {
        var out = tool(c)
        if c.tool == .hand { return out }
        if c.snapping, c.tool != .select { out.append(KeyHint(.option, label: "No snapping", priority: 5)) }
        // While a length is typed, Space belongs to the text.
        if !c.typing { out.append(KeyHint(.space, .drag, label: "Pan", priority: 5)) }
        return out
    }

    private static func planDrag(_ drag: PlanHintContext.Drag, snapping: Bool) -> [KeyHint] {
        let cancel = KeyHint(.escape, label: "Cancel", priority: 0)
        switch drag {
        case .move:
            return [KeyHint(.space, label: "Fine move", priority: 0)] + (snapping ? [KeyHint(.option, label: "No snapping", priority: 1)] : []) + [cancel]
        case .handle: return (snapping ? [KeyHint(.option, label: "No snapping", priority: 1)] : []) + [cancel]
        case .rotate: return (snapping ? [KeyHint(.option, label: "Free angle", priority: 1)] : []) + [cancel]
        case .marquee: return [cancel]
        }
    }

    private static func tool(_ c: PlanHintContext) -> [KeyHint] {
        let started = c.points > 0
        let leave = KeyHint(.escape, label: started ? "Cancel" : "Select tool", priority: 1)
        switch c.tool {
        case .select: return select(c)
        case .hand:
            return [KeyHint(.drag, label: "Pan", priority: 0), KeyHint(.command, .scroll, label: "Zoom", priority: 2),
                    KeyHint(.v, label: "Select tool", priority: 1)]
        case .wall:
            if c.typing {
                return [KeyHint(.enter, label: "Apply length", priority: 0), KeyHint(.delete, label: "Remove digit", priority: 1), leave]
            }
            guard started else { return [KeyHint(.click, label: "Start wall", priority: 0), leave] }
            var out = [KeyHint(.click, label: "Next corner", priority: 0), KeyHint(.digits, label: "Type length", priority: 1)]
            if c.points >= 2 { out.append(KeyHint(.enter, label: "Finish", priority: 0)) }
            out.append(KeyHint(.doubleClick, label: "Last corner", priority: 2))
            if c.points >= 3 { out.append(closeOnFirst) }
            return out + [KeyHint(.delete, label: "Remove corner", priority: 3), leave]
        case .room:
            guard started else {
                return [KeyHint(.click, label: "First corner", priority: 0), KeyHint(.doubleClick, label: "Detect room", priority: 1), leave]
            }
            var out = [KeyHint(.click, label: "Next corner", priority: 0)]
            if c.points >= 3 { out += [KeyHint(.enter, label: "Close room", priority: 0), closeOnFirst] }
            return out + [KeyHint(.delete, label: "Remove corner", priority: 3), leave]
        case .opening: return [KeyHint(.click, label: "Place on wall", priority: 0), leave]  // no hinge to flip
        case .door, .window:
            return [KeyHint(.click, label: "Place on wall", priority: 0), KeyHint(.f, label: "Flip hinge", priority: 1),
                    KeyHint(.shift, label: "Flip while held", priority: 4), leave]
        case .dimension:
            return [KeyHint(.click, label: ["First point", "Second point", "Place line"][min(c.points, 2)], priority: 0), leave]
        case .measure:
            return [KeyHint(.click, label: c.points == 1 ? "Second point" : "First point", priority: 0),
                    KeyHint(.escape, label: started ? "Clear" : "Select tool", priority: 1)]
        case .calibrate:
            guard c.hasCalibrationImage else { return [leave] }
            return [KeyHint(.click, label: c.points == 1 ? "Second reference" : "First reference", priority: 0), leave]
        }
    }

    /// Wall and room, from three corners on.
    private static let closeOnFirst = KeyHint(.click, label: "First corner closes", priority: 2)

    private static func select(_ c: PlanHintContext) -> [KeyHint] {
        guard c.selection.any else {
            return [KeyHint(.click, label: "Select", priority: 0), KeyHint(.drag, label: "Select area", priority: 1),
                    KeyHint(.command, .scroll, label: "Zoom", priority: 3)]
        }
        var out: [KeyHint] = []
        if c.selection.movable {
            let step: MM = c.command ? 100 : c.shift ? 10 : 1
            out.append(KeyHint(.drag, label: "Move", priority: 0))
            out.append(KeyHint(.left, .right, .up, .down, label: "Nudge \(c.unit.format(step))", priority: 2))
        }
        if c.selection.rotatable { out.append(KeyHint(.r, label: "Rotate", priority: 0)) }
        if c.selection.deletable { out.append(KeyHint(.delete, label: "Delete", priority: 1)) }
        out.append(KeyHint(.shift, .click, label: "Add", priority: 4))
        out.append(KeyHint(.escape, label: "Deselect", priority: 1))
        return out
    }
}

// MARK: - Fitting

extension KeyHint {
    /// What to try from wide to narrow: everything in one, two or three rows, then three rows without the least
    /// important hints until one is left. The order never changes.
    static func layouts(_ hints: [KeyHint]) -> [[[KeyHint]]] {
        guard !hints.isEmpty else { return [] }
        var out = (1...min(3, hints.count)).map { rows(hints[...], $0) }
        let byRank = hints.indices.sorted { (hints[$0].priority, $0) < (hints[$1].priority, $1) }
        for n in stride(from: hints.count - 1, through: 1, by: -1) {
            let keep = Set(byRank.prefix(n))
            out.append(rows(hints.indices.filter(keep.contains).map { hints[$0] }[...], min(3, n)))
        }
        return out
    }

    /// Splits into `count` rows so that the longest row is shortest (estimated by text length).
    private static func rows(_ hints: ArraySlice<KeyHint>, _ count: Int) -> [[KeyHint]] {
        guard count > 1 else { return [Array(hints)] }
        func width(_ rows: [[KeyHint]]) -> Int {
            rows.map { $0.reduce(0) { sum, h in sum + h.label.count + 4 + h.keys.reduce(0) { $0 + ($1.title?.count ?? 1) + 2 } } }.max() ?? 0
        }
        let options = (hints.startIndex + 1...hints.endIndex - count + 1).map { [Array(hints[..<$0])] + rows(hints[$0...], count - 1) }
        return options.min { width($0) < width($1) } ?? [Array(hints)]
    }
}

// MARK: - Selection facts

/// `HintSelection` of a model, recomputed only when the selection or the document changes (the 3D view asks every frame).
@MainActor
final class HintSelectionCache {
    private var key: (selection: Set<UUID>, revision: Int64)?
    private var facts = HintSelection()

    func facts(_ model: AppModel) -> HintSelection {
        let selection = model.selection, revision = model.store.contentRevision
        if let key, key.revision == revision, key.selection == selection { return facts }
        key = (selection, revision)
        facts = HintSelection(model)
        return facts
    }
}

extension HintSelection {
    @MainActor
    init(_ model: AppModel) {
        let p = model.project
        let movable = model.selection.filter { model.isMovable($0) }
        any = !model.selection.isEmpty
        deletable = model.selection.contains { !p.isLocked($0) }
        self.movable = !movable.isEmpty
        // Openings follow their wall; one kind that cannot turn (a background image) makes the whole command fail.
        var turns = false, blocked = false
        for id in movable {
            switch p.kind(of: id) {
            case .furniture, .group, .wall, .room, .skirting, .dimension: turns = true
            case .opening: break
            default: blocked = true
            }
        }
        rotatable = turns && !blocked
    }
}
