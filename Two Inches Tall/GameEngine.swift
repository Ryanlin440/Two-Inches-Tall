//
//  GameEngine.swift
//  Two Inches Tall
//
//  The Two Inches Tall game loop: first-person micro-scale movement with
//  step-up collision, two makeshift weapons, household-object-to-defense
//  conversions, and a three-wave enemy director. Driven once per frame by
//  RealityKit's SceneEvents.Update.
//

import Foundation
import SwiftUI
import RealityKit
import Observation
import UIKit
import simd

final class EnemyUnit {
    let kind: EnemyKind
    let entity: Entity
    var hp: Double
    var pos: SIMD3<Float>   // feet position (gliders: body center)
    var stunnedUntil: Double = 0
    var nextZapAllowed: Double = 0
    var bobPhase: Float
    var dead = false

    init(kind: EnemyKind, entity: Entity, pos: SIMD3<Float>) {
        self.kind = kind
        self.entity = entity
        self.pos = pos
        self.hp = kind.maxHP
        self.bobPhase = Float.random(in: 0...(2 * .pi))
    }

    var center: SIMD3<Float> { pos + SIMD3<Float>(0, kind.centerLift, 0) }
}

final class Projectile {
    let entity: Entity
    var velocity: SIMD3<Float>
    var life: Float

    init(entity: Entity, velocity: SIMD3<Float>, life: Float) {
        self.entity = entity
        self.velocity = velocity
        self.life = life
    }
}

@Observable
final class GameEngine {

    enum Phase: Equatable { case menu, playing, victory, defeat }

    struct ConvertPrompt: Equatable {
        let title: String
        let cost: Int
        let affordable: Bool
    }

    // MARK: - State observed by the HUD

    var phase: Phase = .menu
    var playerHP: Double = Config.playerMaxHP
    var beaconHP: Double = Config.beaconMaxHP
    var scrap: Int = Config.startingScrap
    var waveNumber = 0
    var enemiesRemaining = 0
    var currentWeapon: WeaponType = .rapier
    var message: String?
    var countdown: Int?
    var convertPrompt: ConvertPrompt?
    var attackReady: Double = 1
    var defeatReason = ""

    /// AR tabletop mode: the arena is anchored to a real desk via ARKit plane
    /// detection and the physical device becomes the player — move the phone
    /// to aim, get low to fight at bug scale.
    var arMode = false
    /// True once ARKit has locked the arena onto a real surface.
    var arSurfaceFound = false
    /// Bumped to force SwiftUI to recreate the RealityView when switching modes.
    var sceneToken = 0

    // MARK: - Input (written by gesture handlers, read by the loop)

    @ObservationIgnored var moveInput: SIMD2<Float> = .zero
    @ObservationIgnored var pendingLook: SIMD2<Float> = .zero
    @ObservationIgnored var sprinting = false
    @ObservationIgnored var jumpQueued = false
    @ObservationIgnored var attackQueued = false

    // MARK: - Internal simulation state

    @ObservationIgnored private var refs: SceneRefs?
    @ObservationIgnored private var updateSub: EventSubscription?
    @ObservationIgnored private var enemies: [EnemyUnit] = []
    @ObservationIgnored private var projectiles: [Projectile] = []
    @ObservationIgnored private var time: Double = 0
    @ObservationIgnored private var yaw: Float = 0
    @ObservationIgnored private var pitch: Float = 0
    @ObservationIgnored private var playerPos = DeskScene.playerSpawn
    @ObservationIgnored private var velY: Float = 0
    @ObservationIgnored private var onGround = true
    @ObservationIgnored private var attackCooldown: Double = 0
    @ObservationIgnored private var attackAnim: Float = 0
    @ObservationIgnored private var lastDamagedAt: Double = -100
    @ObservationIgnored private var messageExpiry: Double = 0
    @ObservationIgnored private var aimedInteractable: Interactable?

    private enum WaveState {
        case idle
        case countdown(Double)
        case spawning([EnemyKind], Double)
        case active
    }
    @ObservationIgnored private var waveState: WaveState = .idle

