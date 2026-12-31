import Foundation
import RoomsmithCore
import simd
import Testing
@testable import Roomsmith

/// E in walk mode works only what is under the crosshair. No window needed.
@MainActor
@Suite struct WalkAimTests {
    /// A wall along y = 0 with two doors side by side (centres x = 1000 and x = 2200), seen from y = -1000.
    private func twoDoors() throws -> (AppModel, UUID, UUID, UUID) {
        let model = AppModel()
        var wall = UUID(), a = UUID(), b = UUID()
        model.perform("Doors") { p in
            wall = try p.addWall(levelId: model.activeLevelId, start: P2(0, 0), end: P2(4000, 0), thickness: 100, height: 2600)
            a = try p.addOpening(wallId: wall, kind: .door, offset: 1000, width: 900, height: 2000, sill: 0)
            b = try p.addOpening(wallId: wall, kind: .door, offset: 2200, width: 900, height: 2000, sill: 0)
        }
        return (model, wall, a, b)
    }

    private func cabinet(_ model: AppModel, at p: P3, states: Int) -> UUID {
        var id = UUID()
        model.perform("Cabinet") { project in
            var d = FurnitureDefinition(name: "Cabinet", category: "t", size: Size3(600, 300, 2000),
                                        components: [Component(name: "c", shape: .box, position: P3(0, 0, 1000), size: Size3(600, 300, 2000))])
            d.states = (0..<states).map { FurnitureState(name: "s\($0)") }
            project.definitions.append(d)
            let inst = FurnitureInstance(definitionId: d.id, levelId: model.activeLevelId, name: "Cabinet", position: p)
            project.instances.append(inst)
            id = inst.id
        }
        return id
    }

    private func look(_ scene: SceneRenderer, from eye: D3, to point: D3) {
        var rig = scene.camera.rig
        rig.mode = .firstPerson
        rig.target = eye
        let d = simd_normalize(point - eye)
        rig.pitch = asin(d.z) * 180 / .pi
        // The yaw convention belongs to the rig: search it instead of repeating it here.
        rig.yaw = stride(from: 0.0, to: 360, by: 0.25).max { l, r in
            var a = rig, b = rig
            a.yaw = l; b.yaw = r
            return simd_dot(a.forward, d) < simd_dot(b.forward, d)
        } ?? 0
        scene.camera.set(rig)
    }

    private func withScene(_ model: AppModel, _ body: (SceneRenderer) throws -> Void) rethrows {
        let scene = SceneRenderer(model: model, interactive: true)
        scene.start()
        defer { scene.teardown() }
        try body(scene)
    }

    @Test func onlyTheAimedDoorOpens() throws {
        let (model, _, a, b) = try twoDoors()
        withScene(model) { scene in
            let eye = D3(1600, -1000, 1600)
            look(scene, from: eye, to: D3(1000, 0, 1200))
            #expect(scene.walk.aimedTarget() == a)
            _ = scene.keyDown(code: KeyCode.e, modifiers: [])
            #expect(scene.walk.openDoorIds == [a])
            look(scene, from: eye, to: D3(2200, 0, 1200))
            #expect(scene.walk.aimedTarget() == b)
        }
    }

    @Test func aWallOrTooMuchDistanceGivesNothing() throws {
        let (model, _, _, _) = try twoDoors()
        withScene(model) { scene in
            look(scene, from: D3(1600, -1000, 1600), to: D3(1600, 0, 1200)) // the wall between the doors, both 0.15 m beside it
            #expect(scene.walk.aimedTarget() == nil)
            _ = scene.keyDown(code: KeyCode.e, modifiers: [])
            #expect(scene.walk.openDoorIds.isEmpty)
            look(scene, from: D3(1000, -3000, 1600), to: D3(1000, 0, 1500))
            #expect(scene.walk.aimedTarget() == nil)
        }
    }

