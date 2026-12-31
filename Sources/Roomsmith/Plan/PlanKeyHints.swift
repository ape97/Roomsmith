import AppKit
import RoomsmithCore
import SwiftUI

/// Key-hint bar of the plan. Clear of the scale bar at the bottom left: beside it in a wide pane, above it otherwise.
struct PlanKeyHints: View {
    let model: KeyHintModel
    /// The scale bar starts 16 pt from the left and is at most about 175 pt long.
    private static let scaleBarReach: CGFloat = 205
    private static let scaleBarHeight: CGFloat = 48

    var body: some View {
        GeometryReader { g in
            // Decided by the pane, not by the hints, so the bar does not jump while a tool runs.
            let beside = g.size.width >= 900
            KeyHintBar(state: model.state, readouts: model.state.message.map { [.init(id: "planView.message", text: $0)] } ?? [])
                .padding(.horizontal, beside ? Self.scaleBarReach : 12)
                .padding(.bottom, beside ? 12 : Self.scaleBarHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}

extension PlanNSView {
    /// Called from `draw`: every change of the plan's state redraws. Published after the display pass, because a
    /// SwiftUI update from inside it would lay out the window again.
    func scheduleKeyHints() {
        guard !keyHintsScheduled, keyHintState() != keyHints.state else { return }
        keyHintsScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            keyHintsScheduled = false
            keyHints.publish(keyHintState())
        }
    }

    func keyHintState() -> KeyHintState {
        var held: Set<HintKey> = []
        if spaceDown { held.insert(.space) }
        if heldModifiers.contains(.shift) { held.insert(.shift) }
        if heldModifiers.contains(.option) { held.insert(.option) }
        if heldModifiers.contains(.command) { held.insert(.command) }
        return KeyHintState(hints: KeyHint.plan(keyHintContext()), held: held, message: keyHintMessage())
    }

    func keyHintContext() -> PlanHintContext {
        var c = PlanHintContext()
        c.tool = model.tool
        c.selection = hintSelection.facts(model)
        if moveDrag?.started == true {
            c.drag = .move
        } else if let h = handleDrag, h.started {
            if case .rotate = h.handle { c.drag = .rotate } else { c.drag = .handle }
        } else if let m = marquee, hypot(m.current.x - m.start.x, m.current.y - m.start.y) > 3 {
            c.drag = .marquee
        }
        c.spaceHeld = spaceDown
        c.focused = window.map { $0.firstResponder === self } ?? true
        c.points = switch model.tool {
        case .wall: wallPoints.count
        case .room: roomPoints.count
        case .dimension: [dimA, dimB].compactMap { $0 }.count
        case .measure: [measureA, measureB].compactMap { $0 }.count
        case .calibrate: [calA, calB].compactMap { $0 }.count
        default: 0
        }
        c.typing = !wallInput.isEmpty
        c.snapping = project.settings.snap.enabled
        c.hasCalibrationImage = model.tool != .calibrate || calibrationTarget() != nil
        c.shift = heldModifiers.contains(.shift)
        c.command = heldModifiers.contains(.command)
        c.unit = project.settings.displayUnit
        return c
    }

    private func keyHintMessage() -> String? {
        if !wallInput.isEmpty { return "Length: \(wallInput)  (\(project.settings.displayUnit.bareNumberHint))" }
        if let hint { return hint }
        if model.tool == .calibrate, calibrationTarget() == nil { return "Select a background image of this level first" }
        return nil
    }
}
