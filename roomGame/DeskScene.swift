//
//  DeskScene.swift
//  Two Inches Tall
//
//  Procedurally builds the cluttered-desk arena, the player camera rig,
//  the handheld weapon models, and the enemy models — all from RealityKit
//  primitives so the prototype needs no external assets.
//

import Foundation
import RealityKit
import UIKit
import simd

/// A household object the player can aim at and convert into a defense.
final class Interactable {
    enum Kind { case lamp, mug, cable }

    let kind: Kind
    let title: String
    let cost: Int
    let aimCenter: SIMD3<Float>
    let aimRadius: Float
    var converted = false

    init(kind: Kind, title: String, cost: Int, aimCenter: SIMD3<Float>, aimRadius: Float) {
        self.kind = kind
        self.title = title
        self.cost = cost
        self.aimCenter = aimCenter
        self.aimRadius = aimRadius
    }
}

/// Everything the engine needs to reference after the scene is built.
struct SceneRefs {
    let root: Entity
    /// Parent for everything spawned at runtime (enemies, projectiles, conversion FX).
    let dynamicRoot: Entity
    let player: Entity
    let pitch: Entity
    let camera: PerspectiveCamera
    let rapier: Entity
    let slingshot: Entity
    let beaconOrb: ModelEntity
    let lampHead: Entity
    let lampBulb: ModelEntity
    let colliders: [BoxCollider]
    let spawnPoints: [SIMD3<Float>]
    let interactables: [Interactable]
    let beaconPos: SIMD3<Float>
    let mugPos: SIMD3<Float>
    let cableA: SIMD3<Float>
    let cableB: SIMD3<Float>
}

enum DeskScene {

    // Key layout positions, shared between visuals and gameplay.
    static let beaconPos = SIMD3<Float>(0, 0, 2)
    static let mugPos = SIMD3<Float>(8, 0, -4)
    static let lampBasePos = SIMD3<Float>(16, 0, -8)
    static let lampHeadPos = SIMD3<Float>(13.5, 10, -6.5)
    static let cableA = SIMD3<Float>(-2, 0, -9.3)
    static let cableB = SIMD3<Float>(10, 0, -10.2)
    static let playerSpawn = SIMD3<Float>(0, 0, 9)

    // MARK: - Material helpers

    static func matte(_ color: UIColor, roughness: Float = 0.85) -> SimpleMaterial {
        SimpleMaterial(color: color, roughness: MaterialScalarParameter(floatLiteral: roughness), isMetallic: false)
    }

    static func metal(_ color: UIColor) -> SimpleMaterial {
        SimpleMaterial(color: color, roughness: 0.35, isMetallic: true)
    }

    static func glow(_ color: UIColor) -> UnlitMaterial {
        UnlitMaterial(color: color)
    }

    // MARK: - Primitive helpers

