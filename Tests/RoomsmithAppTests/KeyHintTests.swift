import AppKit
import SwiftUI
import Testing
import RoomsmithCore
@testable import Roomsmith

/// The key-hint bar must only name keys that do something in the current state, and light up the held ones.
@MainActor
struct KeyHintTests {
    private func labels(_ hints: [KeyHint]) -> [String] { hints.map(\.label) }
    private func hint(_ key: HintKey, _ hints: [KeyHint]) -> String? { hints.first { $0.keys == [key] }?.label }

    // MARK: 3D contexts

    @Test func walkingShowsCrouchAndWallsAndTheMouseStep() {
        var c = SceneHintContext(mode: .firstPerson)
        #expect(hint(.c, KeyHint.scene(c)) == "Crouch")
        #expect(hint(.space, KeyHint.scene(c)) == "Through walls")
        #expect(hint(.click, KeyHint.scene(c)) == "Capture mouse")
        #expect(hint(.escape, KeyHint.scene(c)) == nil)
        c.pointerLocked = true
        #expect(hint(.escape, KeyHint.scene(c)) == "Free mouse")
        #expect(hint(.click, KeyHint.scene(c)) == nil)
        c.collision = false
        #expect(hint(.space, KeyHint.scene(c)) == nil, "without collision nothing blocks")
    }

    @Test func selectionKeysOnlyWithASelection() {
        var c = SceneHintContext(mode: .orbit)
        #expect(hint(.delete, KeyHint.scene(c)) == nil)
        c.selection = HintSelection(any: true, deletable: false, movable: false, rotatable: false)
        #expect(hint(.escape, KeyHint.scene(c)) == "Deselect")
        #expect(hint(.delete, KeyHint.scene(c)) == nil, "locked objects cannot be deleted")
        c.selection.deletable = true
        #expect(hint(.delete, KeyHint.scene(c)) == "Delete")
        // R and the arrows only work in the plan.
        c.selection.rotatable = true
        #expect(hint(.r, KeyHint.scene(c)) == nil)
        c.drag = .move
        #expect(hint(.space, KeyHint.scene(c)) == "Fine move")
        #expect(hint(.option, KeyHint.scene(c)) == "No snapping")
        c.snapping = false
        #expect(hint(.option, KeyHint.scene(c)) == nil)
        c.drag = .rotate
        #expect(hint(.option, KeyHint.scene(c)) == nil)
    }

    // MARK: Plan contexts

    @Test func wallStepsFollowTheDrawing() {
        var c = PlanHintContext(tool: .wall)
        #expect(hint(.click, KeyHint.plan(c)) == "Start wall")
        #expect(hint(.digits, KeyHint.plan(c)) == nil)
        c.points = 1
        #expect(hint(.digits, KeyHint.plan(c)) == "Type length")
        #expect(hint(.enter, KeyHint.plan(c)) == nil, "one corner is no wall yet")
        c.points = 2
        #expect(hint(.enter, KeyHint.plan(c)) == "Finish")
        #expect(hint(.doubleClick, KeyHint.plan(c)) == "Last corner")
        #expect(!labels(KeyHint.plan(c)).contains("First corner closes"))
        c.points = 3
        #expect(labels(KeyHint.plan(c)).contains("First corner closes"))
        c.typing = true
        #expect(hint(.enter, KeyHint.plan(c)) == "Apply length")
        #expect(!labels(KeyHint.plan(c)).contains("Pan"), "Space belongs to the typed text")
    }

