import Foundation
import simd

/// Skirting boards along the outline of a room.
public extension Project {
    /// Pieces shorter than this are not worth a board.
    private static var shortestSkirting: Double { 20 }

    /// Adds boards along the inner side of a room outline (outlines drawn on the wall axes count from the wall face), leaving doors, floor-length plain openings and balcony doors
    /// free. At inner corners the second board starts behind the first; at outer corners the first one reaches past the
    /// corner to close it (exact for right angles). Fails when a board would overlap one that already exists.
    @discardableResult
    mutating func addSkirtings(room roomId: UUID, depth: MM = 20, height: MM = 50, materialId: UUID? = nil) throws -> [UUID] {
        guard let room = room(roomId) else { throw CommandError.notFound("Room", roomId) }
        try ensureLevel(room.levelId)
        try ensureBuildingUnlocked()
        guard Self.skirtingDepthRange.contains(depth) else { throw CommandError.range("Skirting depth must be 1 to 200 mm") }

        // Counter-clockwise, so the room is on the left of every edge.
        let outline = Geo.twiceSignedArea(room.points) < 0 ? Array(room.points.reversed()) : room.points
        let pts = movedToWallFaces(outline, levelId: room.levelId)
        let n = pts.count
        let free = (0..<n).map { skirtingPieces(from: pts[$0], to: pts[($0 + 1) % n], levelId: room.levelId) }
        let lengths = (0..<n).map { Geo.distance(pts[$0], pts[($0 + 1) % n]) }
        func reachesStart(_ i: Int) -> Bool { free[i].first.map { $0.0 <= 0.5 && $0.1 >= Self.shortestSkirting } ?? false }
        func reachesEnd(_ i: Int) -> Bool {
            free[i].last.map { $0.1 >= lengths[i] - 0.5 && $0.1 - $0.0 >= Self.shortestSkirting } ?? false
        }
        /// Signed turn at the start of edge `i`: positive at an inner corner, negative at an outer one.
        func turn(_ i: Int) -> Double {
            let a = Geo.axis(pts[(i + n - 1) % n], pts[i]).dir, b = Geo.axis(pts[i], pts[(i + 1) % n]).dir
            return atan2(a.x * b.y - a.y * b.x, simd_dot(a, b))
        }

        var boards: [Skirting] = []
        for i in 0..<n {
            let next = (i + 1) % n, prev = (i + n - 1) % n
            var setback = 0.0, extension_ = 0.0
            let inTurn = turn(i), outTurn = turn(next)
            if inTurn > 0, reachesEnd(prev) { setback = Double(depth) * tan(inTurn / 2) }
            if outTurn < 0, reachesStart(next) { extension_ = Double(depth) * min(1, tan(-outTurn / 2)) }
            let axis = Geo.axis(pts[i], pts[next])
            for piece in free[i] {
                var s0 = piece.0, s1 = piece.1
                if s0 <= 0.5 { s0 = max(s0, setback) }
                if s1 >= lengths[i] - 0.5 { s1 += extension_ }
                guard s1 - s0 >= Self.shortestSkirting else { continue }
                let start = P2(rounding: pts[i].v + axis.dir * s0), end = P2(rounding: pts[i].v + axis.dir * s1)
                boards.append(Skirting(levelId: room.levelId, start: start, end: end, depth: depth, height: height, materialId: materialId))
            }
        }

        let existing = skirtings.filter { $0.levelId == room.levelId }
        for board in boards {
            if let other = existing.first(where: { Self.overlap(board.polygon, $0.polygon) }) {
                throw CommandError.invalid("This room already has skirting boards there; delete them first", ids: [other.id])
            }
        }
        skirtings += boards
        return boards.map(\.id)
    }

    /// A counter-clockwise outline whose edges inside a wall (drawn from wall end to wall end) are moved to the face of
    /// that wall on the room side. Edges on a face or away from walls stay. Walls of different thickness in one line
    /// give a step; behind a doubled wall the edge ends up in front of the inner one.
    private func movedToWallFaces(_ outline: [P2], levelId: UUID) -> [P2] {
        var pts = outline
        for _ in 0..<4 {
            guard let moved = movedOnce(pts, levelId: levelId) else { break }
            pts = moved
        }
        return pts
    }