    static func box(_ size: SIMD3<Float>, _ material: RealityKit.Material,
                    at position: SIMD3<Float>, yaw: Float = 0) -> ModelEntity {
        let e = ModelEntity(mesh: .generateBox(width: size.x, height: size.y, depth: size.z),
                            materials: [material])
        e.position = position
        if yaw != 0 { e.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0]) }
        return e
    }

    static func cylinder(height: Float, radius: Float, _ material: RealityKit.Material,
                         at position: SIMD3<Float>) -> ModelEntity {
        let e = ModelEntity(mesh: .generateCylinder(height: height, radius: radius),
                            materials: [material])
        e.position = position
        return e
    }

    static func sphere(radius: Float, _ material: RealityKit.Material,
                       at position: SIMD3<Float>) -> ModelEntity {
        let e = ModelEntity(mesh: .generateSphere(radius: radius), materials: [material])
        e.position = position
        return e
    }

    // MARK: - Scene assembly

    /// Builds the arena. With `includeEnvironment: false` (AR tabletop mode)
    /// the virtual room, desk slab, and sun lighting are omitted — the real
    /// desk seen through the camera takes their place.
    static func build(includeEnvironment: Bool = true) -> SceneRefs {
        let root = Entity()
        let dynamicRoot = Entity()
        root.addChild(dynamicRoot)

        var colliders: [BoxCollider] = []

        if includeEnvironment {
            buildRoomBackdrop(root)
            buildDeskSurface(root)
        } else {
            buildArMat(root)
        }
        buildKeyboard(root, colliders: &colliders)
        buildMug(root, colliders: &colliders)
        buildBooks(root, colliders: &colliders)
        let (lampHead, lampBulb) = buildLamp(root, colliders: &colliders)
        buildCable(root)
        buildClutter(root)
        let beaconOrb = buildBeacon(root, colliders: &colliders)
        if includeEnvironment {
            buildLighting(root)
        }

        let (player, pitchNode, camera, rapier, slingshot) = buildPlayerRig(root)

        let interactables = [
            Interactable(kind: .lamp, title: "Desk Lamp → Heat Turret", cost: Config.lampCost,
                         aimCenter: lampHeadPos, aimRadius: 4),
            Interactable(kind: .mug, title: "Coffee Mug → Steam Hazard", cost: Config.mugCost,
                         aimCenter: mugPos + SIMD3<Float>(0, 1.8, 0), aimRadius: 3),
            Interactable(kind: .cable, title: "Charging Cable → Shock Tripwire", cost: Config.cableCost,
                         aimCenter: (cableA + cableB) / 2 + SIMD3<Float>(0, 0.4, 0), aimRadius: 3.5),
        ]

        // Enemy entry points around the desk edge.
        let spawnPoints: [SIMD3<Float>] = [
            [-21, 0, -11], [0, 0, -11.3], [21, 0, -11],
            [-21, 0, 11], [0, 0, 11.3], [21, 0, 11],
            [-21.3, 0, 0], [21.3, 0, 0],
        ]

        return SceneRefs(root: root, dynamicRoot: dynamicRoot,
                         player: player, pitch: pitchNode, camera: camera,
                         rapier: rapier, slingshot: slingshot,
                         beaconOrb: beaconOrb, lampHead: lampHead, lampBulb: lampBulb,
                         colliders: colliders, spawnPoints: spawnPoints,
                         interactables: interactables,
                         beaconPos: beaconPos + SIMD3<Float>(0, 1.8, 0),
                         mugPos: mugPos, cableA: cableA, cableB: cableB)
    }

    // MARK: - Environment

    private static func buildRoomBackdrop(_ root: Entity) {
        // The desk floats in a dim bedroom: distant floor and wall slabs give a
        // sense of towering height when the player looks over the desk edge.
        let floorMat = matte(UIColor(red: 0.16, green: 0.13, blue: 0.12, alpha: 1))
        let wallMat = matte(UIColor(red: 0.13, green: 0.14, blue: 0.19, alpha: 1))
        root.addChild(box([400, 1, 400], floorMat, at: [0, -26, 0]))
        root.addChild(box([400, 200, 1], wallMat, at: [0, 60, -90]))
        root.addChild(box([400, 200, 1], wallMat, at: [0, 60, 110]))
        root.addChild(box([1, 200, 400], wallMat, at: [-110, 60, 0]))
        root.addChild(box([1, 200, 400], wallMat, at: [110, 60, 0]))
        root.addChild(box([400, 1, 400], wallMat, at: [0, 140, 0]))
    }

    /// Thin translucent play mat that marks the arena bounds on the real desk.
    private static func buildArMat(_ root: Entity) {
        var mat = UnlitMaterial(color: UIColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1))
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.25))
        let slab = ModelEntity(mesh: .generateBox(width: Config.deskHalfX * 2, height: 0.06,
                                                  depth: Config.deskHalfZ * 2),
                               materials: [mat])
        slab.position = [0, -0.03, 0]
        root.addChild(slab)
    }

    private static func buildDeskSurface(_ root: Entity) {
        let wood = matte(UIColor(red: 0.45, green: 0.31, blue: 0.19, alpha: 1), roughness: 0.7)
        let legMat = matte(UIColor(red: 0.32, green: 0.22, blue: 0.14, alpha: 1))
        // Desk top surface sits at y = 0.
        root.addChild(box([Config.deskHalfX * 2, 2, Config.deskHalfZ * 2], wood, at: [0, -1, 0]))
        for sx: Float in [-1, 1] {
            for sz: Float in [-1, 1] {
                root.addChild(box([2.5, 24, 2.5], legMat,
                                  at: [sx * (Config.deskHalfX - 2), -14, sz * (Config.deskHalfZ - 2)]))
            }
        }
    }

    private static func buildKeyboard(_ root: Entity, colliders: inout [BoxCollider]) {
        let basePos = SIMD3<Float>(-6, 0.45, 7)
        let baseSize = SIMD3<Float>(15.6, 0.9, 5.2)
        let base = box(baseSize, matte(UIColor(white: 0.22, alpha: 1), roughness: 0.6), at: basePos)
        root.addChild(base)
        colliders.append(BoxCollider(center: basePos, size: baseSize))

        // A grid of keycaps on top — low enough to walk across like terrain.
        let capMat = matte(UIColor(white: 0.35, alpha: 1), roughness: 0.5)
        for row in 0..<4 {
            for col in 0..<10 {
                let x = basePos.x - 6.3 + Float(col) * 1.4
                let z = basePos.z - 1.65 + Float(row) * 1.1
                root.addChild(box([1.1, 0.35, 0.85], capMat, at: [x, 1.05, z]))
            }
        }
    }

    private static func buildMug(_ root: Entity, colliders: inout [BoxCollider]) {
        let ceramic = matte(UIColor(red: 0.85, green: 0.3, blue: 0.25, alpha: 1), roughness: 0.4)
        root.addChild(cylinder(height: 3.3, radius: 1.4, ceramic, at: mugPos + SIMD3<Float>(0, 1.65, 0)))
        // Coffee surface
        root.addChild(cylinder(height: 0.08, radius: 1.25,
                               matte(UIColor(red: 0.24, green: 0.15, blue: 0.08, alpha: 1), roughness: 0.3),
                               at: mugPos + SIMD3<Float>(0, 3.32, 0)))
        // Handle built from three small boxes forming a C on the +x side.
        let handleParent = Entity()
        handleParent.position = mugPos + SIMD3<Float>(1.75, 1.65, 0)
        handleParent.addChild(box([0.9, 0.3, 0.3], ceramic, at: [0.15, 0.8, 0]))
        handleParent.addChild(box([0.9, 0.3, 0.3], ceramic, at: [0.15, -0.8, 0]))
        handleParent.addChild(box([0.3, 1.9, 0.3], ceramic, at: [0.55, 0, 0]))
        root.addChild(handleParent)

        colliders.append(BoxCollider(center: mugPos + SIMD3<Float>(0, 1.65, 0), size: [3.0, 3.3, 3.0]))
    }

    private static func buildBooks(_ root: Entity, colliders: inout [BoxCollider]) {
        // Three stacked books form a climbable staircase up to a sniper perch.
        let specs: [(SIMD3<Float>, SIMD3<Float>, Float, UIColor)] = [
            ([-13.0, 0.55, -5.0], [8.5, 1.1, 6.0], 0.10, UIColor(red: 0.2, green: 0.35, blue: 0.55, alpha: 1)),
            ([-12.2, 1.65, -4.4], [8.0, 1.1, 5.6], -0.08, UIColor(red: 0.5, green: 0.2, blue: 0.2, alpha: 1)),
            ([-11.5, 2.75, -3.8], [7.4, 1.1, 5.2], 0.14, UIColor(red: 0.22, green: 0.42, blue: 0.25, alpha: 1)),
        ]
        for (pos, size, yawAngle, color) in specs {
            let book = box(size, matte(color, roughness: 0.75), at: pos, yaw: yawAngle)
            // Pages: a slightly inset white band.
            book.addChild(box([size.x * 0.96, size.y * 0.7, size.z * 0.98],
                              matte(UIColor(white: 0.9, alpha: 1), roughness: 0.9),
                              at: [0.1, 0, 0]))
            root.addChild(book)
            // Collide with the unrotated footprint — close enough for small yaws.
            colliders.append(BoxCollider(center: pos, size: size))
        }
    }

    private static func buildLamp(_ root: Entity, colliders: inout [BoxCollider]) -> (Entity, ModelEntity) {
        let bodyMat = metal(UIColor(red: 0.25, green: 0.3, blue: 0.35, alpha: 1))
        // Base (walkable low disc) and pole (solid wall).
        root.addChild(cylinder(height: 0.5, radius: 2.6, bodyMat, at: lampBasePos + SIMD3<Float>(0, 0.25, 0)))
        colliders.append(BoxCollider(center: lampBasePos + SIMD3<Float>(0, 0.25, 0), size: [4.4, 0.5, 4.4]))
        root.addChild(cylinder(height: 9, radius: 0.35, bodyMat, at: lampBasePos + SIMD3<Float>(0, 5.0, 0)))
        colliders.append(BoxCollider(center: lampBasePos + SIMD3<Float>(0, 4.75, 0), size: [0.9, 9, 0.9]))

        // Angled arm from pole top toward the head.
        let poleTop = lampBasePos + SIMD3<Float>(0, 9.5, 0)
        let armVec = lampHeadPos - poleTop
        let armLen = simd_length(armVec)
        let arm = ModelEntity(mesh: .generateCylinder(height: armLen, radius: 0.25), materials: [bodyMat])
        arm.position = poleTop + armVec / 2
        arm.orientation = simd_quatf(from: [0, 1, 0], to: armVec / armLen)
        root.addChild(arm)

        // Shade (cone, opening downward) with the bulb underneath.
        let head = Entity()
        head.position = lampHeadPos
        let shade = ModelEntity(mesh: .generateCone(height: 2.6, radius: 2.0), materials: [bodyMat])
        shade.position = [0, 0.4, 0]
        head.addChild(shade)
        let bulb = sphere(radius: 0.7, matte(UIColor(white: 0.85, alpha: 1), roughness: 0.3), at: [0, -0.7, 0])
        head.addChild(bulb)
        root.addChild(head)
        return (head, bulb)
    }

    private static func buildCable(_ root: Entity) {
        // A charging cable snaking along the back edge of the desk.
        let rubber = matte(UIColor(white: 0.92, alpha: 1), roughness: 0.6)
        let pts: [SIMD3<Float>] = [
            cableA,
            [1, 0, -9.7], [4, 0, -10.0], [7, 0, -9.8],
            cableB,
        ]
        for i in 0..<(pts.count - 1) {
            let a = pts[i] + SIMD3<Float>(0, 0.22, 0)
            let b = pts[i + 1] + SIMD3<Float>(0, 0.22, 0)
            let d = b - a
            let len = simd_length(d)
            let seg = ModelEntity(mesh: .generateCylinder(height: len, radius: 0.22), materials: [rubber])
            seg.position = (a + b) / 2
            seg.orientation = simd_quatf(from: [0, 1, 0], to: d / len)
            root.addChild(seg)
        }
        // Connector plug at one end.
        root.addChild(box([1.0, 0.5, 0.6], matte(UIColor(white: 0.8, alpha: 1), roughness: 0.4),
                          at: cableB + SIMD3<Float>(0.6, 0.25, -0.1)))
    }

    private static func buildClutter(_ root: Entity) {
        // A pencil lying flat — pure decoration, no collision.
        let pencil = ModelEntity(mesh: .generateCylinder(height: 12, radius: 0.3),
                                 materials: [matte(UIColor(red: 0.95, green: 0.72, blue: 0.2, alpha: 1))])
        pencil.position = [14, 0.3, 6]
        pencil.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1]) * simd_quatf(angle: 0.4, axis: [0, 1, 0])
        root.addChild(pencil)
        let eraser = box([1.8, 0.8, 1.0], matte(UIColor(red: 0.9, green: 0.55, blue: 0.6, alpha: 1)),
                         at: [-17, 0.4, 3], yaw: 0.5)
        root.addChild(eraser)
    }

    private static func buildBeacon(_ root: Entity, colliders: inout [BoxCollider]) -> ModelEntity {
        let base = cylinder(height: 0.4, radius: 1.2, metal(UIColor(white: 0.6, alpha: 1)),
                            at: beaconPos + SIMD3<Float>(0, 0.2, 0))
        root.addChild(base)
        colliders.append(BoxCollider(center: beaconPos + SIMD3<Float>(0, 0.2, 0), size: [2.2, 0.4, 2.2]))
        let post = cylinder(height: 1.4, radius: 0.18, metal(UIColor(white: 0.5, alpha: 1)),
                            at: beaconPos + SIMD3<Float>(0, 1.1, 0))
        root.addChild(post)
        let orb = sphere(radius: 0.8, glow(UIColor.cyan), at: beaconPos + SIMD3<Float>(0, 2.2, 0))
        root.addChild(orb)
        // A faint glow light so the beacon reads as the objective.
        let orbLight = Entity()
        orbLight.position = beaconPos + SIMD3<Float>(0, 2.2, 0)
        orbLight.components.set(PointLightComponent(color: .cyan, intensity: 3000, attenuationRadius: 12))
        root.addChild(orbLight)
        return orb
    }

    private static func buildLighting(_ root: Entity) {
        let sun = Entity()
        sun.components.set(DirectionalLightComponent(color: UIColor(red: 1, green: 0.95, blue: 0.85, alpha: 1),
                                                     intensity: 3500))
        sun.look(at: [0, 0, 0], from: [30, 50, 25], relativeTo: nil)
        root.addChild(sun)

        let fill = Entity()
        fill.position = [0, 30, 10]
        fill.components.set(PointLightComponent(color: UIColor(red: 0.8, green: 0.85, blue: 1, alpha: 1),
                                                intensity: 60000, attenuationRadius: 150))
        root.addChild(fill)
    }

    // MARK: - Player rig and handheld weapons

    private static func buildPlayerRig(_ root: Entity) -> (Entity, Entity, PerspectiveCamera, Entity, Entity) {
        let player = Entity()
        player.position = playerSpawn
        root.addChild(player)

        let pitchNode = Entity()
        pitchNode.position = [0, Config.eyeHeight, 0]
        player.addChild(pitchNode)

        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = 75
        pitchNode.addChild(camera)

        let rapier = buildRapier()
        pitchNode.addChild(rapier)
        let slingshot = buildSlingshot()
        slingshot.isEnabled = false
        pitchNode.addChild(slingshot)

        return (player, pitchNode, camera, rapier, slingshot)
    }

    private static func buildRapier() -> Entity {
        let parent = Entity()
        parent.position = [0.38, -0.35, -0.55]
        let woodMat = matte(UIColor(red: 0.85, green: 0.72, blue: 0.5, alpha: 1), roughness: 0.5)
        let blade = ModelEntity(mesh: .generateCylinder(height: 1.5, radius: 0.045), materials: [woodMat])
        blade.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        blade.position = [0, 0, -0.75]
        parent.addChild(blade)
        let tip = ModelEntity(mesh: .generateCone(height: 0.18, radius: 0.045), materials: [woodMat])
        tip.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        tip.position = [0, 0, -1.55]
        parent.addChild(tip)
        // Guard: a bent paperclip loop, abstracted as a small metal sphere.
        parent.addChild(sphere(radius: 0.09, metal(UIColor.lightGray), at: [0, 0, 0.02]))
        let grip = ModelEntity(mesh: .generateCylinder(height: 0.28, radius: 0.06),
                               materials: [matte(UIColor(red: 0.3, green: 0.2, blue: 0.15, alpha: 1))])
        grip.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        grip.position = [0, 0, 0.17]
        parent.addChild(grip)
        return parent
    }

    private static func buildSlingshot() -> Entity {
        let parent = Entity()
        parent.position = [0.35, -0.38, -0.6]
        let wood = matte(UIColor(red: 0.6, green: 0.45, blue: 0.3, alpha: 1), roughness: 0.6)
        let handle = ModelEntity(mesh: .generateCylinder(height: 0.45, radius: 0.055), materials: [wood])
        handle.position = [0, -0.12, 0]
        parent.addChild(handle)
        for side: Float in [-1, 1] {
            let prong = ModelEntity(mesh: .generateCylinder(height: 0.38, radius: 0.04), materials: [wood])
            prong.position = [side * 0.12, 0.22, 0]
            prong.orientation = simd_quatf(angle: side * 0.45, axis: [0, 0, 1])
            parent.addChild(prong)
        }
        // Rubber band stretched between the prong tips.
        let band = ModelEntity(mesh: .generateBox(width: 0.42, height: 0.035, depth: 0.035),
                               materials: [matte(UIColor(red: 0.75, green: 0.6, blue: 0.2, alpha: 1), roughness: 0.9)])
        band.position = [0, 0.4, 0]
        parent.addChild(band)
        return parent
    }

    // MARK: - Spawnable models

    static func makeEnemy(_ kind: EnemyKind) -> Entity {
        switch kind {
        case .crawler: return makeCrawler()
        case .glider: return makeGlider()
        case .swarmer: return makeSwarmer()
        }
    }

    private static func makeCrawler() -> Entity {
        let e = Entity()
        let tin = metal(UIColor(red: 0.8, green: 0.25, blue: 0.2, alpha: 1))
        let body = box([1.4, 0.8, 2.0], tin, at: [0, 0.6, 0])
        e.addChild(body)
        // Wind-up key on its back.
        let keyStem = ModelEntity(mesh: .generateCylinder(height: 0.5, radius: 0.1),
                                  materials: [metal(UIColor.lightGray)])
        keyStem.position = [0, 1.25, 0.4]
        e.addChild(keyStem)
        e.addChild(box([0.9, 0.5, 0.08], metal(UIColor.lightGray), at: [0, 1.55, 0.4]))
        // Little feet.
        let feetMat = matte(UIColor(white: 0.2, alpha: 1))
        for fx: Float in [-0.55, 0.55] {
            for fz: Float in [-0.6, 0.6] {
                e.addChild(box([0.25, 0.4, 0.25], feetMat, at: [fx, 0.2, fz]))
            }
        }
        // Googly eye dots on the front.
        for fx: Float in [-0.3, 0.3] {
            e.addChild(sphere(radius: 0.12, glow(UIColor.yellow), at: [fx, 0.75, -1.0]))
        }
        return e
    }

    private static func makeGlider() -> Entity {
        let e = Entity()
        let paper = matte(UIColor(white: 0.95, alpha: 1), roughness: 0.9)
        for side: Float in [-1, 1] {
            let wing = box([1.3, 0.06, 2.2], paper, at: [side * 0.6, 0.15, 0.2])
            wing.orientation = simd_quatf(angle: side * 0.45, axis: [0, 0, 1])
            e.addChild(wing)
        }
        let spine = box([0.12, 0.5, 2.3], paper, at: [0, -0.1, 0.25])
        e.addChild(spine)
        return e
    }

    private static func makeSwarmer() -> Entity {
        let e = Entity()
        let fuzz = matte(UIColor(red: 0.45, green: 0.3, blue: 0.55, alpha: 1), roughness: 1.0)
        e.addChild(sphere(radius: 0.45, fuzz, at: [0, 0.45, 0]))
        e.addChild(sphere(radius: 0.28, fuzz, at: [0.25, 0.65, 0.2]))
        e.addChild(sphere(radius: 0.09, glow(UIColor.red), at: [-0.15, 0.55, -0.4]))
        e.addChild(sphere(radius: 0.09, glow(UIColor.red), at: [0.15, 0.55, -0.4]))
        return e
    }

    static func makeProjectile() -> Entity {
        ModelEntity(mesh: .generateSphere(radius: 0.22), materials: [metal(UIColor(white: 0.75, alpha: 1))])
    }

    // MARK: - Conversion FX

    /// Orange beam cylinder for the lamp turret; unit height so the engine can
    /// stretch it between the lamp head and its target each frame.
    static func makeLampBeam() -> ModelEntity {
        var mat = UnlitMaterial(color: UIColor.orange)
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.45))
        let beam = ModelEntity(mesh: .generateCylinder(height: 1, radius: 0.3), materials: [mat])
        beam.isEnabled = false
        return beam
    }

    /// Translucent steam/spill disc around the converted mug.
    static func makeSteamZone() -> Entity {
        let parent = Entity()
        parent.position = mugPos
        var mat = UnlitMaterial(color: UIColor.cyan)
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.22))
        let disc = ModelEntity(mesh: .generateCylinder(height: 0.1, radius: Config.mugRadius), materials: [mat])
        disc.position = [0, 0.08, 0]
        parent.addChild(disc)
        var ringMat = UnlitMaterial(color: UIColor.white)
        ringMat.blending = .transparent(opacity: .init(floatLiteral: 0.5))
        let ring = ModelEntity(mesh: .generateCylinder(height: 0.16, radius: Config.mugRadius * 0.98), materials: [ringMat])
        ring.position = [0, 0.05, 0]
        parent.addChild(ring)
        return parent
    }

    /// Glowing electrified wire stretched between the cable's two anchors.
    static func makeTripwire() -> Entity {
        let parent = Entity()
        let a = cableA + SIMD3<Float>(0, 0.45, 0)
        let b = cableB + SIMD3<Float>(0, 0.45, 0)
        let d = b - a
        let len = simd_length(d)
        let wire = ModelEntity(mesh: .generateCylinder(height: len, radius: 0.1),
                               materials: [glow(UIColor.yellow)])
        wire.position = (a + b) / 2
        wire.orientation = simd_quatf(from: [0, 1, 0], to: d / len)
        parent.addChild(wire)
        for p in [a, b] {
            let post = ModelEntity(mesh: .generateCylinder(height: 0.9, radius: 0.12),
                                   materials: [glow(UIColor.systemYellow)])
            post.position = SIMD3<Float>(p.x, 0.45, p.z)
            parent.addChild(post)
        }
        return parent
    }
}
