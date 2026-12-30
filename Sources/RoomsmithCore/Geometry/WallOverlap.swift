import Foundation
import simd

/// One flat face of a wall body before anything is cut away. World mm.
struct WallFace {
    var points: [V3]
    var normal: V3
    var role: MeshRole
    var uAxis: V3
    var vAxis: V3
    /// Sides and tops carry the wall's look, so they win over end caps and opening reveals in the same plane.
    var rank: Int {
        switch role {
        case .wallLeft, .wallRight, .wallTop: 0
        default: 1
        }
    }
}

/// Parts of a wall's faces that another wall already draws in the same plane.
public struct WallCover: Sendable, Equatable {
    /// Index of the wall's face → polygons (world mm) to leave out of it.
    var patches: [Int: [[SIMD3<Double>]]] = [:]
    public init() {}
    public var isEmpty: Bool { patches.isEmpty }
}

/// Walls that run into each other without a shared end point are drawn as overlapping bodies. Where two of them have a face in
/// the same plane looking the same way (tops, an end cap in the outer face of the other wall) both would be drawn at the same
/// depth and flicker when the camera moves. Here every such spot gets exactly one owner; the other wall leaves it out of its mesh.
/// Only meshes change: stored walls, outlines, measurements and collisions stay as they are.
public enum WallOverlap {
    /// Faces closer than this count as one plane. Stored lengths are whole millimetres, so real steps (1 mm and more) stay.
    static let planeToleranceMm = 0.5
    /// Smaller overlaps are rounding noise.
    static let minAreaMm2 = 1.0

    /// For each wall of a level (or only the ones in `only`) the parts its neighbours draw. Walls without such parts are absent.
    /// Owner of a spot: side or top before end cap or reveal, then the earlier wall in `walls`; so the result is deterministic.
    public static func covers(_ walls: [Wall], outlines: [UUID: WallOutline], openings: [UUID: [Opening]], baseZ: MM,
                              only: Set<UUID>? = nil) -> [UUID: WallCover] {
        let boxes = walls.map { outlines[$0.id].map(box) }
        var cache: [Int: [WallFace]] = [:]
        func faces(_ i: Int) -> [WallFace] {
            if let f = cache[i] { return f }
            let w = walls[i]
            let f = outlines[w.id].map { Meshes.wallFaces(w, outline: $0, openings: openings[w.id] ?? [], baseZ: baseZ) } ?? []
            cache[i] = f
            return f
        }
        var result: [UUID: WallCover] = [:]
        for i in walls.indices where only?.contains(walls[i].id) ?? true {
            guard let mine = boxes[i] else { continue }
            var cover = WallCover()
            for j in walls.indices where j != i {
                guard let other = boxes[j], touches(mine, other), walls[i].levelId == walls[j].levelId else { continue }
                for (k, f) in faces(i).enumerated() {
                    for g in faces(j) where (g.rank, j) < (f.rank, i) && samePlane(f, g) { cover.patches[k, default: []].append(g.points) }
                }
            }
            if !cover.isEmpty { result[walls[i].id] = cover }
        }
        return result
    }

    /// Ids of the walls whose outlines touch or overlap one of `ids` (including `ids`): a change to those can change their cover.
    public static func neighbourhood(of ids: Set<UUID>, walls: [Wall], outlines: [UUID: WallOutline]) -> Set<UUID> {
        let centre = ids.compactMap { outlines[$0].map(box) }
        return ids.union(walls.lazy.filter { w in
            guard let b = outlines[w.id].map(box) else { return false }
            return centre.contains { touches($0, b) }
        }.map(\.id))
    }

    // MARK: faces

    private static func samePlane(_ f: WallFace, _ g: WallFace) -> Bool {
        guard simd_dot(f.normal, g.normal) > 0.99999 else { return false }
        let basis = Basis(f)
        guard let a = basis.convex(f.points), let b = basis.convex(g.points) else { return false }
        let common = clip(a, by: b)
        guard area(common) > minAreaMm2 else { return false }
        // Distance between the planes inside the common part (the planes may be very slightly turned against each other).
        return common.allSatisfy { abs(simd_dot(basis.lift($0) - g.points[0], g.normal)) < planeToleranceMm }
    }

