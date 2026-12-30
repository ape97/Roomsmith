import Foundation
import simd
import Testing
@testable import RoomsmithCore

@Suite struct WallOverlapTests {
    let level = UUID()

    private func wall(_ x0: MM, _ y0: MM, _ x1: MM, _ y1: MM, _ t: MM = 200, height: MM = 2600) -> Wall {
        Wall(levelId: level, start: P2(x0, y0), end: P2(x1, y1), thickness: t, height: height)
    }

    private func meshes(_ walls: [Wall], openings: [Opening] = [], cut: Bool = true) -> [MeshData] {
        let outlines = WallOutline.compute(walls, levelId: level)
        let by = Dictionary(grouping: openings, by: \.wallId)
        let covers = cut ? WallOverlap.covers(walls, outlines: outlines, openings: by, baseZ: 0) : [:]
        return walls.map { Meshes.wall($0, outline: outlines[$0.id]!, openings: by[$0.id] ?? [], baseZ: 0, cover: covers[$0.id] ?? WallCover()) }
    }

    /// How many front faces with this normal contain the point.
    private func layers(_ meshes: [MeshData], at p: SIMD3<Double>, normal n: SIMD3<Double>) -> Int {
        var count = 0
        for m in meshes {
            for t in stride(from: 0, to: m.indices.count, by: 3) {
                let i = m.indices[t..<(t + 3)].map(Int.init)
                let a = m.positions[i[0]], b = m.positions[i[1]], c = m.positions[i[2]]
                guard simd_dot(m.normals[i[0]], n) > 0.9999, abs(simd_dot(p - a, n)) < 0.4 else { continue }
                #expect(simd_dot(simd_cross(b - a, c - a), n) > 0)   // still wound towards the front
                if simd_dot(simd_cross(b - a, p - a), n) > 0, simd_dot(simd_cross(c - b, p - b), n) > 0, simd_dot(simd_cross(a - c, p - c), n) > 0 { count += 1 }
            }
        }
        return count
    }

    /// Two walls crossing at a corner without a shared end point: outer faces flush with the end caps, tops overlapping.
    private var corner: [Wall] { [wall(0, 100, 5000, 100), wall(100, 0, 100, 4000)] }

    @Test func overlappingCornerDrawsEverySpotOnce() {
        let up = SIMD3<Double>(0, 0, 1), west = SIMD3<Double>(-1, 0, 0), south = SIMD3<Double>(0, -1, 0)
        let before = meshes(corner, cut: false), after = meshes(corner)
        for (p, n) in [(SIMD3(53.0, 91, 2600), up), (SIMD3(0.0, 83, 1307), west), (SIMD3(67.0, 0, 1307), south)] {
            #expect(layers(before, at: p, normal: n) == 2)
            #expect(layers(after, at: p, normal: n) == 1)
        }
        // Away from the corner nothing is missing.
        for (p, n) in [(SIMD3(3001.0, 91, 2600), up), (SIMD3(93.0, 3001, 2600), up), (SIMD3(0.0, 3001, 1307), west), (SIMD3(3001.0, 0, 1307), south)] {
            #expect(layers(after, at: p, normal: n) == 1)
        }
    }

    @Test func teeCrossingAndDifferentHeights() {
        let up = SIMD3<Double>(0, 0, 1)
        let tee = meshes([wall(0, 0, 5000, 0), wall(2500, 100, 2500, 3000), wall(4000, -2000, 4000, 2000)])
        #expect(layers(tee, at: SIMD3(4013, 17, 2600), normal: up) == 1)
        #expect(layers(tee, at: SIMD3(4013, 1017, 2600), normal: up) == 1)
        #expect(layers(tee, at: SIMD3(4013, -1017, 2600), normal: up) == 1)
        #expect(layers(tee, at: SIMD3(2513, 1017, 2600), normal: up) == 1)
        let low = meshes([wall(0, 0, 5000, 0), wall(2500, -1000, 2500, 1000, height: 1000)])
        #expect(layers(low, at: SIMD3(2513, 17, 2600), normal: up) == 1)
        #expect(layers(low, at: SIMD3(2513, 517, 1000), normal: up) == 1)
    }