    @Test func furnitureInFrontHidesTheDoorAndOnlySwitchesWithStates() throws {
        for states in [0, 2] {
            let (model, _, _, _) = try twoDoors()
            let id = cabinet(model, at: P3(1000, -400, 0), states: states)
            withScene(model) { scene in
                look(scene, from: D3(1000, -1200, 1600), to: D3(1000, 0, 1200))
                #expect(scene.walk.aimedTarget() == (states == 2 ? id : nil))
                #expect(scene.walk.workAimedTarget() == (states == 2))
                #expect((model.project.instance(id)?.stateId != nil) == (states == 2))
                #expect(scene.walk.openDoorIds.isEmpty)
            }
        }
    }

    @Test func anOpenDoorIsHitAtItsLeafAndLetsTheRayThrough() throws {
        let (model, wallId, a, _) = try twoDoors()
        let far = cabinet(model, at: P3(1000, 700, 0), states: 2)
        try withScene(model) { scene in
            let door = try #require(model.project.opening(a)), wall = try #require(model.project.wall(wallId))
            let sig = try #require(OpeningSignature(door, wall: wall))
            var m = OpeningMotion()
            m.setPose(a, mode: .turn, progress: 1, signature: sig)
            scene.walk.adopt(m)
            // Through the free opening: the cabinet behind it is aimed at.
            let eye = D3(1000, -1000, 1600)
            look(scene, from: eye, to: D3(1000, 700, 1500))
            #expect(scene.walk.aimedTarget() == far)
            // Only the floor behind the opening: the door itself, so it can be closed again.
            look(scene, from: eye, to: D3(1000, 0, 200))
            #expect(scene.walk.aimedTarget() == a)
            // Standing in the opening, looking away from the leaf: the door is not aimed at.
            look(scene, from: D3(1000, 0, 1600), to: D3(1300, -1000, 1500))
            #expect(scene.walk.aimedTarget() == nil)
            // The leaf where it stands now, well away from the opening.
            let pl = try #require(Meshes.doorLeafPlacement(door, wall: wall, baseZ: 0))
            let yaw = pl.openYawDeg * .pi / 180
            let mid = D3(pl.hinge.x + cos(yaw) * pl.leafWidth * 0.7, pl.hinge.y + sin(yaw) * pl.leafWidth * 0.7, 1200)
            look(scene, from: D3(mid.x - 900, mid.y, 1600), to: mid)
            #expect(scene.walk.aimedTarget() == a)
        }
    }

    /// An open cabinet (front towards -y, body 1000 x 600 x 2000 around the origin) with both leaves swung out beside
    /// the front, and a plain box standing inside.
    private func openCabinet(contentStates: Int = 0, doorsHidden: Bool = false) -> (AppModel, cabinet: UUID, content: UUID) {
        let model = AppModel()
        var cabinetId = UUID(), contentId = UUID()
        model.perform("Open cabinet") { p in
            func part(_ name: String, _ x: MM, _ y: MM, _ z: MM, _ w: MM, _ d: MM, _ h: MM) -> Component {
                Component(name: name, shape: .box, position: P3(x, y, z), size: Size3(w, d, h))
            }
            let doors = [part("left", -250, -290, 1000, 500, 20, 2000), part("right", 250, -290, 1000, 500, 20, 2000)]
            var d = FurnitureDefinition(name: "Wardrobe", category: "t", size: Size3(1000, 600, 2000), components: [
                part("back", 0, 295, 1000, 1000, 10, 2000), part("side left", -490, 10, 1000, 20, 560, 2000),
                part("side right", 490, 10, 1000, 20, 560, 2000)] + doors)
            let open = [doors[0].id: ComponentPose(position: P3(-490, -550, 1000), size: Size3(20, 500, 2000)),
                        doors[1].id: ComponentPose(position: P3(490, -550, 1000), size: Size3(20, 500, 2000))]
            d.states = [FurnitureState(name: "closed"), FurnitureState(name: "open", poses: open)]
            if doorsHidden {
                d.optionGroups = [OptionGroup(name: "Doors", choices: [OptionChoice(name: "None", effects: Dictionary(uniqueKeysWithValues: doors.map { ($0.id, OptionEffect(visible: false)) }))])]
            }
            p.definitions.append(d)
            var inst = FurnitureInstance(definitionId: d.id, levelId: model.activeLevelId, name: "Wardrobe", position: P3(0, 0, 0))
            inst.stateId = d.states[1].id
            p.instances.append(inst)
            cabinetId = inst.id
        }
        contentId = cabinet(model, at: P3(0, 100, 0), states: contentStates)
        return (model, cabinetId, contentId)
    }