    @Test func otherPlanTools() {
        #expect(hint(.enter, KeyHint.plan(PlanHintContext(tool: .room, points: 2))) == nil)
        #expect(hint(.enter, KeyHint.plan(PlanHintContext(tool: .room, points: 3))) == "Close room")
        #expect(labels(KeyHint.plan(PlanHintContext(tool: .room, points: 3))).contains("First corner closes"))
        #expect(hint(.f, KeyHint.plan(PlanHintContext(tool: .door))) == "Flip hinge")
        let opening = KeyHint.plan(PlanHintContext(tool: .opening))
        #expect(hint(.f, opening) == nil && hint(.shift, opening) == nil, "a plain opening has no hinge")
        #expect((0...2).map { hint(.click, KeyHint.plan(PlanHintContext(tool: .dimension, points: $0))) } == ["First point", "Second point", "Place line"])
        #expect(hint(.click, KeyHint.plan(PlanHintContext(tool: .calibrate, hasCalibrationImage: false))) == nil)
        #expect(hint(.option, KeyHint.plan(PlanHintContext(tool: .wall, snapping: false))) == nil)
        for drag in [PlanHintContext.Drag.move, .handle, .rotate] {
            #expect(hint(.option, KeyHint.plan(PlanHintContext(drag: drag))) != nil)
            #expect(hint(.option, KeyHint.plan(PlanHintContext(drag: drag, snapping: false))) == nil)
        }
    }

    @Test func keysOfThePlanNeedItsFocus() {
        let all = HintSelection(any: true, deletable: true, movable: true, rotatable: true)
        let away = labels(KeyHint.plan(PlanHintContext(selection: all, focused: false)))
        #expect(away == ["Move", "Delete", "Add", "Deselect"], "Rotate, Nudge and Space go to the focused view")
        let wall = KeyHint.plan(PlanHintContext(tool: .wall, focused: false, points: 2))
        #expect(hint(.escape, wall) == nil && hint(.delete, wall) == nil, "an unfocused plan cannot cancel a wall")
        #expect(labels(KeyHint.plan(PlanHintContext(selection: all))).contains("Rotate"))
        #expect(hint(.space, KeyHint.scene(SceneHintContext(focused: false))) == nil)
        #expect(hint(.space, KeyHint.scene(SceneHintContext())) == "Look only")
        #expect(hint(.c, KeyHint.scene(SceneHintContext(mode: .firstPerson, focused: false))) == "Crouch", "walk keys stay")
    }

    @Test func panningWithoutSpaceDoesNotNameSpace() throws {
        let (model, view, _) = try plan()
        for tool in [EditorTool.hand, .wall] {  // Hand tool drag, middle button drag
            model.tool = tool
            let before = view.keyHintState()
            view.beginPan(.zero)
            #expect(view.keyHintState() == before)
            view.endPan()
            #expect(view.keyHintState() == before)
        }
        #expect(!labels(KeyHint.plan(PlanHintContext(tool: .hand))).isEmpty)
        #expect(labels(KeyHint.plan(PlanHintContext(tool: .hand, spaceHeld: true))) == ["Pan"])
    }

    // MARK: Fitting

