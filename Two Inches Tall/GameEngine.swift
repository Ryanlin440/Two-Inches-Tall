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
    var verticalVel: Float = 0
    var knockback: SIMD3<Float> = .zero
    var stunnedUntil: Double = 0
    var nextZapAllowed: Double = 0
    var bobPhase: Float
    var dead = false
    var healthBar: Entity?
    var healthFill: ModelEntity?
    // Mandible pivots for the chewing animation (ants only).
    var mandibleL: Entity?
    var mandibleR: Entity?
    /// True on frames where the unit is actively biting the beacon or player.
    var chewing = false

    init(kind: EnemyKind, entity: Entity, pos: SIMD3<Float>) {
        self.kind = kind
        self.entity = entity
        self.pos = pos
        self.hp = kind.maxHP
        self.bobPhase = Float.random(in: 0...(2 * .pi))
    }

    var center: SIMD3<Float> { pos + SIMD3<Float>(0, kind.centerLift, 0) }
}

/// A defeated enemy tumbling off into oblivion.
final class Corpse {
    let entity: Entity
    var velocity: SIMD3<Float>
    let spinAxis: SIMD3<Float>
    let spinRate: Float
    let baseRotation: simd_quatf
    var age: Float = 0

    init(entity: Entity, velocity: SIMD3<Float>) {
        self.entity = entity
        self.velocity = velocity
        self.spinAxis = simd_normalize(SIMD3<Float>(Float.random(in: -1...1),
                                                    Float.random(in: 0.3...1),
                                                    Float.random(in: -1...1)))
        self.spinRate = Float.random(in: 4...9)
        self.baseRotation = entity.orientation
    }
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

/// A converted household defense the player can pick back up and redeploy:
/// the heat turret, the steam zone, and the shock tripwire.
final class DefenseDevice {
    enum Kind {
        case turret, steam, tripwire

        var title: String {
            switch self {
            case .turret: return "HEAT TURRET"
            case .steam: return "STEAM ZONE"
            case .tripwire: return "TRIPWIRE"
            }
        }

        /// Extra shrink while riding on the carry mount, so big footprints
        /// (the steam disc, the long wire) don't fill the screen.
        var carryScale: Float {
            switch self {
            case .turret: return 0.8
            case .steam: return 0.25
            case .tripwire: return 0.3
            }
        }
    }

    let kind: Kind
    var entity: Entity
    var pos: SIMD3<Float>
    // Tripwire endpoints (ground level).
    var endA: SIMD3<Float> = .zero
    var endB: SIMD3<Float> = .zero
    /// True while on the carry mount — the defense is inert until replaced.
    var held = false

    init(kind: Kind, entity: Entity, pos: SIMD3<Float>) {
        self.kind = kind
        self.entity = entity
        self.pos = pos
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
    /// Simulation freeze — set while the pause menu or crafting sheet is open.
    var paused = false
    /// Drives the in-game pause overlay (distinct from `paused`, which the
    /// crafting sheet also sets).
    var pauseMenuShown = false
    /// Endless mode: waves never stop and scale up forever.
    var endlessMode = false
    /// Bumped to tell the touch-control layer to drop a stuck joystick knob
    /// (e.g. when a modal steals the in-progress drag).
    var controlsResetToken = 0
    /// True once two weapon sticks are scavenged (observable so the hotbar
    /// can react).
    var dualUnlocked = false
    var playerHP: Double = Config.playerMaxHP
    var beaconHP: Double = Config.beaconMaxHP
    var scrap: Int = Config.startingScrap
    var waveNumber = 0
    var enemiesRemaining = 0
    var currentWeapon: WeaponType = .rapier
    var message: String?
    var countdown: Int?
    var convertPrompt: ConvertPrompt?
    /// Label for the pick-up/place button, nil when nothing is in reach.
    var pickupPrompt: String?
    var attackReady: Double = 1
    var defeatReason = ""
    /// 1 → 0 red-vignette intensity after taking damage (if damage FX are on).
    var damageFlash: Double = 0

    // Crafting
    var materials: [MaterialKind: Int] = [:]
    var stock: [UsableKind: Int] = [:]
    var hasSwatter = false
    var hasElectricSwatter = false

    /// AR tabletop mode: the arena is anchored to a real desk via ARKit plane
    /// detection and the physical device becomes the player — move the phone
    /// to aim, get low to fight at bug scale.
    var arMode = false
    /// True once ARKit has locked the arena onto a real surface.
    var arSurfaceFound = false
    /// Bumped to force SwiftUI to recreate the RealityView when switching modes.
    var sceneToken = 0
    /// Level chosen on the menu; the scene rebuilds when it changes.
    var level: LevelID = .desk
    /// When set, a player-scanned room is played instead of a built-in level.
    var selectedRoom: ScannedRoom?

    // Arena dimensions for the current level (movement bounds and minimap).
    @ObservationIgnored var arenaHalfX: Float = 22
    @ObservationIgnored var arenaHalfZ: Float = 12
    @ObservationIgnored private var builtLevel: LevelID?
    @ObservationIgnored private var builtRoomName: String?

    private var waveTable: [WaveSpec] {
        selectedRoom == nil ? Waves.table(for: level) : Waves.scanned
    }

    var totalWaves: Int { endlessMode ? Int.max : waveTable.count }

    /// Wave counter shown in the HUD — "3/5" for finite levels, "3 · ∞" endless.
    var waveLabel: String {
        endlessMode
            ? "Wave \(max(waveNumber, 1)) · ∞"
            : "Wave \(max(waveNumber, 1))/\(waveTable.count)"
    }

    // MARK: - Input (written by gesture handlers, read by the loop)

    @ObservationIgnored var moveInput: SIMD2<Float> = .zero
    @ObservationIgnored var pendingLook: SIMD2<Float> = .zero
    @ObservationIgnored var jumpQueued = false
    @ObservationIgnored var attackQueued = false

    // MARK: - Internal simulation state

    @ObservationIgnored private var refs: SceneRefs?
    @ObservationIgnored private var updateSub: EventSubscription?
    @ObservationIgnored private var enemies: [EnemyUnit] = []
    @ObservationIgnored private var projectiles: [Projectile] = []
    @ObservationIgnored private var corpses: [Corpse] = []

    // Minimap data (read by the HUD each frame via TimelineView).
    @ObservationIgnored var mapSnapshot = MapSnapshot()
    @ObservationIgnored var mapObstacles: [CGRect] = []

    // Camera feel
    @ObservationIgnored private var bobPhase: Float = 0
    @ObservationIgnored private var bobOffset: Float = 0
    @ObservationIgnored private var shakeTime: Float = 0
    @ObservationIgnored private var time: Double = 0
    @ObservationIgnored private var yaw: Float = 0
    @ObservationIgnored private var pitch: Float = 0
    @ObservationIgnored private var playerPos = DeskScene.playerSpawn
    @ObservationIgnored private var velY: Float = 0
    @ObservationIgnored private var onGround = true
    @ObservationIgnored private var attackCooldown: Double = 0
    @ObservationIgnored private var attackAnim: Float = 0
    @ObservationIgnored private var lastDamagedAt: Double = -100
    @ObservationIgnored private var beaconDamagedAt: Double = -100
    @ObservationIgnored private var beaconHurtVisual = false
    @ObservationIgnored private var messageExpiry: Double = 0
    @ObservationIgnored private var aimedInteractable: Interactable?

    // Crafting internals
    @ObservationIgnored private var materialDrops: [(kind: MaterialKind, entity: Entity)] = []
    @ObservationIgnored private var timedFX: [(entity: Entity, expiry: Double)] = []
    @ObservationIgnored private var decoyEntity: Entity?
    @ObservationIgnored private var decoyPos: SIMD3<Float> = .zero
    @ObservationIgnored private var decoyExpiry: Double = 0
    @ObservationIgnored private var traps: [(entity: Entity, pos: SIMD3<Float>, expiry: Double)] = []

    // Pickups & carrying
    @ObservationIgnored private var carried: PickupObject?
    @ObservationIgnored private var aimedPickup: PickupObject?
    @ObservationIgnored private var stickCount = 0
    // Lucky die: placing the die rolls it for a random boon.
    @ObservationIgnored private var dieRoll: (obj: PickupObject, until: Double, result: Int)?
    @ObservationIgnored private var nextDieRollAllowed: Double = 0
    /// Static furniture + currently-placed pickup colliders, kept in sync by
    /// rebuildColliders().
    @ObservationIgnored private var allColliders: [BoxCollider] = []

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

    // Conversion state: converted defenses are portable devices.
    @ObservationIgnored private var turretDevice: DefenseDevice?
    @ObservationIgnored private var steamDevice: DefenseDevice?
    @ObservationIgnored private var tripDevice: DefenseDevice?
    @ObservationIgnored private var carriedDevice: DefenseDevice?
    @ObservationIgnored private var aimedDevice: DefenseDevice?
    @ObservationIgnored private var lampBeam: ModelEntity?
    @ObservationIgnored private var lampSpotlight: Entity?
    @ObservationIgnored private var originalBulbMaterials: [any RealityKit.Material] = []

    private var devices: [DefenseDevice] {
        [turretDevice, steamDevice, tripDevice].compactMap { $0 }
    }

    // MARK: - Scene setup

    func build(content: inout RealityViewCameraContent) {
        let refs = DeskScene.build(level: level, scanned: selectedRoom, includeEnvironment: !arMode)
        self.refs = refs
        builtLevel = level
        builtRoomName = selectedRoom?.name
        arenaHalfX = DeskScene.layout.halfX
        arenaHalfZ = DeskScene.layout.halfZ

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
            for handheld in [refs.rapier, refs.slingshot, refs.dualSticks,
                             refs.swatter, refs.electricSwatter, refs.carryMount] {
                handheld.removeFromParent()
                weaponRig.addChild(handheld)
            }
        } else {
            content.camera = .virtual
            cameraAnchor = nil
            surfaceAnchor = nil
            spatialSession = nil
            content.add(refs.root)
        }

        originalBulbMaterials = refs.lampBulb.model?.materials ?? []
        rebuildColliders(refs)
        resetPlayer(refs)
        updateSub = content.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.update(deltaTime: Float(event.deltaTime))
        }
        if pendingAutoStart {
            pendingAutoStart = false
            startGame()
        }
    }