    @Test func anOpenCabinetClosesByLookingInside() {
        for contentStates in [0, 2] {
            let (model, id, content) = openCabinet(contentStates: contentStates)
            withScene(model) { scene in
                // What stands inside (600 wide) is in the way unless E can work it itself.
                look(scene, from: D3(0, -1500, 1600), to: D3(0, 0, 1200))
                #expect(scene.walk.aimedTarget() == (contentStates == 2 ? content : id))
                // The back wall beside it, beyond the reach although the front is well within it.
                look(scene, from: D3(400, -2050, 1600), to: D3(400, 290, 1200))
                #expect(scene.walk.aimedTarget() == id)
                #expect(scene.walk.workAimedTarget())
                #expect(model.project.instance(id)?.stateId == model.project.definitions.first { $0.name == "Wardrobe" }?.states[0].id)
            }
        }
    }

    @Test func theInsideOfACabinetOnlyCountsFromTheFrontAndInReach() {
        let (model, _, _) = openCabinet()
        withScene(model) { scene in
            // Past the open leaf, not into the body: the swung leaves do not widen the target.
            look(scene, from: D3(0, -1500, 1600), to: D3(0, -600, 0))
            #expect(scene.walk.aimedTarget() == nil)
            look(scene, from: D3(0, -2700, 1600), to: D3(0, 0, 1200)) // the front is out of reach
            #expect(scene.walk.aimedTarget() == nil)
            _ = cabinet(model, at: P3(0, -700, 0), states: 0) // something in front of it
            look(scene, from: D3(0, -1500, 1600), to: D3(0, 0, 1200))
            #expect(scene.walk.aimedTarget() == nil)
        }
    }

    @Test func aCabinetWithoutVisibleDoorsHasNothingToSwitch() {
        let (model, _, _) = openCabinet(doorsHidden: true)
        withScene(model) { scene in
            look(scene, from: D3(400, -1500, 1600), to: D3(400, 290, 1200))
            #expect(scene.walk.aimedTarget() == nil)
        }
    }

    @Test func anOpenWindowIsHitAtItsSash() throws {
        let model = AppModel()
        var wall = UUID(), id = UUID()
        model.perform("Window") { p in
            wall = try p.addWall(levelId: model.activeLevelId, start: P2(0, 0), end: P2(4000, 0), thickness: 200, height: 2600)
            id = try p.addOpening(wallId: wall, kind: .window, offset: 2000, width: 1000, height: 1200, sill: 900)
        }
        model.perform("Style") { p in
            guard let i = p.openings.firstIndex(where: { $0.id == id }) else { return }
            p.openings[i].style = .tiltTurn1
        }
        let o = try #require(model.project.opening(id)), w = try #require(model.project.wall(wall))
        let s = try #require(Meshes.windowSashes(o, wall: w, baseZ: 0).first)
        for (mode, turn, tilt) in [(OpeningMode.turn, 1.0, 0.0), (.tilt, 0.0, 1.0)] {
            // The middle of the sash box in the drawn pose.
            var lo = s.mesh.positions[0], hi = lo
            for p in s.mesh.positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
            let c = s.placement.world((lo + hi) / 2, turn: turn, tilt: tilt)
            let from = c + D3(mode == .turn ? 800 : 0, mode == .turn ? 0 : -800, 0)
            let t = WalkAim.leafDistance(origin: from, dir: simd_normalize(c - from), opening: o, wall: w, baseZ: 0, mode: mode, progress: 1)
            #expect(t != nil && t! < 800)
        }
    }
}