    /// `face` without the parts inside `patches`, as convex polygons in the plane of the face.
    static func cut(_ face: WallFace, _ patches: [[V3]]) -> [[V3]] {
        let basis = Basis(face)
        guard let start = basis.convex(face.points) else { return [face.points] }
        var rest = [start]
        for patch in patches {
            guard let hole = basis.convex(patch) else { continue }
            rest = rest.flatMap { subtract($0, hole) }
        }
        return rest.map { $0.map(basis.lift) }
    }

    /// 2D coordinates in the plane of a face.
    private struct Basis {
        var origin: V3, u: V3, v: V3
        init(_ f: WallFace) {
            origin = f.points[0]
            u = simd_normalize(simd_cross(abs(f.normal.z) < 0.9 ? V3(0, 0, 1) : V3(1, 0, 0), f.normal))
            v = simd_cross(f.normal, u)
        }
        func lift(_ p: V2) -> V3 { origin + u * p.x + v * p.y }

        /// Counter-clockwise polygon without repeated points; nil when it is not convex or has no area.
        func convex(_ points: [V3]) -> [V2]? {
            var q: [V2] = []
            for p in points {
                let c = V2(simd_dot(p - origin, u), simd_dot(p - origin, v))
                if let l = q.last, simd_length(c - l) < 1e-6 { continue }
                q.append(c)
            }
            while q.count > 1, simd_length(q[0] - q[q.count - 1]) < 1e-6 { q.removeLast() }
            guard q.count >= 3 else { return nil }
            let a = signedArea(q)
            guard abs(a) > 1e-6 else { return nil }
            if a < 0 { q.reverse() }
            for i in q.indices {
                let e = q[(i + 1) % q.count] - q[i], f = q[(i + 2) % q.count] - q[(i + 1) % q.count]
                if e.x * f.y - e.y * f.x < -1e-6 * simd_length(e) * simd_length(f) { return nil }
            }
            return q
        }
    }

    // MARK: convex polygons (counter-clockwise)

    private static func signedArea(_ q: [V2]) -> Double {
        var s = 0.0
        for i in q.indices { let a = q[i], b = q[(i + 1) % q.count]; s += a.x * b.y - b.x * a.y }
        return s / 2
    }

    private static func area(_ q: [V2]) -> Double { q.count < 3 ? 0 : abs(signedArea(q)) }

    /// Splits by the line a → b into the part on its left (inside) and on its right (outside).
    private static func split(_ q: [V2], _ a: V2, _ b: V2) -> (inside: [V2], outside: [V2]) {
        let e = simd_normalize(b - a)
        let d = q.map { e.x * ($0.y - a.y) - e.y * ($0.x - a.x) }
        var inside: [V2] = [], outside: [V2] = []
        for i in q.indices {
            let j = (i + 1) % q.count
            if d[i] >= -1e-6 { inside.append(q[i]) }
            if d[i] <= 1e-6 { outside.append(q[i]) }
            if (d[i] > 1e-6 && d[j] < -1e-6) || (d[i] < -1e-6 && d[j] > 1e-6) {
                let m = q[i] + (q[j] - q[i]) * (d[i] / (d[i] - d[j]))
                inside.append(m); outside.append(m)
            }
        }
        return (inside, outside)
    }

    private static func clip(_ q: [V2], by c: [V2]) -> [V2] {
        var r = q
        for i in c.indices where r.count >= 3 { r = split(r, c[i], c[(i + 1) % c.count]).inside }
        return r.count >= 3 ? r : []
    }

    private static func subtract(_ q: [V2], _ hole: [V2]) -> [[V2]] {
        guard area(clip(q, by: hole)) > minAreaMm2 else { return [q] }   // nothing in common: do not split for nothing
        var rest = q
        var out: [[V2]] = []
        for i in hole.indices {
            let s = split(rest, hole[i], hole[(i + 1) % hole.count])
            if area(s.outside) > 1e-3 { out.append(s.outside) }
            rest = s.inside
            if rest.count < 3 { break }
        }
        return out
    }

    // MARK: boxes

    private typealias Box = (lo: V2, hi: V2)

    private static func box(_ o: WallOutline) -> Box {
        let q = o.polygon
        return (q.dropFirst().reduce(q[0], simd_min), q.dropFirst().reduce(q[0], simd_max))
    }

    private static func touches(_ a: Box, _ b: Box) -> Bool {
        a.lo.x <= b.hi.x + 1 && b.lo.x <= a.hi.x + 1 && a.lo.y <= b.hi.y + 1 && b.lo.y <= a.hi.y + 1
    }
}