    /// Entry point from the menu: rebuilds the scene if the mode, level, or
    /// scanned room changed.
    func launch(ar: Bool) {
        if ar != arMode || level != builtLevel || selectedRoom?.name != builtRoomName || refs == nil {
            arMode = ar
            pendingAutoStart = true
            sceneToken += 1
        } else {
            startGame()
        }
    }

    private var bestWaveKey: String {
        selectedRoom?.bestWaveKey ?? level.bestWaveKey
    }

    func bestWave(for level: LevelID) -> Int {
        UserDefaults.standard.integer(forKey: level.bestWaveKey)
    }

    func bestWave(forRoom room: ScannedRoom) -> Int {
        UserDefaults.standard.integer(forKey: room.bestWaveKey)
    }

    private func recordBestWave(_ cleared: Int) {
        if cleared > UserDefaults.standard.integer(forKey: bestWaveKey) {
            UserDefaults.standard.set(cleared, forKey: bestWaveKey)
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
        corpses.removeAll()
        revertConversions(refs)

        playerHP = Config.playerMaxHP
        beaconHP = Config.beaconMaxHP
        scrap = Config.startingScrap
        waveNumber = 0
        enemiesRemaining = 0
        currentWeapon = .rapier
        refs.rapier.isEnabled = true
        refs.slingshot.isEnabled = false
        refs.dualSticks.isEnabled = false
        refs.swatter.isEnabled = false
        refs.electricSwatter.isEnabled = false
        resetPickups(refs)
        resetCrafting(refs)
        attackCooldown = 0
        attackAnim = 0
        lastDamagedAt = -100
        waveState = .idle
        countdown = nil
        convertPrompt = nil
        paused = false
        pauseMenuShown = false
        resetPlayer(refs)

        phase = .playing
        if arMode {
            showMessage("Point at a desk or table to place the battlefield — then get low and defend the beacon!", duration: 7)
        } else {
            showMessage("Defend the beacon! Aim at the mug, lamp, or cable and CONVERT them.", duration: 6)
        }
    }

    /// Weapons currently available to equip, in hotbar order.
    var availableWeapons: [WeaponType] {
        var list: [WeaponType] = [.rapier, .slingshot]
        if dualUnlocked { list.append(.dualSticks) }
        if hasElectricSwatter {
            list.append(.electricSwatter)
        } else if hasSwatter {
            list.append(.swatter)
        }
        return list
    }

    func swapWeapon() {
        let cycle = availableWeapons
        let index = cycle.firstIndex(of: currentWeapon) ?? 0
        selectWeapon(cycle[(index + 1) % cycle.count])
    }

    /// Hotbar tap: equip a specific weapon directly.
    func selectWeapon(_ type: WeaponType) {
        guard phase == .playing, let refs, availableWeapons.contains(type) else { return }
        currentWeapon = type
        refs.rapier.isEnabled = type == .rapier
        refs.slingshot.isEnabled = type == .slingshot
        refs.dualSticks.isEnabled = type == .dualSticks
        refs.swatter.isEnabled = type == .swatter
        refs.electricSwatter.isEnabled = type == .electricSwatter
        attackCooldown = min(attackCooldown, 0.2)
    }

    /// Freeze/unfreeze the simulation (pause menu or crafting sheet). Pausing
    /// also clears input so a drag interrupted by the modal doesn't stick.
    func setPaused(_ p: Bool) {
        guard phase == .playing else { return }
        paused = p
        if p {
            moveInput = .zero
            pendingLook = .zero
            attackQueued = false
            jumpQueued = false
            controlsResetToken += 1
        }
    }

    /// Leave the current run and return to the main menu.
    func quitToMenu() {
        paused = false
        pauseMenuShown = false
        phase = .menu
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
            ghost(refs.lampEntity)
            showMessage("Heat turret built from the lamp — pick it up to redeploy it anywhere!")
        case .mug:
            let steam = DeskScene.makeSteamZone()
            steam.position = refs.mugPos
            refs.dynamicRoot.addChild(steam)
            steamDevice = DefenseDevice(kind: .steam, entity: steam, pos: refs.mugPos)
            ghost(refs.mugEntity)
            showMessage("Mug tipped — scalding spill slows and burns crawlers! Pick it up to move it.")
        case .cable:
            let wire = DeskScene.makeTripwire(from: refs.cableA, to: refs.cableB)
            refs.dynamicRoot.addChild(wire)
            let device = DefenseDevice(kind: .tripwire, entity: wire,
                                       pos: (refs.cableA + refs.cableB) / 2)
            device.endA = refs.cableA
            device.endB = refs.cableB
            tripDevice = device
            ghost(refs.cableEntity)
            showMessage("Cable electrified — tripwire armed! Pick it up to redeploy it.")
        }
        convertPrompt = nil
        aimedInteractable = nil
    }

