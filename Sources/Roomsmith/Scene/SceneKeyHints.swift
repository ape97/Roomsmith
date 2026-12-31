import AppKit
import RoomsmithCore
import SwiftUI

/// Bottom of the 3D view: 1 m reference bar, then the key-hint bar with the walk and drag readouts. Its own view, so
/// walk values and pressed keys only re-evaluate this part.
struct SceneKeyHints: View {
    let ui: SceneUIState

    var body: some View {
        let walk = ui.viewMode == .firstPerson ? ui.walk : nil
        VStack(spacing: 6) {
            if let walk, let pt = walk.scalePoints {
                VStack(spacing: 2) {
                    Rectangle().fill(Color.primary).frame(width: CGFloat(pt), height: 3)
                    Text(String(format: "1 m at %.1f m", Double(walk.scaleDepthDm) / 10)).font(.caption2.monospacedDigit())
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .glassPanel(in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("sceneView.walk.scale")
                .allowsHitTesting(false)
            }
            KeyHintBar(state: ui.keyHints.state, readouts: readouts(walk))
        }
    }

    private func readouts(_ walk: WalkHUDInfo?) -> [KeyHintBar.Readout] {
        var out: [KeyHintBar.Readout] = []
        if let w = walk {
            out.append(.init(id: "sceneView.walk.hud",
                             text: String(format: "Eye %.2f m%@  ·  %.1f m/s  ·  FOV %d° %@", Double(w.eyeMm) / 1000,
                                          w.crouching ? " (crouching)" : "", Double(w.speedTenthsMps) / 10, w.fovDeg,
                                          w.calibrated ? "calibrated" : "standard")))
        }
        if let hud = ui.hud { out.append(.init(id: "sceneView.hud", text: hud)) }
        return out
    }
}

/// First person: a small see-through dot in the middle of the view. A ring appears while E can work what is under it.
struct SceneCrosshair: View {
    let ui: SceneUIState

    var body: some View {
        if ui.viewMode == .firstPerson, let walk = ui.walk {
            ZStack {
                Circle().fill(.white.opacity(walk.aiming ? 0.95 : 0.55)).frame(width: 5, height: 5)
                    .background(Circle().fill(.black.opacity(0.35)).frame(width: 7, height: 7))
                Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5).frame(width: 18, height: 18)
                    .background(Circle().strokeBorder(.black.opacity(0.35), lineWidth: 3).frame(width: 19.5, height: 19.5))
                    .opacity(walk.aiming ? 1 : 0)
            }
            .animation(.easeOut(duration: 0.12), value: walk.aiming)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

extension SceneRenderer {
    /// Called every frame; `KeyHintModel` only changes when the result does.
    func publishKeyHints() {
        guard let ui else { return }
        let c = keyHintContext()
        ui.keyHints.publish(KeyHintState(hints: KeyHint.scene(c), held: heldHintKeys(modifiers: focusedModifiers)))
    }

    func keyHintContext() -> SceneHintContext {
        var c = SceneHintContext()
        switch camera.rig.mode {
        case .firstPerson: c.mode = .firstPerson
        case .free: c.mode = .free
        case .top: c.mode = .top
        case .orbit: c.mode = .orbit
        }
        c.tool = model.tool
        if c.mode != .firstPerson { c.selection = hintSelection.facts(model) }
        switch drag {
        case .furnitureMove: c.drag = .move
        case .gizmo(let g): c.drag = g.handle.axis != nil ? .move : .rotate
        case .camera, nil: break
        }
        c.spaceHand = spaceHeld
        c.measurePoints = measure.isEmpty ? 0 : measure.isPending ? 1 : 2
        c.pointerLocked = walk.pointerLocked
        c.collision = WalkSettingsStore.shared.settings.collision
        c.snapping = model.project.settings.snap.enabled
        if let v = arView, let w = v.window { c.focused = w.firstResponder === v }
        return c
    }

    func heldHintKeys(modifiers: NSEvent.ModifierFlags) -> Set<HintKey> {
        var held = Set(pressedKeys.compactMap { Self.hintKeys[$0] })
        if spaceHeld || fineHeld { held.insert(.space) }
        if doorKeyHeld { held.insert(.e) }
        if modifiers.contains(.shift) { held.insert(.shift) }
        if modifiers.contains(.option) { held.insert(.option) }
        if modifiers.contains(.command) { held.insert(.command) }
        return held
    }

    /// Modifier keys belong to the view with the keyboard focus only.
    private var focusedModifiers: NSEvent.ModifierFlags {
        guard let v = arView, let w = v.window, w.isKeyWindow, w.firstResponder === v else { return [] }
        return NSEvent.modifierFlags
    }

    /// The up and down arrows do the same as W and S, whose caps are the ones on screen.
    private static let hintKeys: [UInt16: HintKey] = [
        KeyCode.w: .w, KeyCode.up: .w, KeyCode.s: .s, KeyCode.down: .s, KeyCode.a: .a, KeyCode.d: .d,
        KeyCode.c: .c, KeyCode.q: .q, KeyCode.e: .e, KeyCode.left: .left, KeyCode.right: .right, KeyCode.space: .space,
    ]
}
