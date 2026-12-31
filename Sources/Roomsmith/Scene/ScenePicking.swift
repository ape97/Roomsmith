import Foundation
import RoomsmithCore
import simd

/// Ray picking against the document (no RealityKit collision shapes, so nothing has to be kept in sync).
///
/// Furniture is tested per component against its unit box, walls against their oriented box (an opening that
/// shows a frame or glass is returned instead of the wall when the ray enters through it), rooms against the floor plane, skirting boards against their box.
@MainActor
final class PickIndex {
    struct Entry {
        var levelId: UUID
        var bounds: Bounds3
        /// World-to-unit-box matrices of the visible components.
        var inverses: [simd_double4x4]
    }

    private var entries: [UUID: Entry] = [:]

    func invalidate(_ id: UUID) { entries[id] = nil }
    func invalidateAll() { entries.removeAll(keepingCapacity: true) }

    func entry(for inst: FurnitureInstance, project: Project) -> Entry? {
        if let e = entries[inst.id] { return e }
        guard let def = project.definition(inst.definitionId) else { return nil }
        let elevation = project.level(inst.levelId)?.elevation ?? 0
        let comps = FurnitureResolver.resolve(inst, definition: def, levelElevation: elevation).filter(\.visible)
        var bounds: Bounds3?
        var inverses: [simd_double4x4] = []
        for c in comps {
            let m = c.worldMatrix
            guard abs(m.determinant) > 1e-12 else { continue }
            inverses.append(m.inverse)
            for ix in [-0.5, 0.5] { for iy in [-0.5, 0.5] { for iz in [-0.5, 0.5] {
                let q = m * SIMD4(ix, iy, iz, 1)
                let p = D3(q.x, q.y, q.z)
                if bounds == nil { bounds = .around(p) } else { bounds!.extend(p) }
            } } }
        }
        guard let b = bounds else { return nil }
        let e = Entry(levelId: inst.levelId, bounds: b, inverses: inverses)
        entries[inst.id] = e
        return e
    }

    // MARK: ray tests

    /// Ray against an axis-aligned box. Returns the entry distance (0 when starting inside).
    static func slab(_ o: D3, _ d: D3, lo: D3, hi: D3) -> Double? {
        WalkAim.rayBox(o, d, lo: lo, hi: hi)
    }

    struct Hit { var id: UUID; var t: Double; var levelId: UUID }

