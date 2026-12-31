import CoreGraphics
import Foundation
import RoomsmithCore
import simd
import Testing
@testable import Roomsmith

/// A sliding door in the 3D view: E slides its panel aside, the way is free, and nothing turns red. No window needed.
@MainActor
@Suite struct SlidingDoorAppTests {
    private func room(flipped: Bool = false, elevation: MM = 0) throws -> (AppModel, UUID) {
        let model = AppModel()
        var id = UUID()
        model.perform("Door") { p in
            let i = try #require(p.levels.firstIndex { $0.id == model.activeLevelId })
            p.levels[i].elevation = elevation
            let wall = try p.addWall(levelId: model.activeLevelId, start: P2(0, 0), end: P2(4000, 0), thickness: 100, height: 2600)
            id = try p.addOpening(wallId: wall, kind: .door, offset: 2000, width: 900, height: 2100, sill: 0, style: .sliding)
            try p.updateOpening(id, flipped: flipped)
        }
        try #require(model.project.opening(id)?.slides == true)
        return (model, id)
    }

    private func look(_ scene: SceneRenderer, from eye: D3, to point: D3) {
        var rig = scene.camera.rig
        rig.mode = .firstPerson
        rig.target = eye
        let d = simd_normalize(point - eye)
        rig.pitch = asin(d.z) * 180 / .pi
        rig.yaw = stride(from: 0.0, to: 360, by: 0.25).max { l, r in
            var a = rig, b = rig
            a.yaw = l; b.yaw = r
            return simd_dot(a.forward, d) < simd_dot(b.forward, d)
        } ?? 0
        scene.camera.set(rig)
    }

    @Test func eSlidesThePanelAsideAndBack() throws {
        for flipped in [false, true] {
            for elevation: MM in [0, 2800] {
                let (model, id) = try room(flipped: flipped, elevation: elevation)
                let scene = SceneRenderer(model: model, interactive: true)
                scene.start()
                defer { scene.teardown() }
                let z = Double(elevation), dir = flipped ? -1.0 : 1.0
                let free = 2000 + dir * 200, stacked = 2000 - dir * 200
                look(scene, from: D3(free, -1000, z + 1600), to: D3(free, 0, z + 1200))
                #expect(scene.walk.aimedTarget() == id)
                _ = scene.keyDown(code: KeyCode.e, modifiers: [])
                #expect(scene.walk.openDoorIds == [id])
                let door = try #require(model.project.opening(id)), wall = try #require(model.project.wall(door.wallId))
                let leaf = try #require(scene.wallNodes[wall.id]?.frames[id]?.leaf)
                let before = leaf.pivot.position, turned = leaf.pivot.orientation
                var m = OpeningMotion()
                m.setPose(id, mode: .turn, progress: 1, signature: try #require(OpeningSignature(door, wall: wall)))
                scene.walk.adopt(m)
                let moved = leaf.pivot.position - before
                #expect(abs(Double(moved.x) + dir * 370) < 1 && abs(moved.y) < 0.01 && abs(moved.z) < 0.01, "\(moved)")
                #expect(abs(simd_dot(turned.vector, leaf.pivot.orientation.vector)) > 0.9999)
                // The panels are aimed at where they stand now and can be closed again.
                look(scene, from: D3(stacked, -1000, z + 1600), to: D3(stacked, 0, z + 1200))
                #expect(scene.walk.aimedTarget() == id)
                scene.walk.adopt(OpeningMotion())
                #expect(simd_distance(leaf.pivot.position, before) < 0.01)
            }
        }
    }

    @Test func furnitureNextToTheDoorKeepsItsColour() throws {
        let (model, id) = try room()
        var piece = UUID()
        model.perform("Piece") { p in
            let def = FurnitureDefinition(name: "Box", category: "t", size: Size3(400, 400, 800),
                                          components: [Component(name: "c", shape: .box, position: P3(0, 0, 400), size: Size3(400, 400, 800))])
            piece = try p.addInstance(definitionId: p.addDefinition(def), levelId: model.activeLevelId, position: P3(2000, 400, 0))
        }
        #expect(PlanScene.collidingIds(model.project, levelId: model.activeLevelId, only: nil).isEmpty)
        model.perform("Swinging door") { try $0.updateOpening(id, style: .smooth) }
        #expect(PlanScene.collidingIds(model.project, levelId: model.activeLevelId, only: nil) == [id, piece])
    }
}