    // MARK: - Per-frame update

    private func update(deltaTime: Float) {
        let dt = min(deltaTime, 1.0 / 20.0)
        guard let refs else { return }

        // Paused: keep rendering the beacon's idle pulse but advance nothing.
        if phase == .playing && paused {
            updateBeaconVisual(refs)
            return
        }

        time += Double(dt)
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
        updateCorpses(dt: dt)
        updateCraftingWorld(dt: dt, refs: refs)
        updateLampTurret(dt: dt, refs: refs)
        updateWaves(dt: dt, refs: refs)
        updateConvertAim(refs)
        updatePickupAim(refs)
        autoScavengeSticks(refs)
        updateDieRoll(refs)
        updateMarkers(refs)
        updateMapSnapshot(refs)
        regenerate(dt: dt)
        if damageFlash > 0 {
            damageFlash = max(0, damageFlash - Double(dt) * 2.2)
        }
        expireMessage()
        checkEndConditions()
    }

    // MARK: - Player damage & feel

    private var walkBobEnabled: Bool {
        UserDefaults.standard.object(forKey: GameSettings.walkBobKey) == nil
            ? true : UserDefaults.standard.bool(forKey: GameSettings.walkBobKey)
    }

    private var damageEffectsEnabled: Bool {
        UserDefaults.standard.object(forKey: GameSettings.damageEffectsKey) == nil
            ? true : UserDefaults.standard.bool(forKey: GameSettings.damageEffectsKey)
    }

    private func hurtPlayer(_ amount: Double) {
        playerHP -= amount
        lastDamagedAt = time
        if damageEffectsEnabled {
            damageFlash = 1
            shakeTime = 0.35
        }
    }

    private func damageBeacon(_ amount: Double) {
        beaconHP -= amount
        beaconDamagedAt = time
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
        // Auto-sprint: pushing the stick to its edge breaks into a run.
        let sprinting = mag > 0.92

        let forward = SIMD3<Float>(-sinf(yaw), 0, -cosf(yaw))
        let right = SIMD3<Float>(cosf(yaw), 0, -sinf(yaw))
        let speed: Float = sprinting ? Config.sprintSpeed : Config.walkSpeed
        let delta = (forward * input.y + right * input.x) * speed * dt
        let climb: Float = onGround ? Config.stepHeight : 0.2

        var p = playerPos
        let oldFeet = playerPos.y
        // Escape valve: if we're already wedged *inside* a solid (e.g. an
        // eraser dropped on top of us), suspend collision so we can walk free
        // instead of being trapped with every direction blocked.
        let stuck = horizontalBlocked(x: p.x, z: p.z, feetY: oldFeet,
                                      radius: Config.playerRadius * 0.4,
                                      climb: climb, height: Config.playerHeight, refs: refs)
        let nx = p.x + delta.x
        if stuck || !horizontalBlocked(x: nx, z: p.z, feetY: oldFeet, radius: Config.playerRadius,
                              climb: climb, height: Config.playerHeight, refs: refs) {
            p.x = nx
        }
        let nz = p.z + delta.z
        if stuck || !horizontalBlocked(x: p.x, z: nz, feetY: oldFeet, radius: Config.playerRadius,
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
            hurtPlayer(Config.fallDamage)
            showMessage("You fell off the desk! Climbed back up the charging cable.")
        }

        playerPos = p
        refs.player.position = p

        // Head bob while walking + impact shake, applied to the camera pivot.
        let moving = simd_length(delta) > 0.0005 && onGround
        if moving && walkBobEnabled {
            bobPhase += dt * (sprinting ? 11 : 7.5)
        }
        let bobTarget: Float = (moving && walkBobEnabled)
            ? sinf(bobPhase) * (sprinting ? 0.09 : 0.05) : 0
        bobOffset += (bobTarget - bobOffset) * min(1, dt * 12)
        var shakeX: Float = 0
        var shakeY: Float = 0
        if shakeTime > 0 {
            shakeTime -= dt
            let amp = max(0, shakeTime) * 0.3
            shakeX = sinf(Float(time) * 70) * amp
            shakeY = cosf(Float(time) * 61) * amp
        }
        refs.pitch.position = [shakeX, Config.eyeHeight + bobOffset + shakeY, 0]
    }