    @Test func narrowPanesDropTheLeastImportantHintsFirst() throws {
        let hints = KeyHint.scene(SceneHintContext(mode: .firstPerson, pointerLocked: true))
        let layouts = KeyHint.layouts(hints)
        #expect(layouts.first == [hints])
        for rows in layouts { #expect(rows.count <= 3 && rows.allSatisfy { !$0.isEmpty }) }
        #expect(layouts[1].count == 2 && layouts[2].count == 3)
        #expect(layouts[1].flatMap { $0 } == hints && layouts[2].flatMap { $0 } == hints, "more rows still hold everything, in order")
        #expect(labels(try #require(layouts.last).flatMap { $0 }) == ["Walk"])
        let four = try #require(layouts.first { $0.flatMap { $0 }.count == 4 })
        #expect(labels(four.flatMap { $0 }) == ["Walk", "Walk faster", "Crouch", "Free mouse"])
    }

    private struct Canvas: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    /// The bar lets clicks through to the editor; only its button takes them, expanded and collapsed.
    @Test func onlyTheCollapseButtonTakesClicks() throws {
        let store = AppDefaults.store
        let before = store.object(forKey: ViewKey.keyHints)
        defer { store.set(before, forKey: ViewKey.keyHints) }
        let state = KeyHintState(hints: KeyHint.scene(SceneHintContext(mode: .orbit)))
        for shown in [true, false] {
            store.set(shown, forKey: ViewKey.keyHints)
            let size = NSHostingView(rootView: KeyHintBar(state: state)).fittingSize
            #expect(shown ? size.width > 200 : size.width < 60)
            // Never shown: SwiftUI answers hit tests only inside a window. The canvas stands for the plan or the 3D view.
            let canvas = NSView()
            let host = NSHostingView(rootView: Canvas(view: canvas).overlay { KeyHintBar(state: state) })
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let button = host.hitTest(NSPoint(x: size.width - 16, y: size.height / 2))
            #expect(button != nil && button !== canvas)
            if shown { #expect(host.hitTest(NSPoint(x: 40, y: size.height / 2)) === canvas) }
        }
    }

    // MARK: The editors feed the bar

    private func key(_ type: NSEvent.EventType, _ c: String, _ code: UInt16, _ w: NSWindow?, _ mods: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: w?.windowNumber ?? 0, context: nil,
                         characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!
    }

    private func plan() throws -> (AppModel, PlanNSView, UUID) {
        var p = AppModel.starterProject()
        let def = try #require(BuiltinCatalog.definition("sofa.3seat.2100"))
        p.addDefinition(def)
        let id = try p.addInstance(definitionId: def.id, levelId: try #require(p.levels.first).id, position: P3(3000, 3000, 0))
        let model = AppModel(project: p)
        let view = PlanNSView(model: model)
        view.fit(selectionOnly: false)
        return (model, view, id)
    }

    private func click(_ v: PlanNSView, _ p: V2) {
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(with: t, location: v.convert(v.vp.screen(p), to: nil), modifierFlags: [], timestamp: 0,
                                       windowNumber: v.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if t == .leftMouseDown { v.mouseDown(with: e) } else { v.mouseUp(with: e) }
        }
    }

    @Test func planBarFollowsSelectionSpaceAndLock() throws {
        let (model, view, id) = try plan()
        #expect(hint(.r, view.keyHintState().hints) == nil)
        model.selection = [id]
        #expect(hint(.r, view.keyHintState().hints) == "Rotate")
        model.perform("Lock") { try $0.setLocked([id], true) }
        #expect(hint(.r, view.keyHintState().hints) == nil)
        view.keyDown(with: key(.keyDown, " ", 49, view.window))
        #expect(view.keyHintState().held == [.space])
        #expect(labels(view.keyHintState().hints) == ["Pan"])
        view.keyUp(with: key(.keyUp, " ", 49, view.window))
        #expect(view.keyHintState().held.isEmpty)
        view.flagsChanged(with: key(.keyDown, "", 56, view.window, .shift))
        #expect(view.keyHintState().held == [.shift])
    }

    @Test func planBarShowsTheTypedWallLength() throws {
        let (model, view, _) = try plan()
        model.tool = .wall
        view.sync(projectId: model.project.id, revision: model.store.contentRevision, levelId: model.activeLevelId, tool: .wall, frameRequest: 0)
        click(view, V2(1000, 1000))
        #expect(hint(.digits, view.keyHintState().hints) == "Type length")
        view.keyDown(with: key(.keyDown, "2", 19, view.window))
        #expect(view.keyHintState().message?.hasPrefix("Length: 2") == true)
        #expect(hint(.enter, view.keyHintState().hints) == "Apply length")
    }

    @Test func walkKeysLightUpWhileHeld() {
        let scene = SceneRenderer(model: AppModel(project: AppModel.starterProject()), interactive: true)
        scene.start()
        defer { scene.teardown() }
        scene.setViewMode(.firstPerson)
        #expect(scene.keyHintContext().mode == .firstPerson)
        for code in [KeyCode.c, KeyCode.space, KeyCode.up, KeyCode.e] { _ = scene.keyDown(code: code, modifiers: []) }
        #expect(scene.heldHintKeys(modifiers: .shift) == [.c, .space, .w, .e, .shift])
        _ = scene.keyUp(code: KeyCode.e)
        _ = scene.keyUp(code: KeyCode.c)
        #expect(scene.heldHintKeys(modifiers: []) == [.space, .w])
        scene.releaseInput()
        #expect(scene.heldHintKeys(modifiers: []).isEmpty)
    }
}