    @Test func identicalWallsAndThreeWallsAtOnePoint() {
        let up = SIMD3<Double>(0, 0, 1)
        let twice = meshes([wall(0, 0, 4000, 0), wall(0, 0, 4000, 0)])
        #expect(twice[1].isEmpty)
        #expect(!twice[0].isEmpty)
        let star = meshes([wall(0, 0, 4000, 0), wall(0, 0, 0, 4000), wall(0, 0, -4000, 0)])
        #expect(layers(star, at: SIMD3(-31, 57, 2600), normal: up) == 1)
        #expect(layers(star, at: SIMD3(31, 57, 2600), normal: up) == 1)
        #expect(layers(star, at: SIMD3(37, -53, 2600), normal: up) == 1)
    }

    @Test func wallBehindAnOpeningStaysVisible() {
        // The second wall lies in the first one's plane; the first has an opening there, so the second must keep its face in it.
        let a = wall(0, 0, 5000, 0), b = wall(1000, 0, 3000, 0)
        let window = Opening(wallId: a.id, kind: .window, offset: 2000, width: 1000, height: 1000, sill: 900)
        let north = SIMD3<Double>(0, 1, 0)
        let m = meshes([a, b], openings: [window])
        #expect(layers(m, at: SIMD3(2013, 100, 1407), normal: north) == 1)
        #expect(layers(m, at: SIMD3(1113, 100, 1407), normal: north) == 1)
    }

    @Test func mitredCornersAndSmallStepsAreLeftAlone() {
        let mitred = [wall(0, 0, 4000, 0), wall(4000, 0, 4000, 3000)]
        #expect(WallOverlap.covers(mitred, outlines: WallOutline.compute(mitred), openings: [:], baseZ: 0).isEmpty)
        // Tops one millimetre apart are a real step, not one plane.
        let step = [wall(0, 0, 4000, 0), wall(2000, -1000, 2000, 1000, height: 2599)]
        let m = meshes(step)
        #expect(layers([m[0]], at: SIMD3(2013, 17, 2600), normal: SIMD3(0, 0, 1)) == 1)
        #expect(layers([m[1]], at: SIMD3(2013, 17, 2599), normal: SIMD3(0, 0, 1)) == 1)
    }

    @Test func turnedCornerDrawsTheTopOnce() {
        // The same corner turned by about 30 degrees; end points are rounded to whole millimetres.
        func turn(_ p: P2) -> P2 {
            let x = Double(p.x), y = Double(p.y), c = cos(Double.pi / 6), s = sin(Double.pi / 6)
            return P2(MM((x * c - y * s).rounded()), MM((x * s + y * c).rounded()))
        }
        let walls = corner.map { Wall(levelId: level, start: turn($0.start), end: turn($0.end), thickness: $0.thickness, height: $0.height) }
        let q = turn(P2(103, 91))
        #expect(layers(meshes(walls, cut: false), at: SIMD3(Double(q.x) + 0.3, Double(q.y) + 0.2, 2600), normal: SIMD3(0, 0, 1)) == 2)
        #expect(layers(meshes(walls), at: SIMD3(Double(q.x) + 0.3, Double(q.y) + 0.2, 2600), normal: SIMD3(0, 0, 1)) == 1)
    }

    @Test func neighbourhoodHoldsOnlyTouchingWalls() {
        let walls = corner + [wall(0, 9000, 5000, 9000)]
        let ids = WallOverlap.neighbourhood(of: [walls[0].id], walls: walls, outlines: WallOutline.compute(walls))
        #expect(ids == [walls[0].id, walls[1].id])
    }
}
