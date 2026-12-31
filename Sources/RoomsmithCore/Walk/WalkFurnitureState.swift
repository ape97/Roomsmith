import Foundation
import simd

/// Walk mode: which furniture piece with several states the walker works with E, and which state comes next.
/// Pure logic; the app applies the result through the command engine (`activateState`).
public enum WalkFurnitureState {
    /// Whether E can switch this piece: shown, at least two states, and not locked (also by group or level), because
    /// switching a state is an edit and would be refused. States that only move parts an option hides (a cabinet
    /// configured without doors) do not count: nothing would be seen.
    public static func canSwitch(_ id: UUID, in project: Project) -> Bool {
        guard let inst = project.instance(id), inst.visible, !project.isLocked(id),
              let def = project.definition(inst.definitionId) else { return false }
        guard def.states.count >= 2 else { return false }
        let moved = def.states.reduce(into: Set<UUID>()) { $0.formUnion($1.poses.keys) }
        return moved.isEmpty || !moved.isSubset(of: FurnitureResolver.optionOutcome(of: inst, definition: def).hidden)
    }

    /// The state after the current one, in definition order, wrapping around. A piece in the base pose (or in a state
    /// that no longer exists) goes to the first state. Nil when the design has fewer than two states.
    public static func nextStateId(for inst: FurnitureInstance, definition def: FurnitureDefinition) -> UUID? {
        guard def.states.count >= 2 else { return nil }
        guard let cur = inst.stateId, let i = def.states.firstIndex(where: { $0.id == cur }) else { return def.states[0].id }
        return def.states[(i + 1) % def.states.count].id
    }
}