    /// One pass of `movedToWallFaces`; nil when no edge lies inside a wall.
    private func movedOnce(_ outline: [P2], levelId: UUID) -> [P2]? {
        /// Walls the edge a → b runs in or along: their stretch along the edge and the distance to the room-side face.
        func covers(_ a: P2, _ b: P2) -> [(from: Double, to: Double, shift: Double)] {
            let edge = Geo.axis(a, b)
            return walls.compactMap { w in
                let axis = Geo.axis(w.start, w.end)
                guard w.levelId == levelId, axis.length > 0,
                      abs(edge.dir.x * axis.dir.y - edge.dir.y * axis.dir.x) < 0.01 else { return nil }
                let t0: Double = simd_dot(w.start.v - a.v, edge.dir), t1: Double = simd_dot(w.end.v - a.v, edge.dir)
                let from = max(min(t0, t1), 0), to = min(max(t0, t1), edge.length)
                let mid: V2 = a.v + edge.dir * ((from + to) / 2)
                let onAxis: V2 = w.start.v + axis.dir * simd_dot(mid - w.start.v, axis.dir)
                let toFace: Double = simd_dot(onAxis - mid, edge.normal) + Double(w.thickness) / 2
                guard to - from > 1, toFace >= -1, toFace <= Double(w.thickness) + 1 else { return nil }
                return (from, to, toFace > 1 ? toFace : 0) // up to 1 mm: already on the face
            }
        }
        let thickest = walls.filter { $0.levelId == levelId }.map { Double($0.thickness) }.max() ?? 0
        // Edges cut where the thickness changes, each with its shift.
        var edges: [(a: V2, b: V2, dir: V2, normal: V2, shift: Double)] = []
        for i in outline.indices {
            let a = outline[i], b = outline[(i + 1) % outline.count]
            let axis = Geo.axis(a, b), inside = covers(a, b)
            guard axis.length > 0 else { continue }
            var stops: [Double] = [0, axis.length]
            for c in inside { stops += [c.from, c.to] }
            stops.sort()
            var pieces: [(from: Double, to: Double, shift: Double, bare: Bool)] = []
            for (t0, t1) in zip(stops, stops.dropFirst()) where t1 - t0 > 1 {
                let mid = (t0 + t1) / 2
                let shift = inside.filter { $0.from <= mid && mid <= $0.to }.map(\.shift).max()
                pieces.append((t0, t1, shift ?? 0, shift == nil))
            }
            // A wall that ends at the face of the next one leaves a short rest at the corner: it goes with its neighbour.
            let covered = pieces
            for k in covered.indices where covered[k].bare && covered[k].to - covered[k].from <= thickest {
                pieces[k].shift = max(k > 0 ? covered[k - 1].shift : 0, k + 1 < covered.count ? covered[k + 1].shift : 0)
            }
            var last: Double?
            for c in pieces {
                if let last, abs(last - c.shift) < 0.5 { edges[edges.count - 1].b = a.v + axis.dir * c.to; continue }
                edges.append((a.v + axis.dir * c.from, a.v + axis.dir * c.to, axis.dir, axis.normal, c.shift))
                last = c.shift
            }
        }
        guard edges.contains(where: { $0.shift > 0 }) else { return nil }
        var out: [P2] = []
        func add(_ v: V2) { let q = P2(rounding: v); if out.last != q { out.append(q) } }
        for i in edges.indices {
            let e = edges[(i + edges.count - 1) % edges.count], f = edges[i]
            let cross = e.dir.x * f.dir.y - e.dir.y * f.dir.x
            let p0 = e.b + e.normal * e.shift, p1 = f.a + f.normal * f.shift
            if abs(cross) > 0.01 {
                let d = p1 - p0
                add(p0 + e.dir * ((d.x * f.dir.y - d.y * f.dir.x) / cross))
            } else {
                add(p0); add(p1) // straight on: the same point, or a step between two thicknesses
            }
        }
        if out.count > 1, out.first == out.last { out.removeLast() }
        return out.count >= 3 ? out : nil
    }

    /// Stretches (mm from `a`) of the room edge a → b that no door or floor-length passage interrupts.
    private func skirtingPieces(from a: P2, to b: P2, levelId: UUID) -> [(Double, Double)] {
        let edge = Geo.axis(a, b)
        var cuts: [(Double, Double)] = []
        for w in walls where w.levelId == levelId {
            let axis = Geo.axis(w.start, w.end)
            // Only walls the edge runs along: parallel, and the edge lies on the wall or its face.
            guard axis.length > 0, abs(edge.dir.x * axis.dir.y - edge.dir.y * axis.dir.x) < 0.01 else { continue }
            let mid = (a.v + b.v) / 2
            guard abs(simd_dot(mid - w.start.v, axis.normal)) <= Double(w.thickness) / 2 + 20 else { continue }
            for o in openings where o.wallId == w.id {
                let toFloor = o.sill == 0 && (o.kind == .opening || o.style == .balconyDoor || o.style == .balconyDoor2)
                guard o.kind == .door || toFloor else { continue }
                let ends = [-0.5, 0.5].map { side -> Double in
                    simd_dot(w.start.v + axis.dir * (Double(o.offset) + side * Double(o.width)) - a.v, edge.dir)
                }
                cuts.append((ends.min()!, ends.max()!))
            }
        }
        var pieces: [(Double, Double)] = []
        var from = 0.0
        for cut in cuts.sorted(by: { $0.0 < $1.0 }) {
            if cut.1 <= from || cut.0 >= edge.length { continue }
            if cut.0 > from + 1e-6 { pieces.append((from, cut.0)) }
            from = cut.1
        }
        if edge.length > from + 1e-6 { pieces.append((from, edge.length)) }
        return pieces
    }

    /// True if two convex footprints share more than a sliver (1 mm) in every direction.
    private static func overlap(_ a: [V2], _ b: [V2]) -> Bool {
        for poly in [a, b] {
            for i in poly.indices {
                let edge = poly[(i + 1) % poly.count] - poly[i]
                guard simd_length(edge) > 1e-9 else { continue }
                let axis = simd_normalize(V2(-edge.y, edge.x))
                let pa = a.map { simd_dot($0, axis) }, pb = b.map { simd_dot($0, axis) }
                if min(pa.max()!, pb.max()!) - max(pa.min()!, pb.min()!) <= 1 { return false }
            }
        }
        return true
    }
}