    // AR mode internals
    @ObservationIgnored private var cameraAnchor: AnchorEntity?
    @ObservationIgnored private var surfaceAnchor: AnchorEntity?
    @ObservationIgnored private var spatialSession: SpatialTrackingSession?
    @ObservationIgnored private var pendingAutoStart = false

    // Conversion state
    @ObservationIgnored private var lampConverted = false
    @ObservationIgnored private var mugConverted = false
    @ObservationIgnored private var cableConverted = false
    @ObservationIgnored private var lampBeam: ModelEntity?
    @ObservationIgnored private var lampSpotlight: Entity?
    @ObservationIgnored private var originalBulbMaterials: [any RealityKit.Material] = []

    // MARK: - Scene setup

    func build(content: inout RealityViewCameraContent) {
        let refs = DeskScene.build(includeEnvironment: !arMode)
        self.refs = refs

        if arMode {
            content.camera = .spatialTracking
            arSurfaceFound = false

            // Critical: remove the virtual camera. If a PerspectiveCamera is
            // anywhere in the scene it overrides the device-camera passthrough
            // and the view renders virtual-only — a black screen until the
            // arena anchors.
            refs.camera.removeFromParent()

            let session = SpatialTrackingSession()
            spatialSession = session
            Task { [weak self] in
                let unavailable = await session.run(
                    SpatialTrackingSession.Configuration(tracking: [.camera, .plane]))
                if unavailable?.missingCameraAuthorization == true {
                    self?.showMessage("Camera access is off — enable it in Settings → Two Inches Tall to play in AR.",
                                      duration: 12)
                }
            }

            // Anchor the miniature arena to the first flat surface ARKit finds.
            let anchor = AnchorEntity(.plane(.horizontal, classification: .any,
                                             minimumBounds: [0.25, 0.25]))
            refs.root.scale = SIMD3<Float>(repeating: Config.arWorldScale)
            anchor.addChild(refs.root)
            content.add(anchor)
            surfaceAnchor = anchor

            // The device is the player: track it, and hang the handheld
            // weapon models off it so they ride in front of the screen.
            let camAnchor = AnchorEntity(.camera)
            content.add(camAnchor)
            cameraAnchor = camAnchor
            let weaponRig = Entity()
            weaponRig.position = [0.03, -0.06, -0.2]
            weaponRig.scale = SIMD3<Float>(repeating: 0.1)
            camAnchor.addChild(weaponRig)
            refs.rapier.removeFromParent()
            weaponRig.addChild(refs.rapier)
            refs.slingshot.removeFromParent()
            weaponRig.addChild(refs.slingshot)
        } else {
            content.camera = .virtual
            cameraAnchor = nil
            surfaceAnchor = nil
            spatialSession = nil
            content.add(refs.root)
        }

        originalBulbMaterials = refs.lampBulb.model?.materials ?? []
        resetPlayer(refs)
        updateSub = content.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.update(deltaTime: Float(event.deltaTime))
        }
        if pendingAutoStart {
            pendingAutoStart = false
            startGame()
        }
    }

    /// Entry point from the menu: rebuilds the scene if the mode changed.
    func launch(ar: Bool) {
        if ar != arMode || refs == nil {
            arMode = ar
            pendingAutoStart = true
            sceneToken += 1
        } else {
            startGame()
        }
    }

    func backToMenu() {
        phase = .menu
    }

    // MARK: - Public controls

    func startGame() {
        guard let refs else { return }
        for child in Array(refs.dynamicRoot.children) {
            child.removeFromParent()
        }
        enemies.removeAll()
        projectiles.removeAll()
        revertConversions(refs)

        playerHP = Config.playerMaxHP
        beaconHP = Config.beaconMaxHP
        scrap = Config.startingScrap
        waveNumber = 0
        enemiesRemaining = 0
        currentWeapon = .rapier
        refs.rapier.isEnabled = true
        refs.slingshot.isEnabled = false
        attackCooldown = 0
        attackAnim = 0
        lastDamagedAt = -100
        waveState = .idle
        countdown = nil
        convertPrompt = nil
        resetPlayer(refs)

        phase = .playing
        if arMode {
            showMessage("Point at a desk or table to place the battlefield — then get low and defend the beacon!", duration: 7)
        } else {
            showMessage("Defend the beacon! Aim at the mug, lamp, or cable and CONVERT them.", duration: 6)
        }
    }

    func swapWeapon() {
        guard phase == .playing, let refs else { return }
        currentWeapon = currentWeapon == .rapier ? .slingshot : .rapier
        refs.rapier.isEnabled = currentWeapon == .rapier
        refs.slingshot.isEnabled = currentWeapon == .slingshot
        attackCooldown = min(attackCooldown, 0.2)
    }

    func requestJump() { jumpQueued = true }
    func requestAttack() { attackQueued = true }

    func convertCurrent() {
        guard phase == .playing, let refs,
              let target = aimedInteractable, !target.converted,
              scrap >= target.cost else { return }
        scrap -= target.cost
        target.converted = true
        switch target.kind {
        case .lamp:
            convertLamp(refs)
            showMessage("Desk lamp online — heat beam will track enemies!")
        case .mug:
            mugConverted = true
            refs.dynamicRoot.addChild(DeskScene.makeSteamZone())
            showMessage("Mug tipped — scalding spill slows and burns crawlers!")
        case .cable:
            cableConverted = true
            refs.dynamicRoot.addChild(DeskScene.makeTripwire())
            showMessage("Cable electrified — tripwire armed along the back edge!")
        }
        convertPrompt = nil
        aimedInteractable = nil
    }

    // MARK: - Per-frame update

    private func update(deltaTime: Float) {
        let dt = min(deltaTime, 1.0 / 20.0)
        time += Double(dt)
        guard let refs else { return }

        updateBeaconVisual(refs)
        guard phase == .playing else { return }

        if arMode {
            // Hold the siege until ARKit has locked onto a real surface —
            // otherwise waves would start in an invisible, unanchored arena.
            let anchored = surfaceAnchor?.isAnchored ?? false
            if anchored != arSurfaceFound {
                arSurfaceFound = anchored
                if anchored {
                    showMessage("Surface locked — battlefield deployed! Get low to fight.", duration: 5)
                }
            }
            syncArPlayer(refs)
            if !anchored {
                expireMessage()
                return
            }
        } else {
            applyLook(refs)
            movePlayer(dt: dt, refs: refs)
        }
        updateWeapons(dt: dt, refs: refs)
        updateProjectiles(dt: dt, refs: refs)
        updateEnemies(dt: dt, refs: refs)
        updateLampTurret(dt: dt, refs: refs)
        updateWaves(dt: dt, refs: refs)
        updateConvertAim(refs)
        updateMarkers(refs)
        regenerate(dt: dt)
        expireMessage()
        checkEndConditions()
    }

    // MARK: - Look & movement

    private func applyLook(_ refs: SceneRefs) {
        yaw -= pendingLook.x * Config.lookSensitivity
        pitch -= pendingLook.y * Config.lookSensitivity
        pitch = max(-Config.maxPitch, min(Config.maxPitch, pitch))
        pendingLook = .zero
        refs.player.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0])
        refs.pitch.orientation = simd_quatf(angle: pitch, axis: [1, 0, 0])
    }

    private func movePlayer(dt: Float, refs: SceneRefs) {
        var input = moveInput
        let mag = simd_length(input)
        if mag > 1 { input /= mag }

        let forward = SIMD3<Float>(-sinf(yaw), 0, -cosf(yaw))
        let right = SIMD3<Float>(cosf(yaw), 0, -sinf(yaw))
        let speed: Float = sprinting ? Config.sprintSpeed : Config.walkSpeed
        let delta = (forward * input.y + right * input.x) * speed * dt
        let climb: Float = onGround ? Config.stepHeight : 0.2

        var p = playerPos
        let oldFeet = playerPos.y
        let nx = p.x + delta.x
        if !horizontalBlocked(x: nx, z: p.z, feetY: oldFeet, radius: Config.playerRadius,
                              climb: climb, height: Config.playerHeight, refs: refs) {
            p.x = nx
        }
        let nz = p.z + delta.z
        if !horizontalBlocked(x: p.x, z: nz, feetY: oldFeet, radius: Config.playerRadius,
                              climb: climb, height: Config.playerHeight, refs: refs) {
            p.z = nz
        }

        if jumpQueued {
            if onGround {
                velY = Config.jumpVelocity
                onGround = false
            }
            jumpQueued = false
        }
        velY += Config.gravity * dt
        p.y += velY * dt

        let ground = groundHeight(x: p.x, z: p.z, feetY: oldFeet,
                                  radius: Config.playerRadius,
                                  climb: onGround ? Config.stepHeight : 0.05, refs: refs)
        if p.y <= ground && velY <= 0.01 {
            p.y = ground
            velY = 0
            onGround = true
        } else {
            onGround = false
        }

        // Fell off the desk: a long way down for someone 2 inches tall.
        if p.y < -30 {
            p = DeskScene.playerSpawn
            velY = 0
            playerHP -= Config.fallDamage
            lastDamagedAt = time
            showMessage("You fell off the desk! Climbed back up the charging cable.")
        }

        playerPos = p
        refs.player.position = p
    }

    private func horizontalBlocked(x: Float, z: Float, feetY: Float, radius: Float,
                                   climb: Float, height: Float, refs: SceneRefs) -> Bool {
        for boxC in refs.colliders where boxC.overlapsXZ(x: x, z: z, radius: radius) {
            // Walkable if its top is within step reach; otherwise a solid wall.
            if boxC.maxPt.y > feetY + climb && boxC.minPt.y < feetY + height {
                return true
            }
        }
        return false
    }

    private func groundHeight(x: Float, z: Float, feetY: Float, radius: Float,
                              climb: Float, refs: SceneRefs) -> Float {
        var ground: Float = -1000
        if abs(x) <= Config.deskHalfX + radius * 0.5,
           abs(z) <= Config.deskHalfZ + radius * 0.5 {
            ground = 0
        }
        for boxC in refs.colliders where boxC.overlapsXZ(x: x, z: z, radius: radius * 0.8) {
            let top = boxC.maxPt.y
            if top <= feetY + climb, top > ground {
                ground = top
            }
        }
        return ground
    }

    // MARK: - Weapons

    private func updateWeapons(dt: Float, refs: SceneRefs) {
        attackCooldown = max(0, attackCooldown - Double(dt))
        let cd = currentWeapon.cooldown
        let ready = min(1, 1 - attackCooldown / cd)
        if abs(ready - attackReady) > 0.03 || (ready >= 1 && attackReady < 1) {
            attackReady = ready
        }

        if attackQueued {
            attackQueued = false
            if attackCooldown <= 0 {
                fire(refs)
                attackCooldown = currentWeapon.cooldown
                attackAnim = 1
            }
        }

        attackAnim = max(0, attackAnim - dt * 4)
        let swing = sinf(attackAnim * .pi)
        refs.rapier.position.z = -0.55 - swing * 0.7       // thrust forward
        refs.slingshot.position.z = -0.6 + swing * 0.25    // recoil back
    }

    private func cameraRay(_ refs: SceneRefs) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
        let t: float4x4
        if arMode, let camAnchor = cameraAnchor {
            // Device pose expressed in arena space (the scaled, anchored root).
            t = refs.root.transformMatrix(relativeTo: nil).inverse
                * camAnchor.transformMatrix(relativeTo: nil)
        } else {
            t = refs.camera.transformMatrix(relativeTo: nil)
        }
        let origin = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let direction = -SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        return (origin, simd_normalize(direction))
    }

    /// AR mode: the physical device *is* the player. Enemies that reach the
    /// phone bite the phone.
    private func syncArPlayer(_ refs: SceneRefs) {
        let (origin, _) = cameraRay(refs)
        playerPos = origin - SIMD3<Float>(0, 0.9, 0)
    }

    private func fire(_ refs: SceneRefs) {
        let (origin, direction) = cameraRay(refs)
        switch currentWeapon {
        case .rapier:
            // Generous cone, plus anything at point-blank range regardless
            // of angle.
            for unit in enemies where !unit.dead {
                let to = unit.center - origin
                let dist = simd_length(to)
                if dist < 2.0 || (dist < 4.5 && simd_dot(to / dist, direction) > 0.25) {
                    damage(unit, WeaponType.rapier.damage)
                }
            }
        case .slingshot:
            // Aim assist: if an enemy is within ~8 degrees of the crosshair,
            // snap the shot onto it.
            var aimDir = direction
            var bestDot = cosf(8 * .pi / 180)
            for unit in enemies where !unit.dead {
                let to = unit.center - origin
                let dist = simd_length(to)
                guard dist > 1 else { continue }
                let dot = simd_dot(to / dist, direction)
                if dot > bestDot {
                    bestDot = dot
                    aimDir = to / dist
                }
            }
            let pellet = DeskScene.makeProjectile()
            pellet.position = origin + aimDir * 0.9 + SIMD3<Float>(0, -0.1, 0)
            refs.dynamicRoot.addChild(pellet)
            projectiles.append(Projectile(entity: pellet, velocity: aimDir * 42, life: 2.5))
        }
    }

    private func updateProjectiles(dt: Float, refs: SceneRefs) {
        var survivors: [Projectile] = []
        for proj in projectiles {
            proj.life -= dt
            proj.velocity.y += -12 * dt
            var pos = proj.entity.position
            pos += proj.velocity * dt
            proj.entity.position = pos

            var remove = proj.life <= 0 || pos.y < -40
            if !remove {
                // Hit an enemy?
                for unit in enemies where !unit.dead {
                    if simd_distance(pos, unit.center) < unit.kind.radius + 0.9 {
                        damage(unit, WeaponType.slingshot.damage)
                        remove = true
                        break
                    }
                }
            }
            if !remove {
                // Hit the desk surface or furniture?
                if pos.y < 0.1 && abs(pos.x) < Config.deskHalfX && abs(pos.z) < Config.deskHalfZ {
                    remove = true
                } else {
                    for boxC in refs.colliders where boxC.contains(pos) {
                        remove = true
                        break
                    }
                }
            }
            if remove {
                proj.entity.removeFromParent()
            } else {
                survivors.append(proj)
            }
        }
        projectiles = survivors
    }

    // MARK: - Enemies

    private func updateEnemies(dt: Float, refs: SceneRefs) {
        let playerCenter = playerPos + SIMD3<Float>(0, 0.9, 0)

        for unit in enemies where !unit.dead {
            if unit.kind.flies {
                updateGlider(unit, dt: dt, refs: refs)
            } else {
                updateGroundEnemy(unit, dt: dt, refs: refs, playerCenter: playerCenter)
            }
            unit.entity.position = unit.pos
        }

        let killed = enemies.contains { $0.dead }
        if killed {
            enemies.removeAll { $0.dead }
        }
        syncEnemiesRemaining()
    }

    private func updateGlider(_ unit: EnemyUnit, dt: Float, refs: SceneRefs) {
        let toBeacon = refs.beaconPos - unit.pos
        let flat = SIMD3<Float>(toBeacon.x, 0, toBeacon.z)
        let flatDist = simd_length(flat)

        // Kamikaze: dive and explode on the beacon.
        if flatDist < 1.8 && abs(unit.pos.y - refs.beaconPos.y) < 2.5 {
            beaconHP -= 12
            lastDamagedAt = time
            kill(unit, awardScrap: false)
            return
        }

        let dir = flatDist > 0.01 ? flat / flatDist : SIMD3<Float>(0, 0, 1)
        unit.pos += dir * unit.kind.speed * dt
        let cruise: Float = 2.8 + sinf(Float(time) * 2 + unit.bobPhase) * 0.35
        let targetAlt: Float = flatDist < 6 ? max(refs.beaconPos.y, cruise - (6 - flatDist) * 0.35) : cruise
        unit.pos.y += (targetAlt - unit.pos.y) * min(1, dt * 3)
        faceDirection(unit, dir)
    }

    private func updateGroundEnemy(_ unit: EnemyUnit, dt: Float, refs: SceneRefs,
                                   playerCenter: SIMD3<Float>) {
        let stunned = time < unit.stunnedUntil

        // Hazard: converted mug spill slows and scalds ground units.
        var slowed = false
        if mugConverted, flatDistance(unit.pos, refs.mugPos) < Config.mugRadius {
            slowed = true
            damage(unit, Config.mugDPS * Double(dt))
            if unit.dead { return }
        }

        // Hazard: electrified tripwire zaps and stuns.
        if cableConverted, time >= unit.nextZapAllowed,
           pointToSegmentDistanceXZ(unit.pos, refs.cableA, refs.cableB) < 1.0,
           unit.pos.y < 1.5 {
            damage(unit, Config.cableDamage)
            if unit.dead { return }
            unit.stunnedUntil = time + Config.cableStun
            unit.nextZapAllowed = time + Config.cableRearmTime
        }

        if !stunned {
            // Swarmers harass the player when close; everything else beelines
            // for the Home Beacon.
            var target = refs.beaconPos
            if unit.kind == .swarmer, flatDistance(unit.pos, playerPos) < 8 {
                target = playerPos
            }

            let beaconDist = flatDistance(unit.pos, refs.beaconPos)
            if beaconDist < 2.2 && target.x == refs.beaconPos.x {
                // In gnawing range: stop and chew on the beacon.
                beaconHP -= unit.kind.beaconDPS * Double(dt)
            } else {
                let flat = SIMD3<Float>(target.x - unit.pos.x, 0, target.z - unit.pos.z)
                let dist = simd_length(flat)
                let dir = dist > 0.01 ? flat / dist : SIMD3<Float>(0, 0, 1)
                let speed = unit.kind.speed * (slowed ? Config.mugSlowFactor : 1)
                let step = dir * speed * dt

                let radius = unit.kind.radius
                let climb: Float = 1.25
                var moved = false
                let nx = unit.pos.x + step.x
                if !horizontalBlocked(x: nx, z: unit.pos.z, feetY: unit.pos.y,
                                      radius: radius, climb: climb, height: 1.5, refs: refs) {
                    unit.pos.x = nx
                    moved = true
                }
                let nz = unit.pos.z + step.z
                if !horizontalBlocked(x: unit.pos.x, z: nz, feetY: unit.pos.y,
                                      radius: radius, climb: climb, height: 1.5, refs: refs) {
                    unit.pos.z = nz
                    moved = true
                }
                if !moved {
                    // Fully wedged against furniture: sidestep perpendicular.
                    let side = SIMD3<Float>(-dir.z, 0, dir.x) * (unit.bobPhase > .pi ? 1 : -1)
                    let sx = unit.pos.x + side.x * speed * dt
                    let sz = unit.pos.z + side.z * speed * dt
                    if !horizontalBlocked(x: sx, z: sz, feetY: unit.pos.y,
                                          radius: radius, climb: climb, height: 1.5, refs: refs) {
                        unit.pos.x = sx
                        unit.pos.z = sz
                    }
                }
                faceDirection(unit, dir)
            }

            // Snap to terrain so crawlers climb up and over books and keyboards.
            unit.pos.y = max(0, groundHeight(x: unit.pos.x, z: unit.pos.z, feetY: unit.pos.y,
                                             radius: unit.kind.radius, climb: 1.3, refs: refs))
        }

        // Contact damage to the player.
        if unit.kind.playerDPS > 0, simd_distance(unit.center, playerCenter) < 1.6 {
            playerHP -= unit.kind.playerDPS * Double(dt)
            lastDamagedAt = time
        }
    }

    private func faceDirection(_ unit: EnemyUnit, _ dir: SIMD3<Float>) {
        guard simd_length_squared(dir) > 0.001 else { return }
        unit.entity.orientation = simd_quatf(angle: atan2f(-dir.x, -dir.z), axis: [0, 1, 0])
    }

    private func damage(_ unit: EnemyUnit, _ amount: Double) {
        guard !unit.dead else { return }
        unit.hp -= amount
        if unit.hp <= 0 {
            kill(unit, awardScrap: true)
        }
    }

    private func kill(_ unit: EnemyUnit, awardScrap: Bool) {
        guard !unit.dead else { return }
        unit.dead = true
        if awardScrap {
            scrap += unit.kind.scrapValue
        }
        unit.entity.removeFromParent()
    }

    private func nearestEnemy(to point: SIMD3<Float>, maxDist: Float) -> EnemyUnit? {
        var best: EnemyUnit?
        var bestDist = maxDist
        for unit in enemies where !unit.dead {
            let d = simd_distance(unit.center, point)
            if d < bestDist {
                bestDist = d
                best = unit
            }
        }
        return best
    }

    // MARK: - Defenses

    private func updateLampTurret(dt: Float, refs: SceneRefs) {
        guard lampConverted, let beam = lampBeam else { return }
        let head = refs.lampHead.position(relativeTo: nil) + SIMD3<Float>(0, -0.8, 0)
        if let target = nearestEnemy(to: head, maxDist: Config.lampRange) {
            let to = target.center - head
            let len = simd_length(to)
            beam.isEnabled = true
            beam.position = head + to / 2
            beam.orientation = simd_quatf(from: [0, 1, 0], to: to / len)
            beam.scale = [1, len, 1]
            lampSpotlight?.look(at: target.center, from: head, relativeTo: nil)
            damage(target, Config.lampDPS * Double(dt))
        } else {
            beam.isEnabled = false
        }
    }

    private func convertLamp(_ refs: SceneRefs) {
        lampConverted = true
        refs.lampBulb.model?.materials = [DeskScene.glow(UIColor.orange)]

        let spot = Entity()
        spot.position = refs.lampHead.position(relativeTo: nil)
        spot.components.set(SpotLightComponent(color: .orange, intensity: 80000,
                                               innerAngleInDegrees: 20,
                                               outerAngleInDegrees: 45,
                                               attenuationRadius: 50))
        refs.dynamicRoot.addChild(spot)
        lampSpotlight = spot

        let beam = DeskScene.makeLampBeam()
        refs.dynamicRoot.addChild(beam)
        lampBeam = beam
    }

    private func revertConversions(_ refs: SceneRefs) {
        if lampConverted, !originalBulbMaterials.isEmpty {
            refs.lampBulb.model?.materials = originalBulbMaterials
        }
        lampConverted = false
        mugConverted = false
        cableConverted = false
        lampBeam = nil
        lampSpotlight = nil
        for interactable in refs.interactables {
            interactable.converted = false
        }
    }

    // MARK: - Waves

    private func updateWaves(dt: Float, refs: SceneRefs) {
        switch waveState {
        case .idle:
            waveState = .countdown(4)
            showMessage("Wave 1 incoming — they climb up the desk legs!")

        case .countdown(var remaining):
            remaining -= Double(dt)
            let shown = max(1, Int(ceil(remaining)))
            if countdown != shown { countdown = shown }
            if remaining <= 0 {
                countdown = nil
                startWave(refs)
            } else {
                waveState = .countdown(remaining)
            }

        case .spawning(var queue, var nextIn):
            nextIn -= Double(dt)
            if nextIn <= 0, !queue.isEmpty {
                spawnEnemy(queue.removeFirst(), refs: refs)
                nextIn = 0.8
            }
            waveState = queue.isEmpty ? .active : .spawning(queue, nextIn)
            syncEnemiesRemaining()

        case .active:
            if enemies.isEmpty {
                scrap += Config.waveClearBonus
                if waveNumber >= Waves.all.count {
                    phase = .victory
                    message = nil
                    countdown = nil
                } else {
                    showMessage("Wave \(waveNumber) cleared! +\(Config.waveClearBonus) scrap. Convert more defenses!", duration: 5)
                    waveState = .countdown(8)
                }
            }
        }
    }

    private func startWave(_ refs: SceneRefs) {
        waveNumber += 1
        let spec = Waves.all[waveNumber - 1]
        var queue: [EnemyKind] = []
        queue.append(contentsOf: Array(repeating: EnemyKind.crawler, count: spec.crawlers))
        queue.append(contentsOf: Array(repeating: EnemyKind.glider, count: spec.gliders))
        queue.append(contentsOf: Array(repeating: EnemyKind.swarmer, count: spec.swarmers))
        queue.shuffle()
        waveState = .spawning(queue, 0.2)
        showMessage("Wave \(waveNumber) — defend the Home Beacon!")
    }

    private func spawnEnemy(_ kind: EnemyKind, refs: SceneRefs) {
        guard var pos = refs.spawnPoints.randomElement() else { return }
        pos.x += Float.random(in: -1.2...1.2)
        pos.z += Float.random(in: -0.8...0.8)
        if kind.flies {
            // Gliders launch from beyond the desk edge, already airborne.
            pos = SIMD3<Float>(pos.x * 1.25, 4.5, pos.z * 1.25)
        }
        let entity = DeskScene.makeEnemy(kind)
        entity.position = pos
        refs.dynamicRoot.addChild(entity)
        enemies.append(EnemyUnit(kind: kind, entity: entity, pos: pos))
    }

    private func syncEnemiesRemaining() {
        var pending = 0
        if case .spawning(let queue, _) = waveState {
            pending = queue.count
        }
        let total = enemies.count + pending
        if enemiesRemaining != total {
            enemiesRemaining = total
        }
    }

    // MARK: - Aiming at convertibles

    private func updateConvertAim(_ refs: SceneRefs) {
        let (origin, direction) = cameraRay(refs)
        var best: (Interactable, Float)?
        for interactable in refs.interactables where !interactable.converted {
            if let t = raySphereDistance(origin: origin, direction: direction,
                                         center: interactable.aimCenter,
                                         radius: interactable.aimRadius),
               t < 50 {
                if best == nil || t < best!.1 {
                    best = (interactable, t)
                }
            }
        }
        aimedInteractable = best?.0
        let newPrompt = best.map {
            ConvertPrompt(title: $0.0.title, cost: $0.0.cost, affordable: scrap >= $0.0.cost)
        }
        if convertPrompt != newPrompt {
            convertPrompt = newPrompt
        }
    }

    /// Animates the floating "convert me" pins over unconverted objects:
    /// bob, spin, and grow when the player is aiming at one.
    private func updateMarkers(_ refs: SceneRefs) {
        for interactable in refs.interactables {
            guard let marker = interactable.marker else { continue }
            let active = !interactable.converted
            if marker.isEnabled != active { marker.isEnabled = active }
            guard active else { continue }
            marker.position.y = interactable.markerBaseY + sinf(Float(time) * 2.5) * 0.35
            marker.orientation = simd_quatf(angle: Float(time) * 1.3, axis: [0, 1, 0])
            let scale: Float = aimedInteractable === interactable ? 1.6 : 1.0
            marker.scale = SIMD3<Float>(repeating: scale)
        }
    }

    // MARK: - Vitals, messaging, end states

    private func regenerate(dt: Float) {
        if time - lastDamagedAt > Config.regenDelay, playerHP > 0, playerHP < Config.playerMaxHP {
            playerHP = min(Config.playerMaxHP, playerHP + Config.regenRate * Double(dt))
        }
    }

    private func updateBeaconVisual(_ refs: SceneRefs) {
        let pulse = 1 + 0.08 * sinf(Float(time) * 3)
        refs.beaconOrb.scale = SIMD3<Float>(repeating: pulse)
    }

    private func showMessage(_ text: String, duration: Double = 3.5) {
        message = text
        messageExpiry = time + duration
    }

    private func expireMessage() {
        if message != nil, time > messageExpiry {
            message = nil
        }
    }

    private func checkEndConditions() {
        if beaconHP <= 0 {
            beaconHP = 0
            defeatReason = "The Home Beacon was destroyed."
            phase = .defeat
            message = nil
            countdown = nil
        } else if playerHP <= 0 {
            playerHP = 0
            defeatReason = "You were overrun at 2 inches tall."
            phase = .defeat
            message = nil
            countdown = nil
        }
    }

    private func resetPlayer(_ refs: SceneRefs) {
        playerPos = DeskScene.playerSpawn
        yaw = 0
        pitch = 0
        velY = 0
        onGround = true
        moveInput = .zero
        pendingLook = .zero
        refs.player.position = playerPos
        refs.player.orientation = simd_quatf(angle: 0, axis: [0, 1, 0])
        refs.pitch.orientation = simd_quatf(angle: 0, axis: [1, 0, 0])
    }
}