    private func horizontalBlocked(x: Float, z: Float, feetY: Float, radius: Float,
                                   climb: Float, height: Float, refs: SceneRefs) -> Bool {
        for boxC in allColliders where boxC.overlapsXZ(x: x, z: z, radius: radius) {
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
        if abs(x) <= arenaHalfX + radius * 0.5,
           abs(z) <= arenaHalfZ + radius * 0.5 {
            ground = 0
        }
        for boxC in allColliders where boxC.overlapsXZ(x: x, z: z, radius: radius * 0.8) {
            let top = boxC.maxPt.y
            if top <= feetY + climb, top > ground {
                ground = top
            }
        }
        return ground
    }

    // MARK: - Pickups & carrying

    /// Rebuilds the combined collision list (furniture + placed pickups) and
    /// the minimap footprints.
    private func rebuildColliders(_ refs: SceneRefs) {
        allColliders = refs.colliders + refs.pickups.compactMap { $0.collider }
        mapObstacles = allColliders.map { box in
            CGRect(x: CGFloat(box.minPt.x), y: CGFloat(box.minPt.z),
                   width: CGFloat(box.maxPt.x - box.minPt.x),
                   height: CGFloat(box.maxPt.z - box.minPt.z))
        }
    }

    private func resetPickups(_ refs: SceneRefs) {
        carried = nil
        stickCount = 0
        dualUnlocked = false
        pickupPrompt = nil
        dieRoll = nil
        nextDieRollAllowed = 0
        for obj in refs.pickups {
            obj.heldOrConsumed = false
            obj.entity.removeFromParent()
            refs.root.addChild(obj.entity)
            obj.entity.position = obj.homePosition
            obj.entity.orientation = obj.homeOrientation
            obj.entity.isEnabled = true
            let size = obj.colliderSize
            obj.collider = BoxCollider(center: obj.homePosition + SIMD3<Float>(0, size.y / 2, 0),
                                       size: size)
        }
        rebuildColliders(refs)
    }

    /// Single button handles both: place what you're carrying, or grab what
    /// you're aiming at (defense devices or loose desk objects).
    func interactPickup() {
        guard phase == .playing, let refs else { return }
        if carriedDevice != nil {
            placeDevice(refs)
        } else if carried != nil {
            placeCarried(refs)
        } else if let device = aimedDevice {
            pickUpDevice(device, refs: refs)
        } else if let target = aimedPickup {
            pickUp(target, refs: refs)
        }
    }

    private func pickUpDevice(_ device: DefenseDevice, refs: SceneRefs) {
        device.held = true
        carriedDevice = device
        aimedDevice = nil
        device.entity.removeFromParent()
        refs.carryMount.addChild(device.entity)
        device.entity.position = .zero
        device.entity.orientation = simd_quatf(angle: 0, axis: [0, 1, 0])
        device.entity.scale = SIMD3<Float>(repeating: device.kind.carryScale)
        showMessage("Carrying the \(device.kind.title.lowercased()) — tap PLACE to redeploy it.")
    }

    private func placeDevice(_ refs: SceneRefs) {
        guard let device = carriedDevice else { return }
        let target = placementSpot(refs)
        device.entity.removeFromParent()
        device.entity.scale = .one
        if device.kind == .tripwire {
            // Lay the wire across the player's view, clamped to the desk.
            let (_, dir) = cameraRay(refs)
            let flatLen = simd_length(SIMD2<Float>(dir.x, dir.z))
            let flatDir = flatLen > 0.01 ? SIMD3<Float>(dir.x / flatLen, 0, dir.z / flatLen)
                                         : SIMD3<Float>(0, 0, -1)
            let perp = SIMD3<Float>(-flatDir.z, 0, flatDir.x)
            let halfLen = max(3, simd_distance(device.endA, device.endB) / 2)
            var a = target - perp * halfLen
            var b = target + perp * halfLen
            a.x = max(-arenaHalfX + 0.5, min(arenaHalfX - 0.5, a.x))
            a.z = max(-arenaHalfZ + 0.5, min(arenaHalfZ - 0.5, a.z))
            b.x = max(-arenaHalfX + 0.5, min(arenaHalfX - 0.5, b.x))
            b.z = max(-arenaHalfZ + 0.5, min(arenaHalfZ - 0.5, b.z))
            a.y = target.y
            b.y = target.y
            let wire = DeskScene.makeTripwire(from: a, to: b)
            refs.dynamicRoot.addChild(wire)
            device.entity = wire
            device.endA = a
            device.endB = b
        } else {
            refs.dynamicRoot.addChild(device.entity)
            device.entity.position = target
        }
        device.pos = target
        device.held = false
        carriedDevice = nil
    }

    private func pickUp(_ obj: PickupObject, refs: SceneRefs) {
        obj.heldOrConsumed = true
        obj.collider = nil
        if obj.kind.isWeaponStick {
            // Pens and pencils are scavenged as dual-wield weapon parts.
            obj.entity.removeFromParent()
            stickCount += 1
            if stickCount >= 2 {
                dualUnlocked = true
                showMessage("DUAL WIELD unlocked — tap it in the hotbar to fight with pen & pencil!", duration: 5)
            } else {
                showMessage("\(obj.kind.title) scavenged! Find one more pen or pencil to dual-wield.", duration: 5)
            }
        } else {
            carried = obj
            obj.entity.removeFromParent()
            refs.carryMount.addChild(obj.entity)
            obj.entity.position = .zero
            obj.entity.orientation = simd_quatf(angle: 0, axis: [0, 1, 0])
            if obj.kind == .die {
                showMessage("Carrying the die — tap PLACE to roll it for a lucky boon!")
            } else {
                showMessage("Carrying the \(obj.kind.title.lowercased()) — tap PLACE to drop it as a barricade.")
            }
        }
        rebuildColliders(refs)
    }

    private func placeCarried(_ refs: SceneRefs) {
        guard let obj = carried else { return }
        let (origin, dir) = cameraRay(refs)
        let flatLen = simd_length(SIMD2<Float>(dir.x, dir.z))
        let flatDir = flatLen > 0.01 ? SIMD3<Float>(dir.x / flatLen, 0, dir.z / flatLen) : SIMD3<Float>(0, 0, -1)
        let base = arMode ? origin : playerPos
        var target = base + flatDir * 3.5
        target.x = max(-arenaHalfX + 1.2, min(arenaHalfX - 1.2, target.x))
        target.z = max(-arenaHalfZ + 1.0, min(arenaHalfZ - 1.0, target.z))
        let ground = max(0, groundHeight(x: target.x, z: target.z, feetY: 50,
                                         radius: 0.8, climb: 100, refs: refs))

        obj.entity.removeFromParent()
        refs.root.addChild(obj.entity)
        obj.entity.position = [target.x, ground, target.z]
        obj.entity.orientation = obj.homeOrientation
        let size = obj.colliderSize
        obj.collider = BoxCollider(center: [target.x, ground + size.y / 2, target.z], size: size)
        obj.heldOrConsumed = false
        carried = nil
        rebuildColliders(refs)
        if obj.kind == .die { startDieRoll(obj) }
    }

    // MARK: - Lucky die

    private func startDieRoll(_ obj: PickupObject) {
        guard time >= nextDieRollAllowed else {
            showMessage("The die's luck is spent — give it a moment to recharge.")
            return
        }
        nextDieRollAllowed = time + 15
        dieRoll = (obj, time + 1.1, Int.random(in: 1...6))
        showMessage("The die is rolling…", duration: 1.2)
    }

    private func updateDieRoll(_ refs: SceneRefs) {
        guard let roll = dieRoll else { return }
        // Picked back up mid-roll: cancel without paying out.
        if roll.obj.heldOrConsumed {
            dieRoll = nil
            return
        }
        if time < roll.until {
            roll.obj.entity.orientation = simd_quatf(angle: Float(time) * 14,
                                                     axis: simd_normalize([1, 0.6, 0.3]))
        } else {
            roll.obj.entity.orientation = roll.obj.homeOrientation
            applyDieResult(roll.result, at: roll.obj.entity.position, refs: refs)
            dieRoll = nil
        }
    }

    private func applyDieResult(_ result: Int, at pos: SIMD3<Float>, refs: SceneRefs) {
        switch result {
        case 1:
            showMessage("Rolled a 1 — snake eye. Nothing happens.", duration: 4)
        case 2:
            scrap += 15
            showMessage("Rolled a 2 — the die coughs up +15 scrap!", duration: 4)
        case 3:
            playerHP = min(Config.playerMaxHP, playerHP + 25)
            showMessage("Rolled a 3 — lucky patch-up, +25 HP!", duration: 4)
        case 4:
            beaconHP = min(Config.beaconMaxHP, beaconHP + 20)
            showMessage("Rolled a 4 — the beacon mends, +20 beacon HP!", duration: 4)
        case 5:
            for _ in 0..<2 {
                let offset = SIMD3<Float>(Float.random(in: -1.5...1.5), 0, Float.random(in: -1.5...1.5))
                var spot = pos + offset
                spot.x = max(-arenaHalfX + 1, min(arenaHalfX - 1, spot.x))
                spot.z = max(-arenaHalfZ + 1, min(arenaHalfZ - 1, spot.z))
                spawnMaterial(MaterialKind.allCases.randomElement()!, at: spot, refs: refs)
            }
            showMessage("Rolled a 5 — crafting materials tumble out!", duration: 4)
        default:
            for unit in enemies where !unit.dead {
                damage(unit, 35, impulseFrom: pos)
            }
            shakeTime = 0.3
            showMessage("ROLLED A 6 — a shockwave of luck slams every enemy!", duration: 4)
        }
    }

    private func updatePickupAim(_ refs: SceneRefs) {
        var label: String?
        if let carriedDevice {
            label = "PLACE \(carriedDevice.kind.title)"
            aimedPickup = nil
            aimedDevice = nil
        } else if let carried {
            label = "PLACE \(carried.kind.title.uppercased())"
            aimedDevice = nil
        } else {
            let (origin, dir) = cameraRay(refs)
            var bestPickup: (PickupObject, Float)?
            // Weapon sticks are excluded: they auto-scavenge on walk-over.
            for obj in refs.pickups where !obj.heldOrConsumed && !obj.kind.isWeaponStick {
                let center = obj.entity.position + SIMD3<Float>(0, 0.8, 0)
                guard flatDistance(origin, obj.entity.position) < 14 else { continue }
                if let t = raySphereDistance(origin: origin, direction: dir,
                                             center: center, radius: 2.4), t < 16 {
                    if bestPickup == nil || t < bestPickup!.1 { bestPickup = (obj, t) }
                }
            }
            // Deployed defenses can be grabbed and repositioned too.
            var bestDevice: (DefenseDevice, Float)?
            for device in devices where !device.held {
                guard flatDistance(origin, device.pos) < 14 else { continue }
                if let t = raySphereDistance(origin: origin, direction: dir,
                                             center: device.pos + SIMD3<Float>(0, 1.2, 0),
                                             radius: 3.0), t < 16 {
                    if bestDevice == nil || t < bestDevice!.1 { bestDevice = (device, t) }
                }
            }
            if let (device, deviceT) = bestDevice,
               bestPickup == nil || deviceT < bestPickup!.1 {
                aimedDevice = device
                aimedPickup = nil
                label = "PICK UP \(device.kind.title)"
            } else {
                aimedDevice = nil
                aimedPickup = bestPickup?.0
                if let obj = bestPickup?.0 {
                    label = "PICK UP \(obj.kind.title.uppercased())"
                }
            }
        }
        if pickupPrompt != label {
            pickupPrompt = label
        }
    }

    /// Pens and pencils are grabbed just by walking over them — no prompt.
    private func autoScavengeSticks(_ refs: SceneRefs) {
        let reach: Float = arMode ? 3.0 : 2.2
        for obj in refs.pickups where obj.kind.isWeaponStick && !obj.heldOrConsumed {
            if flatDistance(obj.entity.position, playerPos) < reach {
                pickUp(obj, refs: refs)
            }
        }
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

        attackAnim = max(0, attackAnim - dt * (currentWeapon == .dualSticks ? 8 : 4))
        let swing = sinf(attackAnim * .pi)
        refs.rapier.position.z = -0.55 - swing * 0.7       // thrust forward
        refs.slingshot.position.z = -0.6 + swing * 0.25    // recoil back
        refs.dualSticks.position.z = -0.5 - swing * 0.5    // quick jabs
        // Swatters smack down and across in a big arc.
        let slap = simd_quatf(angle: -swing * 1.1, axis: [1, 0, 0])
            * simd_quatf(angle: swing * 0.6, axis: [0, 1, 0])
        for swatter in [refs.swatter, refs.electricSwatter] {
            swatter.orientation = slap
            swatter.position.z = -0.5 - swing * 0.35
        }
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
                    // Shove survivors back; killed enemies get launched.
                    unit.knockback += direction * 5
                    damage(unit, WeaponType.rapier.damage, impulseFrom: origin)
                }
            }
        case .dualSticks:
            // Rapid twin jabs: shorter reach than the rapier but a generous
            // cone and relentless cadence.
            for unit in enemies where !unit.dead {
                let to = unit.center - origin
                let dist = simd_length(to)
                if dist < 1.8 || (dist < 3.9 && simd_dot(to / dist, direction) > 0.3) {
                    unit.knockback += direction * 3
                    damage(unit, WeaponType.dualSticks.damage, impulseFrom: origin)
                }
            }
        case .swatter, .electricSwatter:
            // Huge sweeping arc with brutal knockback. The electric variant
            // stuns and chains to a nearby enemy.
            let electric = currentWeapon == .electricSwatter
            spawnSwatShock(electric: electric, refs: refs, origin: origin, direction: direction)
            var victims: [EnemyUnit] = []
            for unit in enemies where !unit.dead {
                let to = unit.center - origin
                let dist = simd_length(to)
                if dist < 2.2 || (dist < 5.2 && simd_dot(to / dist, direction) > 0.1) {
                    victims.append(unit)
                }
            }
            for unit in victims {
                unit.knockback += direction * 9
                if electric { unit.stunnedUntil = time + 1.0 }
                damage(unit, currentWeapon.damage, impulseFrom: origin)
                if electric,
                   let chained = enemies.filter({ !$0.dead && $0 !== unit }).min(by: {
                       simd_distance($0.center, unit.center) < simd_distance($1.center, unit.center)
                   }),
                   simd_distance(chained.center, unit.center) < 5 {
                    chained.stunnedUntil = time + 0.8
                    damage(chained, 30, impulseFrom: unit.center)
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
                        unit.knockback += simd_normalize(proj.velocity) * 4
                        damage(unit, WeaponType.slingshot.damage, impulseFrom: pos)
                        remove = true
                        break
                    }
                }
            }
            if !remove {
                // Hit the desk surface or furniture?
                if pos.y < 0.1 && abs(pos.x) < arenaHalfX && abs(pos.z) < arenaHalfZ {
                    remove = true
                } else {
                    for boxC in allColliders where boxC.contains(pos) {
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

        let camPos = cameraRay(refs).origin
        for unit in enemies where !unit.dead {
            if unit.kind.flies {
                updateGlider(unit, dt: dt, refs: refs)
            } else {
                updateGroundEnemy(unit, dt: dt, refs: refs, playerCenter: playerCenter)
            }
            guard !unit.dead else { continue }
            unit.entity.position = unit.pos
            updateMandibles(unit)
            updateHealthBar(unit, camPos: camPos)
        }

        let killed = enemies.contains { $0.dead }
        if killed {
            enemies.removeAll { $0.dead }
        }
        syncEnemiesRemaining()
    }

    private func updateGlider(_ unit: EnemyUnit, dt: Float, refs: SceneRefs) {
        // Decoy lure: gliders dive at the fake beacon and waste their payload.
        let targetPos = decoyActive ? decoyPos : refs.beaconPos
        let toBeacon = targetPos - unit.pos
        let flat = SIMD3<Float>(toBeacon.x, 0, toBeacon.z)
        let flatDist = simd_length(flat)

        // Kamikaze: dive and explode on the (possibly fake) beacon.
        if flatDist < 1.8 && abs(unit.pos.y - targetPos.y) < 2.5 {
            if !decoyActive {
                damageBeacon(12)
                lastDamagedAt = time
            }
            kill(unit, awardScrap: false, impulse: [Float.random(in: -3...3), 5, Float.random(in: -3...3)])
            return
        }

        let dir = flatDist > 0.01 ? flat / flatDist : SIMD3<Float>(0, 0, 1)
        unit.pos += dir * unit.kind.speed * dt

        // Knockback (slingshot hits shove gliders off course).
        if simd_length_squared(unit.knockback) > 0.001 {
            unit.pos += unit.knockback * dt
            unit.knockback *= max(0, 1 - dt * 4)
        }

        // Smooth glide: gentle bob at cruise, and a capped descent rate when
        // diving at the beacon — no more instant altitude snaps.
        let cruise: Float = 2.8 + sinf(Float(time) * 2 + unit.bobPhase) * 0.35
        let targetAlt: Float = flatDist < 6 ? max(refs.beaconPos.y, cruise - (6 - flatDist) * 0.35) : cruise
        let maxClimb: Float = 1.2 * dt
        let maxDescent: Float = 1.6 * dt
        unit.pos.y += max(-maxDescent, min(maxClimb, targetAlt - unit.pos.y))

        // Bank into the glide: pitch follows the vertical rate.
        let heading = simd_quatf(angle: atan2f(-dir.x, -dir.z), axis: [0, 1, 0])
        let dive = simd_quatf(angle: (targetAlt < unit.pos.y - 0.1) ? 0.25 : -0.05, axis: [1, 0, 0])
        unit.entity.orientation = heading * dive
    }

    private func updateGroundEnemy(_ unit: EnemyUnit, dt: Float, refs: SceneRefs,
                                   playerCenter: SIMD3<Float>) {
        let stunned = time < unit.stunnedUntil
        unit.chewing = false

        // Hazard: the steam zone slows and scalds ground units.
        var slowed = false
        if let steam = steamDevice, !steam.held,
           flatDistance(unit.pos, steam.pos) < Config.mugRadius {
            slowed = true
            damage(unit, Config.mugDPS * Double(dt))
            if unit.dead { return }
        }

        // Hazard: electrified tripwire zaps and stuns.
        if let trip = tripDevice, !trip.held, time >= unit.nextZapAllowed,
           pointToSegmentDistanceXZ(unit.pos, trip.endA, trip.endB) < 1.0,
           unit.pos.y < 1.5 {
            damage(unit, Config.cableDamage)
            if unit.dead { return }
            unit.stunnedUntil = time + Config.cableStun
            unit.nextZapAllowed = time + Config.cableRearmTime
        }

        if !stunned {
            // Target priority: fake beacon decoy > player (swarmers only) >
            // the real Home Beacon.
            var target = refs.beaconPos
            var gnawsBeacon = true
            if decoyActive {
                target = decoyPos
                gnawsBeacon = false
            } else if unit.kind == .swarmer, flatDistance(unit.pos, playerPos) < 8 {
                target = playerPos
                gnawsBeacon = false
            }

            let targetDist = flatDistance(unit.pos, target)
            if targetDist < 2.2 && gnawsBeacon {
                // In gnawing range: stop and chew on the beacon.
                damageBeacon(unit.kind.beaconDPS * Double(dt))
                unit.chewing = true
            } else if targetDist < 2.0 && decoyActive {
                // Mesmerized by the fake beacon: mill around it harmlessly.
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

            // Knockback from hits, decaying quickly.
            if simd_length_squared(unit.knockback) > 0.001 {
                unit.pos.x += unit.knockback.x * dt
                unit.pos.z += unit.knockback.z * dt
                unit.knockback *= max(0, 1 - dt * 5)
            }

            // Terrain: climb up within step reach, otherwise fall with gravity
            // (including straight off the desk edge).
            let ground = groundHeight(x: unit.pos.x, z: unit.pos.z, feetY: unit.pos.y,
                                      radius: unit.kind.radius, climb: 1.3, refs: refs)
            if unit.pos.y > ground + 0.05 || ground <= -500 {
                unit.verticalVel += Config.gravity * dt
                unit.pos.y += unit.verticalVel * dt
                if ground > -500, unit.pos.y <= ground {
                    unit.pos.y = ground
                    unit.verticalVel = 0
                } else if unit.pos.y < -25 {
                    // Tumbled off the desk — still counts as a kill.
                    kill(unit, awardScrap: true, impulse: nil)
                    return
                }
            } else {
                unit.pos.y = ground
                unit.verticalVel = 0
            }
        }

        // Contact damage to the player.
        if unit.kind.playerDPS > 0, simd_distance(unit.center, playerCenter) < 1.6 {
            hurtPlayer(unit.kind.playerDPS * Double(dt))
            unit.chewing = true
        }
    }

    /// Chomping mandibles while an ant bites the beacon or the player.
    private func updateMandibles(_ unit: EnemyUnit) {
        guard let left = unit.mandibleL, let right = unit.mandibleR else { return }
        let open: Float = unit.chewing
            ? 0.2 + 0.4 * abs(sinf(Float(time) * 14 + unit.bobPhase)) : 0
        left.orientation = simd_quatf(angle: open, axis: [0, 1, 0])
        right.orientation = simd_quatf(angle: -open, axis: [0, 1, 0])
    }

    private func faceDirection(_ unit: EnemyUnit, _ dir: SIMD3<Float>) {
        guard simd_length_squared(dir) > 0.001 else { return }
        unit.entity.orientation = simd_quatf(angle: atan2f(-dir.x, -dir.z), axis: [0, 1, 0])
    }

    private func damage(_ unit: EnemyUnit, _ amount: Double, impulseFrom: SIMD3<Float>? = nil) {
        guard !unit.dead else { return }
        unit.hp -= amount
        if unit.hp <= 0 {
            var impulse: SIMD3<Float>?
            if let from = impulseFrom {
                let away = unit.center - from
                let flat = simd_length(SIMD3<Float>(away.x, 0, away.z))
                let dir = flat > 0.01 ? SIMD3<Float>(away.x / flat, 0, away.z / flat) : SIMD3<Float>(0, 0, -1)
                impulse = dir * Float.random(in: 4...7) + SIMD3<Float>(0, Float.random(in: 4...6), 0)
            }
            kill(unit, awardScrap: true, impulse: impulse)
        }
    }

    private func kill(_ unit: EnemyUnit, awardScrap: Bool, impulse: SIMD3<Float>?) {
        guard !unit.dead else { return }
        unit.dead = true
        if awardScrap {
            scrap += unit.kind.scrapValue
            // Chance to drop a crafting material where they fell.
            if let refs, Float.random(in: 0...1) < 0.4, abs(unit.pos.x) < arenaHalfX, abs(unit.pos.z) < arenaHalfZ {
                let drop: MaterialKind
                switch unit.kind {
                case .crawler: drop = [MaterialKind.metal, .rubber, .match].randomElement()!
                case .glider: drop = [MaterialKind.droplet, .fluff].randomElement()!
                case .swarmer: drop = [MaterialKind.fluff, .rubber].randomElement()!
                }
                spawnMaterial(drop, at: [unit.pos.x, max(0, unit.pos.y), unit.pos.z], refs: refs)
            }
        }
        unit.healthBar?.removeFromParent()
        // Launch the body into a tumble instead of blinking out of existence.
        corpses.append(Corpse(entity: unit.entity, velocity: impulse ?? [0, 1.5, 0]))
    }

    private func updateCorpses(dt: Float) {
        for corpse in corpses {
            corpse.age += dt
            corpse.velocity.y += Config.gravity * 0.7 * dt
            corpse.entity.position += corpse.velocity * dt
            corpse.entity.orientation = simd_quatf(angle: corpse.spinRate * corpse.age,
                                                   axis: corpse.spinAxis) * corpse.baseRotation
            if corpse.age > 1.2 {
                corpse.entity.removeFromParent()
            }
        }
        corpses.removeAll { $0.age > 1.2 }
    }

    /// Billboard health bar above a damaged enemy, always facing the camera.
    private func updateHealthBar(_ unit: EnemyUnit, camPos: SIMD3<Float>) {
        guard let bar = unit.healthBar, let fill = unit.healthFill else { return }
        let hurt = unit.hp < unit.kind.maxHP
        if bar.isEnabled != hurt { bar.isEnabled = hurt }
        guard hurt else { return }
        bar.position = unit.pos + SIMD3<Float>(0, unit.kind.centerLift * 2 + 0.9, 0)
        bar.orientation = simd_quatf(angle: atan2f(camPos.x - unit.pos.x, camPos.z - unit.pos.z),
                                     axis: [0, 1, 0])
        let frac = Float(max(0, unit.hp / unit.kind.maxHP))
        fill.scale = [frac, 1, 1]
        fill.position.x = -0.63 * (1 - frac)
    }

    private func updateMapSnapshot(_ refs: SceneRefs) {
        var snap = MapSnapshot()
        if arMode {
            let (origin, dir) = cameraRay(refs)
            snap.playerX = origin.x
            snap.playerZ = origin.z
            snap.playerYaw = atan2f(-dir.x, -dir.z)
        } else {
            snap.playerX = playerPos.x
            snap.playerZ = playerPos.z
            snap.playerYaw = yaw
        }
        snap.enemies = enemies.map {
            MapSnapshot.Dot(x: $0.pos.x, z: $0.pos.z,
                            flies: $0.kind.flies, small: $0.kind == .swarmer)
        }
        snap.pins = refs.interactables.filter { !$0.converted }
            .map { SIMD2($0.aimCenter.x, $0.aimCenter.z) }
        snap.beacon = SIMD2(refs.beaconPos.x, refs.beaconPos.z)
        mapSnapshot = snap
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
        guard let turret = turretDevice, let beam = lampBeam else { return }
        if turret.held {
            beam.isEnabled = false
            return
        }
        let head = turret.pos + SIMD3<Float>(0, 2.8, 0)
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
        refs.lampBulb.model?.materials = [DeskScene.glow(UIColor.orange)]

        // The conversion yields a portable mini-turret, deployed on the
        // ground just in front of the lamp's base.
        let basePos = DeskScene.lampBasePos
        let flat = simd_length(SIMD2<Float>(basePos.x, basePos.z))
        let toCenter = flat > 0.01 ? SIMD3<Float>(-basePos.x / flat, 0, -basePos.z / flat)
                                   : SIMD3<Float>(0, 0, 1)
        var spot = basePos + toCenter * 4.5
        spot.x = max(-arenaHalfX + 1.5, min(arenaHalfX - 1.5, spot.x))
        spot.z = max(-arenaHalfZ + 1.2, min(arenaHalfZ - 1.2, spot.z))
        spot.y = max(0, groundHeight(x: spot.x, z: spot.z, feetY: 50, radius: 0.8, climb: 100, refs: refs))
        let turret = DeskScene.makeTurretDevice()
        turret.position = spot
        refs.dynamicRoot.addChild(turret)
        turretDevice = DefenseDevice(kind: .turret, entity: turret, pos: spot)

        let spotlight = Entity()
        spotlight.components.set(SpotLightComponent(color: .orange, intensity: 80000,
                                                    innerAngleInDegrees: 20,
                                                    outerAngleInDegrees: 45,
                                                    attenuationRadius: 50))
        refs.dynamicRoot.addChild(spotlight)
        lampSpotlight = spotlight

        let beam = DeskScene.makeLampBeam()
        refs.dynamicRoot.addChild(beam)
        lampBeam = beam
    }

    /// Makes a converted original object translucent, so the leftover mug /
    /// lamp / cable reads as "already repurposed" once its defense is carried
    /// off, rather than appearing as a solid duplicate.
    private func ghost(_ entity: Entity) {
        entity.components.set(OpacityComponent(opacity: 0.22))
    }

    private func unghost(_ entity: Entity) {
        entity.components.remove(OpacityComponent.self)
    }

    private func revertConversions(_ refs: SceneRefs) {
        if turretDevice != nil, !originalBulbMaterials.isEmpty {
            refs.lampBulb.model?.materials = originalBulbMaterials
        }
        unghost(refs.mugEntity)
        unghost(refs.lampEntity)
        unghost(refs.cableEntity)
        // Carried devices live on the carry mount, not dynamicRoot, so
        // detach every device entity explicitly.
        for device in devices {
            device.entity.removeFromParent()
        }
        turretDevice = nil
        steamDevice = nil
        tripDevice = nil
        carriedDevice = nil
        aimedDevice = nil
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
                recordBestWave(waveNumber)
                if !endlessMode && waveNumber >= waveTable.count {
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

    /// Enemy composition for a wave number. Beyond the level's table (endless
    /// mode) the last wave keeps scaling up.
    private func waveSpec(forWave n: Int) -> WaveSpec {
        let table = waveTable
        if n <= table.count { return table[n - 1] }
        let over = n - table.count
        let base = table.last ?? WaveSpec(crawlers: 6, gliders: 2, swarmers: 3)
        return WaveSpec(crawlers: base.crawlers + over * 2,
                        gliders: base.gliders + over,
                        swarmers: base.swarmers + over * 2)
    }

    private func startWave(_ refs: SceneRefs) {
        waveNumber += 1
        let spec = waveSpec(forWave: waveNumber)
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
            // Gliders launch from beyond the desk edge at cruise altitude —
            // spawning higher made them visibly plummet on arrival.
            pos = SIMD3<Float>(pos.x * 1.25, 2.8, pos.z * 1.25)
        } else {
            // Ground spawns must be on the desk, or they'd fall immediately
            // now that enemies obey gravity.
            pos.x = max(-arenaHalfX + 1.2, min(arenaHalfX - 1.2, pos.x))
            pos.z = max(-arenaHalfZ + 1.0, min(arenaHalfZ - 1.0, pos.z))
        }
        let entity = DeskScene.makeEnemy(kind)
        entity.position = pos
        refs.dynamicRoot.addChild(entity)

        let unit = EnemyUnit(kind: kind, entity: entity, pos: pos)
        unit.mandibleL = entity.findEntity(named: "mandibleL")
        unit.mandibleR = entity.findEntity(named: "mandibleR")
        let (bar, fill) = DeskScene.makeHealthBar()
        refs.dynamicRoot.addChild(bar)
        unit.healthBar = bar
        unit.healthFill = fill
        enemies.append(unit)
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

    // MARK: - Crafting

    private func resetCrafting(_ refs: SceneRefs) {
        materials = [:]
        stock = [:]
        hasSwatter = false
        hasElectricSwatter = false
        materialDrops.removeAll()
        timedFX.removeAll()
        decoyEntity = nil
        decoyExpiry = 0
        traps.removeAll()
        scatterMaterials(refs)
    }

    /// Sprinkles crafting materials around the arena at level start.
    private func scatterMaterials(_ refs: SceneRefs) {
        let pool: [MaterialKind] = [.metal, .metal, .metal, .rubber, .rubber,
                                    .fluff, .fluff, .droplet, .droplet, .battery, .match]
        for kind in pool {
            let x = Float.random(in: -(arenaHalfX - 2)...(arenaHalfX - 2))
            let z = Float.random(in: -(arenaHalfZ - 2)...(arenaHalfZ - 2))
            let y = max(0, groundHeight(x: x, z: z, feetY: 50, radius: 0.4, climb: 100, refs: refs))
            spawnMaterial(kind, at: [x, y, z], refs: refs)
        }
    }

    private func spawnMaterial(_ kind: MaterialKind, at pos: SIMD3<Float>, refs: SceneRefs) {
        let orb = DeskScene.makeMaterialOrb(kind)
        orb.position = pos
        refs.dynamicRoot.addChild(orb)
        materialDrops.append((kind, orb))
    }

    /// Walk-over collection, with spin/bob so the orbs read as loot.
    private func updateMaterials(dt: Float, refs: SceneRefs) {
        guard !materialDrops.isEmpty else { return }
        let reach: Float = arMode ? 3.0 : 1.8
        var collected: [Int] = []
        for (index, drop) in materialDrops.enumerated() {
            drop.entity.orientation = simd_quatf(angle: Float(time) * 2 + Float(index), axis: [0, 1, 0])
            if simd_distance(drop.entity.position, playerPos) < reach ||
               flatDistance(drop.entity.position, playerPos) < reach * 0.8 {
                collected.append(index)
            }
        }
        guard !collected.isEmpty else { return }
        for index in collected.reversed() {
            let drop = materialDrops.remove(at: index)
            drop.entity.removeFromParent()
            materials[drop.kind, default: 0] += 1
        }
    }

    func canCraft(_ recipe: Recipe) -> Bool {
        if recipe.id == .swatter && (hasSwatter || hasElectricSwatter) { return false }
        if recipe.id == .electricSwatter && (!hasSwatter || hasElectricSwatter) { return false }
        for (kind, needed) in recipe.costs where materials[kind, default: 0] < needed {
            return false
        }
        return true
    }

    func craft(_ recipe: Recipe) {
        guard phase == .playing, canCraft(recipe) else { return }
        for (kind, needed) in recipe.costs {
            materials[kind, default: 0] -= needed
        }
        switch recipe.id {
        case .swatter:
            hasSwatter = true
            showMessage("Fly Swatter crafted — tap SWAP to equip!")
        case .electricSwatter:
            hasElectricSwatter = true
            showMessage("Electric Swatter crafted — it stuns and chains!")
        case .spray:
            stock[.spray, default: 0] += recipe.uses
            showMessage("Spray ready — poison mist for bugs, instant soak for paper planes.")
        case .shoe:
            stock[.shoe, default: 0] += recipe.uses
            showMessage("THE SHOE is ready. Use it wisely.")
        case .decoy:
            stock[.decoy, default: 0] += recipe.uses
            showMessage("Fake Beacon ready — place it to taunt the swarm.")
        case .trap:
            stock[.trap, default: 0] += recipe.uses
            showMessage("Poison Traps ready — drop them in a chokepoint.")
        }
    }

    func useItem(_ kind: UsableKind) {
        guard phase == .playing, let refs, stock[kind, default: 0] > 0 else { return }
        stock[kind, default: 0] -= 1
        let (origin, direction) = cameraRay(refs)
        switch kind {
        case .spray:
            // One can does it all: poison mist for ground bugs, instant
            // soak for paper airplanes.
            sprayCone(color: UIColor(red: 0.2, green: 0.85, blue: 0.7, alpha: 1),
                      refs: refs, origin: origin, direction: direction)
            for unit in enemies where !unit.dead {
                let to = unit.center - origin
                let dist = simd_length(to)
                guard dist < 12, simd_dot(to / max(dist, 0.01), direction) > 0.55 else { continue }
                if unit.kind.flies {
                    damage(unit, 1000, impulseFrom: origin)   // soggy paper drops instantly
                } else {
                    unit.knockback += direction * 4
                    damage(unit, 40, impulseFrom: origin)
                }
            }
        case .shoe:
            let stomp = DeskScene.makeShoeStomp()
            stomp.position = playerPos + SIMD3<Float>(0, 6, 0)
            refs.dynamicRoot.addChild(stomp)
            timedFX.append((stomp, time + 0.5))
            shakeTime = 0.5
            for unit in enemies where !unit.dead {
                if flatDistance(unit.pos, playerPos) < 8 {
                    damage(unit, 150, impulseFrom: playerPos)
                }
            }
        case .decoy:
            let place = placementSpot(refs)
            let decoy = DeskScene.makeDecoy()
            decoy.position = place
            refs.dynamicRoot.addChild(decoy)
            decoyEntity?.removeFromParent()
            decoyEntity = decoy
            decoyPos = place + SIMD3<Float>(0, 1.4, 0)
            decoyExpiry = time + 20
        case .trap:
            let place = placementSpot(refs)
            let trap = DeskScene.makeTrapDisc()
            trap.position = place
            refs.dynamicRoot.addChild(trap)
            traps.append((trap, place, time + 25))
        }
    }

    private var decoyActive: Bool { decoyEntity != nil && time < decoyExpiry }

    private func placementSpot(_ refs: SceneRefs) -> SIMD3<Float> {
        let (origin, dir) = cameraRay(refs)
        let flatLen = simd_length(SIMD2<Float>(dir.x, dir.z))
        let flatDir = flatLen > 0.01 ? SIMD3<Float>(dir.x / flatLen, 0, dir.z / flatLen) : SIMD3<Float>(0, 0, -1)
        var target = (arMode ? origin : playerPos) + flatDir * 4
        target.x = max(-arenaHalfX + 1.5, min(arenaHalfX - 1.5, target.x))
        target.z = max(-arenaHalfZ + 1.2, min(arenaHalfZ - 1.2, target.z))
        target.y = max(0, groundHeight(x: target.x, z: target.z, feetY: 50, radius: 0.6, climb: 100, refs: refs))
        return target
    }

    /// Expanding ground ring that flashes where a swatter swing lands,
    /// making its area of effect readable.
    private func spawnSwatShock(electric: Bool, refs: SceneRefs,
                                origin: SIMD3<Float>, direction: SIMD3<Float>) {
        let flatLen = simd_length(SIMD2<Float>(direction.x, direction.z))
        let flatDir = flatLen > 0.01 ? SIMD3<Float>(direction.x / flatLen, 0, direction.z / flatLen)
                                     : SIMD3<Float>(0, 0, -1)
        var center = (arMode ? origin : playerPos) + flatDir * 2.6
        center.y = max(0, groundHeight(x: center.x, z: center.z, feetY: 50,
                                       radius: 0.5, climb: 100, refs: refs)) + 0.1
        let fx = DeskScene.makeSwatShock(electric: electric)
        fx.position = center
        fx.scale = SIMD3<Float>(repeating: 0.25)
        refs.dynamicRoot.addChild(fx)
        var grown = fx.transform
        grown.scale = SIMD3<Float>(repeating: 1)
        fx.move(to: grown, relativeTo: fx.parent, duration: 0.22, timingFunction: .easeOut)
        timedFX.append((fx, time + 0.3))
    }

    private func sprayCone(color: UIColor, refs: SceneRefs, origin: SIMD3<Float>, direction: SIMD3<Float>) {
        let cone = DeskScene.makeSprayCone(color: color)
        let length: Float = 8
        cone.position = origin + direction * (length / 2)
        cone.orientation = simd_quatf(from: [0, 1, 0], to: direction)
        cone.scale = [6, length, 6]
        refs.dynamicRoot.addChild(cone)
        timedFX.append((cone, time + 0.35))
    }

    private func updateCraftingWorld(dt: Float, refs: SceneRefs) {
        updateMaterials(dt: dt, refs: refs)

        // Expire flashes, the decoy, and traps.
        for fx in timedFX where time >= fx.expiry {
            fx.entity.removeFromParent()
        }
        timedFX.removeAll { time >= $0.expiry }

        if let decoy = decoyEntity {
            if time >= decoyExpiry {
                decoy.removeFromParent()
                decoyEntity = nil
            } else {
                decoy.scale = SIMD3<Float>(repeating: 1 + 0.12 * sinf(Float(time) * 5))
            }
        }

        for trap in traps where time < trap.expiry {
            for unit in enemies where !unit.dead && !unit.kind.flies {
                if flatDistance(unit.pos, trap.pos) < 4 {
                    damage(unit, 15 * Double(dt))
                }
            }
        }
        for trap in traps where time >= trap.expiry {
            trap.entity.removeFromParent()
        }
        traps.removeAll { time >= $0.expiry }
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
        // Calm idle breathing; a rapid red alarm pulse while under attack.
        let hurt = phase == .playing && time - beaconDamagedAt < 0.6
        let pulse: Float = hurt
            ? 1 + 0.28 * abs(sinf(Float(time) * 18))
            : 1 + 0.08 * sinf(Float(time) * 3)
        refs.beaconOrb.scale = SIMD3<Float>(repeating: pulse)
        if hurt != beaconHurtVisual {
            beaconHurtVisual = hurt
            refs.beaconOrb.model?.materials = [DeskScene.glow(hurt ? UIColor.red : UIColor.cyan)]
        }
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
