import Foundation
import simd

/// Walk mode: what the crosshair can work. Ray tests against the moving parts of an opening in the pose they are shown in.
public enum WalkAim {
    /// How far from the eye a door, window or furniture piece can be worked, along the line of sight (mm).
    public static let reachMm = 2200.0

    /// Progress of the leaf as drawn for the linear `progress` of `OpeningMotion` (smooth start and stop).
    public static func eased(_ progress: Double) -> Double { progress * progress * (3 - 2 * progress) }

    /// Distance along the unit vector `dir` to the nearest leaf or sash of `opening` in the given pose; nil when it is missed.
    public static func leafDistance(origin: SIMD3<Double>, dir: SIMD3<Double>, opening: Opening, wall: Wall, baseZ: MM,
                                    mode: OpeningMode, progress: Double) -> Double? {
        let e = eased(progress)
        if let pl = Meshes.doorLeafPlacement(opening, wall: wall, baseZ: baseZ) {
            let yaw = pl.closedYawDeg + (pl.openYawDeg - pl.closedYawDeg) * e
            let mesh = Meshes.doorLeaf(opening, wall: wall, baseZ: baseZ)
            let leaf = distance(origin, dir, mesh: mesh, pivot: pl.hinge + pl.slide * e, rotation: rz(yaw))
            guard opening.slides else { return leaf }
            // The other panel of a sliding door stands where the moving one ends up.
            return [leaf, distance(origin, dir, mesh: mesh, pivot: pl.hinge + pl.slide, rotation: rz(yaw))].compactMap(\.self).min()
        }
        return Meshes.windowSashes(opening, wall: wall, baseZ: baseZ).compactMap { s -> Double? in
            let p = s.placement
            let turn = mode == .turn ? e : 0, tilt = mode == .tilt && p.hasHandle ? e : 0
            let r = rz(p.closedYawDeg + turn * p.turnOpenDeg)
                * simd_quatd(angle: tilt * p.tiltOpenDeg * .pi / 180, axis: SIMD3(1, 0, 0))
            return distance(origin, dir, mesh: s.mesh, pivot: p.pivot, rotation: r)
        }.min()
    }

    private static func rz(_ deg: Double) -> simd_quatd { simd_quatd(angle: deg * .pi / 180, axis: SIMD3(0, 0, 1)) }

    private static func distance(_ origin: SIMD3<Double>, _ dir: SIMD3<Double>, mesh: MeshData, pivot: SIMD3<Double>,
                                 rotation: simd_quatd) -> Double? {
        guard var lo = mesh.positions.first else { return nil }
        var hi = lo
        for p in mesh.positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let back = rotation.inverse
        return rayBox(back.act(origin - pivot), back.act(dir), lo: lo, hi: hi)
    }

    /// Ray against an axis-aligned box. Returns the entry distance (0 when starting inside).
    public static func rayBox(_ o: SIMD3<Double>, _ d: SIMD3<Double>, lo: SIMD3<Double>, hi: SIMD3<Double>) -> Double? {
        var tmin = -Double.infinity, tmax = Double.infinity
        for a in 0..<3 {
            if abs(d[a]) < 1e-12 {
                if o[a] < lo[a] || o[a] > hi[a] { return nil }
            } else {
                var t1 = (lo[a] - o[a]) / d[a], t2 = (hi[a] - o[a]) / d[a]
                if t1 > t2 { swap(&t1, &t2) }
                tmin = max(tmin, t1); tmax = min(tmax, t2)
                if tmin > tmax { return nil }
            }
        }
        guard tmax >= 0 else { return nil }
        return max(tmin, 0)
    }
}