    /// Nearest object under the ray. `levelShown` filters hidden levels, `instanceShown` hidden pieces (lamps while off).
    /// With `poses` (walk mode) an open door or window is hit where its leaf stands; the ray passes through the free
    /// opening, and `doorway` reports it.
    func pick(origin: D3, dir: D3, project: Project, levelShown: (UUID) -> Bool,
              instanceShown: (FurnitureInstance) -> Bool = { _ in true }, includeFloors: Bool = true,
              poses: OpeningMotion? = nil, doorway: (Hit) -> Void = { _ in }) -> Hit? {
        var best: Hit?
        func offer(_ id: UUID, _ t: Double, _ level: UUID) {
            if best == nil || t < best!.t { best = Hit(id: id, t: t, levelId: level) }
        }

        for inst in project.instances where inst.visible && levelShown(inst.levelId) && instanceShown(inst) {
            guard let e = entry(for: inst, project: project) else { continue }
            guard Self.slab(origin, dir, lo: e.bounds.lo, hi: e.bounds.hi) != nil else { continue }
            for inv in e.inverses {
                let o4 = inv * SIMD4(origin.x, origin.y, origin.z, 1)
                let d4 = inv * SIMD4(dir.x, dir.y, dir.z, 0)
                if let t = Self.slab(D3(o4.x, o4.y, o4.z), D3(d4.x, d4.y, d4.z), lo: D3(repeating: -0.5), hi: D3(repeating: 0.5)) {
                    offer(inst.id, t, inst.levelId)
                }
            }
        }

        var openingsByWall: [UUID: [Opening]] = [:]
        for o in project.openings { openingsByWall[o.wallId, default: []].append(o) }
        for w in project.walls where levelShown(w.levelId) {
            guard let level = project.level(w.levelId) else { continue }
            let ax = Geo.axis(w.start, w.end)
            guard ax.length > 0 else { continue }
            let elev = Double(level.elevation)
            if let poses, !poses.isEmpty {
                for o in openingsByWall[w.id] ?? [] where poses.entries[o.id] != nil {
                    let pose = poses.pose(o.id)
                    if let t = WalkAim.leafDistance(origin: origin, dir: dir, opening: o, wall: w, baseZ: level.elevation,
                                                    mode: pose.mode, progress: pose.progress) { offer(o.id, t, w.levelId) }
                }
            }
            let rel = D3(origin.x - Double(w.start.x), origin.y - Double(w.start.y), origin.z - elev)
            let lo = D3(rel.x * ax.dir.x + rel.y * ax.dir.y, rel.x * ax.normal.x + rel.y * ax.normal.y, rel.z)
            let ld = D3(dir.x * ax.dir.x + dir.y * ax.dir.y, dir.x * ax.normal.x + dir.y * ax.normal.y, dir.z)
            let half = max(Double(w.thickness) / 2, 1)
            guard let t = Self.slab(lo, ld, lo: D3(0, -half, 0), hi: D3(ax.length, half, Double(w.height))) else { continue }
            let p = lo + ld * t
            var passes = false
            for o in openingsByWall[w.id] ?? [] {
                let s0 = Double(o.offset) - Double(o.width) / 2, s1 = Double(o.offset) + Double(o.width) / 2
                let z0 = Double(o.sill), z1 = Double(o.sill + o.height)
                guard p.x >= s0, p.x <= s1, p.z >= z0, p.z <= z1 else { continue }
                passes = true
                if o.kind == .opening { continue }
                if poses?.entries[o.id] != nil {
                    // t = 0: the eye stands in the opening, which is then not aimed at, whatever the direction.
                    if t > 0 { doorway(Hit(id: o.id, t: t, levelId: w.levelId)) }
                } else { offer(o.id, t, w.levelId) }
            }
            if !passes { offer(w.id, t, w.levelId) }
        }

        for s in project.skirtings where levelShown(s.levelId) {
            guard let level = project.level(s.levelId) else { continue }
            let ax = Geo.axis(s.start, s.end)
            guard ax.length > 0 else { continue }
            let rel = D3(origin.x - Double(s.start.x), origin.y - Double(s.start.y), origin.z - Double(level.elevation))
            let lo = D3(rel.x * ax.dir.x + rel.y * ax.dir.y, rel.x * ax.normal.x + rel.y * ax.normal.y, rel.z)
            let ld = D3(dir.x * ax.dir.x + dir.y * ax.dir.y, dir.x * ax.normal.x + dir.y * ax.normal.y, dir.z)
            if let t = Self.slab(lo, ld, lo: D3(0, 0, 0), hi: D3(ax.length, Double(s.depth), Double(s.height))) {
                offer(s.id, t, s.levelId)
            }
        }

        if includeFloors, abs(dir.z) > 1e-9 {
            for r in project.rooms where r.showFloor && levelShown(r.levelId) && r.points.count >= 3 {
                let elev = Double(project.level(r.levelId)?.elevation ?? 0)
                let t = (elev - origin.z) / dir.z
                guard t > 0 else { continue }
                if let b = best, b.t <= t { continue }
                let x = origin.x + dir.x * t, y = origin.y + dir.y * t
                if Self.contains(r.points, x, y) { offer(r.id, t, r.levelId) }
            }
        }
        return best
    }

    /// Pieces whose closed body (nominal size, without swung doors) the ray enters from outside before `hit`, with the hit
    /// point inside that body or just behind it: the hit is their inside, their contents or the wall seen through an open
    /// back. `t` is the entry into the body. Used in walk mode, so an open cabinet is aimed at by looking into it.
    func bodies(around hit: Hit, origin: D3, dir: D3, project: Project) -> [Hit] {
        let behind = 50.0
        let o = SIMD4(origin.x, origin.y, origin.z, 1), d = SIMD4(dir.x, dir.y, dir.z, 0)
        return project.instances.compactMap { inst in
            guard inst.visible, inst.levelId == hit.levelId, let def = project.definition(inst.definitionId) else { return nil }
            let m = FurnitureResolver.instanceMatrix(inst, definition: def, levelElevation: project.level(inst.levelId)?.elevation ?? 0)
            guard abs(m.determinant) > 1e-12 else { return nil }
            let inv = m.inverse, lo4 = inv * o, ld4 = inv * d
            let lo = D3(lo4.x, lo4.y, lo4.z), ld = D3(ld4.x, ld4.y, ld4.z)
            let half = D3(Double(def.size.width) / 2, Double(def.size.depth) / 2, 0), top = D3(half.x, half.y, Double(def.size.height))
            guard let t = Self.slab(lo, ld, lo: -half, hi: top), t > 0, t <= hit.t else { return nil }
            let p = lo + ld * hit.t
            guard abs(p.x) <= half.x + behind, abs(p.y) <= half.y + behind, p.z >= -behind, p.z <= top.z + behind else { return nil }
            return Hit(id: inst.id, t: t, levelId: inst.levelId)
        }
    }

    static func contains(_ pts: [P2], _ x: Double, _ y: Double) -> Bool {
        var inside = false
        var j = pts.count - 1
        for i in 0..<pts.count {
            let a = pts[i], b = pts[j]
            let ay = Double(a.y), by = Double(b.y)
            if (ay > y) != (by > y) {
                let xi = (Double(b.x) - Double(a.x)) * (y - ay) / (by - ay) + Double(a.x)
                if x < xi { inside.toggle() }
            }
            j = i
        }
        return inside
    }
}
