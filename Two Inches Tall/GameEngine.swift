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
    /// HP this unit spawned with — scaled up on later waves, so the health
    /// bar needs it rather than kind.maxHP.
    let maxHP: Double
    /// Per-wave speed scaling applied on top of the kind's base speed.
    let speedMult: Float
    var pos: SIMD3<Float>   // feet position (gliders: body center)
    var verticalVel: Float = 0
    var knockback: SIMD3<Float> = .zero
    var stunnedUntil: Double = 0
    var nextZapAllowed: Double = 0
    /// Queens birth a swarmer when this timer elapses (spiders reuse it for
    /// their web shot).
    var nextBirthAllowed: Double = 0
    /// Worms only: true while dug into the desk — untargetable and unhittable.
    var burrowed = false
    /// Worms only: when to next dive or surface.
    var nextBurrowToggle: Double = 0
    var bobPhase: Float
    var dead = false
    var healthBar: Entity?
    var healthFill: ModelEntity?
    // Mandible pivots for the chewing animation (ants only).
    var mandibleL: Entity?
    var mandibleR: Entity?
    /// True on frames where the unit is actively biting the beacon or player.
    var chewing = false

    init(kind: EnemyKind, entity: Entity, pos: SIMD3<Float>,
         hpMult: Double = 1, speedMult: Float = 1) {
        self.kind = kind
        self.entity = entity
        self.pos = pos
        self.maxHP = kind.maxHP * hpMult
        self.hp = maxHP
        self.speedMult = speedMult
        self.bobPhase = Float.random(in: 0...(2 * .pi))
    }

    var center: SIMD3<Float> { pos + SIMD3<Float>(0, kind.centerLift, 0) }
    var speed: Float { kind.speed * speedMult }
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
    let damage: Double
    /// Extra enemies this shot can pass through after the first hit.
    var pierce: Int
    /// Enemies already struck, so a piercing bolt doesn't re-hit one.
    var hitUnits: Set<ObjectIdentifier> = []

    init(entity: Entity, velocity: SIMD3<Float>, life: Float,
         damage: Double, pierce: Int = 0) {
        self.entity = entity
        self.velocity = velocity
        self.life = life
        self.damage = damage
        self.pierce = pierce
    }
}

/// A converted household defense the player can pick back up and redeploy:
/// the heat turret, the steam zone, and the shock tripwire.
final class DefenseDevice {
    enum Kind: String {
        case turret, steam, tripwire, stapler, glue

        var title: String {
            switch self {
            case .turret: return "HEAT TURRET"
            case .steam: return "STEAM ZONE"
            case .tripwire: return "TRIPWIRE"
            case .stapler: return "STAPLE TURRET"
            case .glue: return "GLUE TRAP"
            }
        }

        /// Icon used on the crafting bench's defense shop.
        var symbol: String {
            switch self {
            case .turret: return "flame.fill"
            case .steam: return "smoke.fill"
            case .tripwire: return "bolt.horizontal.fill"
            case .stapler: return "rectangle.compress.vertical"
            case .glue: return "circle.dashed"
            }
        }

        /// Extra shrink while riding on the carry mount, so big footprints
        /// (the steam disc, the long wire) don't fill the screen.
        var carryScale: Float {
            switch self {
            case .turret: return 0.8
            case .steam: return 0.25
            case .tripwire: return 0.3
            case .stapler: return 0.6
            case .glue: return 0.25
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
    /// Upgrade level, 1...maxLevel. Scrap buys higher levels.
    var level = 1
    /// Staple-turret fire timer.
    var nextFireAllowed: Double = 0
    // Turret-only: its beam and spotlight, owned per device so multiple
    // turrets can fire independently.
    var beam: ModelEntity?
    var spotlight: Entity?

    static let maxLevel = 5

    init(kind: Kind, entity: Entity, pos: SIMD3<Float>) {
        self.kind = kind
        self.entity = entity
        self.pos = pos
    }

    /// Damage multiplier from upgrades: +60% per level.
    var power: Double { 1 + 0.6 * Double(level - 1) }
    /// Range/radius multiplier from upgrades: +15% per level.
    var reach: Float { 1 + 0.15 * Float(level - 1) }
    var upgradeCost: Int? { level < Self.maxLevel ? 25 + level * 15 : nil }

    /// Visual scale when deployed, so upgrades read on the battlefield.
    var deployedScale: Float {
        switch kind {
        case .steam, .glue: return reach               // disc radius must match the hazard radius
        case .turret, .stapler: return 1 + 0.07 * Float(level - 1)
        case .tripwire: return 1                       // endpoints are explicit; don't stretch
        }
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
    /// Upgrade offer for the deployed defense under the crosshair.
    var upgradePrompt: ConvertPrompt?
    var attackReady: Double = 1
    var defeatReason = ""
    /// 1 → 0 red-vignette intensity after taking damage (if damage FX are on).
    var damageFlash: Double = 0
    /// Lucky-die recharge countdown in seconds (0 when ready).
    var dieRecharge = 0

    // Crafting
    var materials: [MaterialKind: Int] = [:]
    var stock: [UsableKind: Int] = [:]
    var hasSwatter = false
    var hasElectricSwatter = false
    var hasCrossbow = false
    var hasMagnet = false
    var hasNeedleBlaster = false
    var hasStormSticks = false
    /// Auto-Basher drone: orbits the player and bonks nearby enemies.
    var hasAutoHitter = false
    /// Scatter Bands: slingshot-family weapons fire a 3-pellet spread.
    var hasScatter = false
    var hasNeedleBallista = false
    /// Ascension Shards forged this run — each cuts the bench Ascend price.
    var ascensionShards = 0
    /// Weapons consumed by a fusion — hidden from the hotbar.
    var fusedAway: Set<WeaponType> = []
    /// Scrap-bought weapon upgrade levels (1 = base).
    var weaponLevels: [WeaponType: Int] = [:]

    // MARK: - Ascension (permanent prestige)

    /// Bumped whenever an ascension is banked, so views re-read the level.
    private var ascensionToken = 0

    /// Ascension caps here; reaching the cap unlocks Transcendence.
    static let ascensionCap = 100

    /// Ascension is tracked separately per game mode — endless runs, scanned
    /// real desks, and standard runs each climb their own ladder.
    private var modeSuffix: String {
        if endlessMode { return "endless" }
        if selectedRoom != nil { return "scanned" }
        return "standard"
    }
    private var ascensionModeKey: String { "ascensionLevel.\(modeSuffix)" }
    private var transcensionKey: String { "transcension.\(modeSuffix)" }

    /// Ascending resets the run but permanently boosts every future one in
    /// the same game mode. Persisted across launches.
    var ascensionLevel: Int {
        _ = ascensionToken
        return UserDefaults.standard.integer(forKey: ascensionModeKey)
    }

    /// Transcensions: earned by cashing in 100 ascensions. Each one makes
    /// every future run in this mode twice as easy, forever.
    var transcensionLevel: Int {
        _ = ascensionToken
        return UserDefaults.standard.integer(forKey: transcensionKey)
    }

    /// Enemy HP and all incoming damage are halved per transcension.
    var easeMult: Double { pow(0.5, Double(transcensionLevel)) }

    var ascensionDamageMult: Double { 1 + 0.1 * Double(ascensionLevel) }
    var ascensionBonusScrap: Int { ascensionLevel * 15 }

    init() {
        // One-time migration: the old global ascension level becomes the
        // standard-mode ladder.
        let defaults = UserDefaults.standard
        if let old = defaults.object(forKey: "ascensionLevel") as? Int {
            defaults.set(old, forKey: "ascensionLevel.standard")
            defaults.removeObject(forKey: "ascensionLevel")
        }
    }
    /// Free ascend is a victory reward only — never after the beacon falls.
    var canAscend: Bool { phase == .victory }

    /// Scrap price to ascend `increment` levels from the crafting bench.
    /// Steep, climbing with each level, and discounted by Ascension Shards
    /// forged this run.
    func ascensionPrice(increment: Int = 1) -> Int {
        var total = 0
        for i in 0..<max(1, increment) {
            total += max(150, 400 + 50 * (ascensionLevel + i) - 75 * ascensionShards)
        }
        return total
    }

    var ascensionPrice: Int { ascensionPrice(increment: 1) }

    func ascend() {
        guard canAscend else { return }
        performAscension(levels: 1)
    }

    /// Mid-run ascension bought at the crafting bench. Past level 10 the
    /// bench offers 10-level jumps; the cap clamps everything.
    func buyAscension(increment: Int = 1) {
        let levels = min(max(1, increment), Self.ascensionCap - ascensionLevel)
        guard phase == .playing, levels > 0,
              scrap >= ascensionPrice(increment: levels) else { return }
        scrap -= ascensionPrice(increment: levels)
        performAscension(levels: levels)
    }

    /// At the ascension cap: trade all 100 levels for a transcension —
    /// every future run in this mode is permanently twice as easy.
    var canTranscend: Bool { ascensionLevel >= Self.ascensionCap }

    func transcend() {
        guard canTranscend, phase == .playing || phase == .victory else { return }
        UserDefaults.standard.set(transcensionLevel + 1, forKey: transcensionKey)
        UserDefaults.standard.set(0, forKey: ascensionModeKey)
        endRunForPrestige()
    }

    private func performAscension(levels: Int) {
        UserDefaults.standard.set(min(Self.ascensionCap, ascensionLevel + levels),
                                  forKey: ascensionModeKey)
        endRunForPrestige()
    }

    private func endRunForPrestige() {
        ascensionToken += 1
        // The old run is over for good — clear its save.
        UserDefaults.standard.removeObject(forKey: RunSave.defaultsKey)
        paused = false
        pauseMenuShown = false
        phase = .menu
    }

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
    @ObservationIgnored private var materialDrops: [(kind: MaterialKind, entity: Entity, count: Int)] = []
    @ObservationIgnored private var timedFX: [(entity: Entity, expiry: Double)] = []
    /// Spray cones animating outward: grown and faded per frame, then removed.
    @ObservationIgnored private var sprayFX: [(entity: Entity, start: Double, duration: Double)] = []
    @ObservationIgnored private var decoyEntity: Entity?
    @ObservationIgnored private var decoyPos: SIMD3<Float> = .zero
    @ObservationIgnored private var decoyExpiry: Double = 0
    @ObservationIgnored private var traps: [(entity: Entity, pos: SIMD3<Float>, expiry: Double)] = []
    // Auto-Basher drone internals.
    @ObservationIgnored private var autoHitterEntity: Entity?
    @ObservationIgnored private var nextAutoHitAllowed: Double = 0
    /// Spider web: while set, the player moves at a crawl.
    @ObservationIgnored private var webbedUntil: Double = 0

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
    /// Saved-run snapshot to apply after the next startGame().
    @ObservationIgnored private var pendingResume: RunSave?

    // Conversion state: converted (or scrap-bought) defenses are portable
    // devices; there can now be several of each kind.
    @ObservationIgnored private var defenses: [DefenseDevice] = []
    @ObservationIgnored private var carriedDevice: DefenseDevice?
    @ObservationIgnored private var aimedDevice: DefenseDevice?
    /// Translucent preview of where the carried object/device would land.
    @ObservationIgnored private var placementGhost: Entity?
    @ObservationIgnored private var originalBulbMaterials: [any RealityKit.Material] = []

    private var devices: [DefenseDevice] { defenses }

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
                             refs.swatter, refs.electricSwatter, refs.carryMount]
                             + Array(refs.extraWeapons.values) {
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
        scrap = Config.startingScrap + ascensionBonusScrap
        waveNumber = 0
        enemiesRemaining = 0
        currentWeapon = .rapier
        weaponLevels = [:]
        fusedAway = []
        hasNeedleBlaster = false
        hasStormSticks = false
        hasCrossbow = false
        hasMagnet = false
        hasAutoHitter = false
        hasScatter = false
        hasNeedleBallista = false
        ascensionShards = 0
        autoHitterEntity = nil
        nextAutoHitAllowed = 0
        webbedUntil = 0
        resetPickups(refs)
        resetCrafting(refs)
        showWeaponModel(.rapier, refs: refs)
        attackCooldown = 0
        attackAnim = 0
        lastDamagedAt = -100
        waveState = .idle
        countdown = nil
        convertPrompt = nil
        upgradePrompt = nil
        paused = false
        pauseMenuShown = false
        resetPlayer(refs)

        phase = .playing
        if let save = pendingResume {
            pendingResume = nil
            applyResume(save, refs: refs)
        } else if arMode {
            showMessage("Point at a desk or table to place the battlefield — then get low and defend the beacon!", duration: 7)
        } else if let room = selectedRoom {
            showMessage("Playing your scanned room “\(room.name)” — \(room.surfaces.count) surfaces became terrain. Defend the beacon!", duration: 6)
        } else {
            showMessage("Defend the beacon! Aim at the mug, lamp, or cable and CONVERT them.", duration: 6)
        }
    }

    /// Weapons currently available to equip, in hotbar order. Fused-away
    /// weapons (including fused fusions) are filtered at the end.
    var availableWeapons: [WeaponType] {
        var list: [WeaponType] = [.rapier, .slingshot]
        if dualUnlocked { list.append(.dualSticks) }
        if hasElectricSwatter {
            list.append(.electricSwatter)
        } else if hasSwatter {
            list.append(.swatter)
        }
        if hasCrossbow { list.append(.crossbow) }
        if stock[.spray, default: 0] > 0 { list.append(.sprayGun) }
        if hasNeedleBlaster { list.append(.needleBlaster) }
        if hasStormSticks { list.append(.stormSticks) }
        if hasNeedleBallista { list.append(.needleBallista) }
        list.removeAll { fusedAway.contains($0) }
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
        showWeaponModel(type, refs: refs)
        attackCooldown = min(attackCooldown, 0.2)
    }

    /// Enables exactly one handheld weapon model.
    private func showWeaponModel(_ type: WeaponType, refs: SceneRefs) {
        refs.rapier.isEnabled = type == .rapier
        refs.slingshot.isEnabled = type == .slingshot
        refs.dualSticks.isEnabled = type == .dualSticks
        refs.swatter.isEnabled = type == .swatter
        refs.electricSwatter.isEnabled = type == .electricSwatter
        for (kind, entity) in refs.extraWeapons {
            entity.isEnabled = kind == type
        }
    }

    // MARK: - Weapon upgrades & fusion

    func weaponLevel(_ type: WeaponType) -> Int { weaponLevels[type, default: 1] }

    static let weaponMaxLevel = 4

    /// Scrap cost for the next level, or nil at max.
    func weaponUpgradeCost(_ type: WeaponType) -> Int? {
        let level = weaponLevel(type)
        return level < Self.weaponMaxLevel ? 20 + level * 20 : nil
    }

    /// Effective damage: base scaled +30% per upgrade level, times the
    /// permanent ascension bonus.
    func weaponDamage(_ type: WeaponType) -> Double {
        type.damage * (1 + 0.3 * Double(weaponLevel(type) - 1)) * ascensionDamageMult
    }

    // MARK: - Scrap gadgets

    static let autoHitterCost = 150
    static let scatterCost = 80

    func buyAutoHitter() {
        guard phase == .playing, !hasAutoHitter, scrap >= Self.autoHitterCost else { return }
        scrap -= Self.autoHitterCost
        hasAutoHitter = true
        showMessage("AUTO-BASHER deployed — a loyal drone now bonks anything that gets near you!", duration: 5)
        autosave()
    }

    func buyScatterBands() {
        guard phase == .playing, !hasScatter, scrap >= Self.scatterCost else { return }
        scrap -= Self.scatterCost
        hasScatter = true
        showMessage("Scatter Bands fitted — slingshot shots now fire a 3-pellet spread!", duration: 5)
        autosave()
    }

    func upgradeWeapon(_ type: WeaponType) {
        guard phase == .playing, let cost = weaponUpgradeCost(type), scrap >= cost else { return }
        scrap -= cost
        weaponLevels[type] = weaponLevel(type) + 1
        showMessage("\(type.displayName) upgraded to Lv \(weaponLevel(type)) — damage up!")
        autosave()
    }

    struct WeaponCombo: Identifiable {
        let result: WeaponType
        let parts: [WeaponType]
        let cost: Int
        let detail: String
        var id: String { result.rawValue }
    }

    static let combos: [WeaponCombo] = [
        WeaponCombo(result: .needleBlaster, parts: [.rapier, .slingshot], cost: 50,
                    detail: "Stabs up close AND fires a piercing needle with every attack."),
        WeaponCombo(result: .stormSticks, parts: [.dualSticks, .swatter], cost: 60,
                    detail: "The electric swatter's crashing area slam at full pencil speed — stuns and chains lightning."),
        WeaponCombo(result: .needleBallista, parts: [.crossbow, .needleBlaster], cost: 90,
                    detail: "A desk-scale siege weapon: stabs up close and fires massive needles that skewer whole columns."),
    ]

    /// Fusions whose component weapons are currently owned and unfused.
    var availableCombos: [WeaponCombo] {
        Self.combos.filter { combo in
            switch combo.result {
            case .needleBlaster:
                return !hasNeedleBlaster && !fusedAway.contains(.rapier)
            case .stormSticks:
                return !hasStormSticks && dualUnlocked && (hasSwatter || hasElectricSwatter)
                    && !fusedAway.contains(.dualSticks)
            case .needleBallista:
                return !hasNeedleBallista && hasCrossbow && hasNeedleBlaster
            default:
                return false
            }
        }
    }

    func combineWeapons(_ combo: WeaponCombo) {
        guard phase == .playing, scrap >= combo.cost,
              availableCombos.contains(where: { $0.result == combo.result }) else { return }
        scrap -= combo.cost
        switch combo.result {
        case .needleBlaster:
            fusedAway.formUnion([.rapier, .slingshot])
            hasNeedleBlaster = true
        case .stormSticks:
            fusedAway.formUnion([.dualSticks, .swatter, .electricSwatter])
            hasStormSticks = true
        case .needleBallista:
            fusedAway.formUnion([.crossbow, .needleBlaster])
            hasNeedleBallista = true
        default:
            return
        }
        // Carry the best component level into the fused weapon.
        let partLevel = combo.parts.map { weaponLevel($0) }.max() ?? 1
        weaponLevels[combo.result] = partLevel
        if fusedAway.contains(currentWeapon) || currentWeapon == combo.result {
            selectWeapon(combo.result)
        }
        showMessage("FUSED: \(combo.result.displayName) added to your hotbar!", duration: 5)
        autosave()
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

    /// Leave the current run and return to the main menu, saving on the way
    /// out so nothing bought this wave is lost.
    func quitToMenu() {
        autosave()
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
            showMessage("Heat turret built from the lamp — pick it up to redeploy it anywhere!")
        case .mug:
            addSteamDevice(at: refs.mugPos, refs: refs)
            showMessage("Mug tipped — scalding spill slows and burns crawlers! Pick it up to move it.")
        case .cable:
            addTripwireDevice(from: refs.cableA, to: refs.cableB, refs: refs)
            showMessage("Cable electrified — tripwire armed! Pick it up to redeploy it.")
        case .stapler:
            addStaplerDevice(at: DeskScene.layout.staplerPos, refs: refs)
            showMessage("Stapler armed — it fires staple bolts at anything that crawls close!")
        case .tape:
            addGlueDevice(at: DeskScene.layout.tapePos, refs: refs)
            showMessage("Tape unspooled into a glue trap — enemies wading through nearly stop!")
        }
        // The original object is consumed by the conversion: no leftover husk,
        // and its collision footprint goes with it.
        if let entity = target.entity {
            entity.isEnabled = false
        }
        rebuildColliders(refs)
        convertPrompt = nil
        aimedInteractable = nil
        autosave()
    }

    // MARK: - Defense construction & shop

    @discardableResult
    private func addSteamDevice(at pos: SIMD3<Float>, refs: SceneRefs) -> DefenseDevice {
        let steam = DeskScene.makeSteamZone()
        steam.position = pos
        refs.dynamicRoot.addChild(steam)
        let device = DefenseDevice(kind: .steam, entity: steam, pos: pos)
        defenses.append(device)
        return device
    }

    @discardableResult
    private func addTripwireDevice(from a: SIMD3<Float>, to b: SIMD3<Float>,
                                   refs: SceneRefs) -> DefenseDevice {
        let wire = DeskScene.makeTripwire(from: a, to: b)
        refs.dynamicRoot.addChild(wire)
        let device = DefenseDevice(kind: .tripwire, entity: wire, pos: (a + b) / 2)
        device.endA = a
        device.endB = b
        defenses.append(device)
        return device
    }

    @discardableResult
    private func addTurretDevice(at pos: SIMD3<Float>, refs: SceneRefs) -> DefenseDevice {
        let turret = DeskScene.makeTurretDevice()
        turret.position = pos
        refs.dynamicRoot.addChild(turret)
        let device = DefenseDevice(kind: .turret, entity: turret, pos: pos)

        let spotlight = Entity()
        spotlight.components.set(SpotLightComponent(color: .orange, intensity: 80000,
                                                    innerAngleInDegrees: 20,
                                                    outerAngleInDegrees: 45,
                                                    attenuationRadius: 50))
        refs.dynamicRoot.addChild(spotlight)
        device.spotlight = spotlight

        let beam = DeskScene.makeLampBeam()
        refs.dynamicRoot.addChild(beam)
        device.beam = beam
        defenses.append(device)
        return device
    }

    @discardableResult
    private func addStaplerDevice(at pos: SIMD3<Float>, refs: SceneRefs) -> DefenseDevice {
        let turret = DeskScene.makeStaplerTurret()
        turret.position = pos
        refs.dynamicRoot.addChild(turret)
        let device = DefenseDevice(kind: .stapler, entity: turret, pos: pos)
        defenses.append(device)
        return device
    }

    @discardableResult
    private func addGlueDevice(at pos: SIMD3<Float>, refs: SceneRefs) -> DefenseDevice {
        let glue = DeskScene.makeGlueZone()
        glue.position = pos
        refs.dynamicRoot.addChild(glue)
        let device = DefenseDevice(kind: .glue, entity: glue, pos: pos)
        defenses.append(device)
        return device
    }

    /// Scrap price for an extra defense bought from the crafting bench.
    /// Buying above level 1 bundles in every upgrade step's cost, so it's a
    /// convenience, not a discount.
    static func defensePrice(_ kind: DefenseDevice.Kind, level: Int = 1) -> Int {
        var price: Int
        switch kind {
        case .turret: price = 70
        case .steam: price = 45
        case .tripwire: price = 55
        case .stapler: price = 60
        case .glue: price = 40
        }
        for l in 1..<max(1, level) {
            price += 25 + l * 15
        }
        return price
    }

    /// Buy an additional defense with scrap, pre-upgraded to the chosen
    /// level; it deploys right in front of you.
    func buyDefense(_ kind: DefenseDevice.Kind, level: Int = 1) {
        guard phase == .playing, let refs else { return }
        let lvl = max(1, min(DefenseDevice.maxLevel, level))
        let price = Self.defensePrice(kind, level: lvl)
        guard scrap >= price else { return }
        scrap -= price
        let spot = placementSpot(refs)
        let device: DefenseDevice
        switch kind {
        case .turret:
            device = addTurretDevice(at: spot, refs: refs)
        case .steam:
            device = addSteamDevice(at: spot, refs: refs)
        case .tripwire:
            let (_, dir) = cameraRay(refs)
            let (a, b) = tripwireEndpoints(around: spot, facing: dir, halfLen: 4)
            device = addTripwireDevice(from: a, to: b, refs: refs)
        case .stapler:
            device = addStaplerDevice(at: spot, refs: refs)
        case .glue:
            device = addGlueDevice(at: spot, refs: refs)
        }
        device.level = lvl
        device.entity.scale = SIMD3<Float>(repeating: device.deployedScale)
        showMessage("\(kind.title) Lv \(lvl) deployed in front of you — pick it up to reposition it.")
        autosave()
    }

    /// Upgrade the deployed defense under the crosshair with scrap.
    func upgradeAimedDevice() {
        guard phase == .playing, let device = aimedDevice,
              let cost = device.upgradeCost, scrap >= cost else { return }
        scrap -= cost
        device.level += 1
        device.entity.scale = SIMD3<Float>(repeating: device.deployedScale)
        showMessage("\(device.kind.title) upgraded to Lv \(device.level)!")
        autosave()
    }

    /// Lays tripwire endpoints perpendicular to the view direction, clamped
    /// to the arena. Shared by placement, purchase, and the ghost preview.
    private func tripwireEndpoints(around target: SIMD3<Float>, facing dir: SIMD3<Float>,
                                   halfLen: Float) -> (SIMD3<Float>, SIMD3<Float>) {
        let flatLen = simd_length(SIMD2<Float>(dir.x, dir.z))
        let flatDir = flatLen > 0.01 ? SIMD3<Float>(dir.x / flatLen, 0, dir.z / flatLen)
                                     : SIMD3<Float>(0, 0, -1)
        let perp = SIMD3<Float>(-flatDir.z, 0, flatDir.x)
        var a = target - perp * halfLen
        var b = target + perp * halfLen
        a.x = max(-arenaHalfX + 0.5, min(arenaHalfX - 0.5, a.x))
        a.z = max(-arenaHalfZ + 0.5, min(arenaHalfZ - 0.5, a.z))
        b.x = max(-arenaHalfX + 0.5, min(arenaHalfX - 0.5, b.x))
        b.z = max(-arenaHalfZ + 0.5, min(arenaHalfZ - 0.5, b.z))
        a.y = target.y
        b.y = target.y
        return (a, b)
    }

    // MARK: - Save & resume

    var hasSavedRun: Bool {
        UserDefaults.standard.data(forKey: RunSave.defaultsKey) != nil
    }

    /// Snapshot the current run (stats, inventory, conversions, and deployed
    /// defenses; the wave restarts).
    func saveRun() {
        guard let save = makeSave() else { return }
        persist(save)
        showMessage("Progress saved — resume it anytime from the main menu.", duration: 4)
    }

    /// Silent save, fired after every cleared wave AND after every craft,
    /// fusion, upgrade, purchase, or conversion — so weapons bought during
    /// the between-wave countdown survive a quit. Also called when the app
    /// backgrounds. No-op outside a run.
    func autosave() {
        guard let save = makeSave() else { return }
        persist(save)
    }

    private func persist(_ save: RunSave) {
        if let data = try? JSONEncoder().encode(save) {
            UserDefaults.standard.set(data, forKey: RunSave.defaultsKey)
        }
    }

    private func makeSave() -> RunSave? {
        guard phase == .playing else { return nil }
        var levels: [String: Int] = [:]
        for (weapon, level) in weaponLevels { levels[weapon.rawValue] = level }
        // Saving between waves resumes at the NEXT wave — the cleared one
        // shouldn't have to be replayed.
        var resumeWave = max(1, waveNumber)
        if case .countdown = waveState { resumeWave = waveNumber + 1 }
        let savedDefenses = defenses.map { device in
            RunSave.SavedDefense(kind: device.kind.rawValue, level: device.level,
                                 x: device.pos.x, y: device.pos.y, z: device.pos.z,
                                 ax: device.endA.x, az: device.endA.z,
                                 bx: device.endB.x, bz: device.endB.z)
        }
        return RunSave(
            levelRaw: level.rawValue,
            roomName: selectedRoom?.name,
            arMode: arMode,
            endless: endlessMode,
            wave: resumeWave,
            scrap: scrap,
            playerHP: playerHP,
            beaconHP: beaconHP,
            materials: Dictionary(uniqueKeysWithValues: materials.map { ($0.key.rawValue, $0.value) }),
            stock: Dictionary(uniqueKeysWithValues: stock.map { ($0.key.rawValue, $0.value) }),
            hasSwatter: hasSwatter,
            hasElectricSwatter: hasElectricSwatter,
            hasCrossbow: hasCrossbow,
            hasMagnet: hasMagnet,
            hasNeedleBlaster: hasNeedleBlaster,
            hasStormSticks: hasStormSticks,
            dualUnlocked: dualUnlocked,
            weaponLevels: levels,
            hasAutoHitter: hasAutoHitter,
            hasScatter: hasScatter,
            converted: refs?.interactables.filter { $0.converted }.map { $0.kind.rawValue } ?? [],
            defenses: savedDefenses,
            hasNeedleBallista: hasNeedleBallista,
            ascensionShards: ascensionShards,
            // Weapon sticks are covered by dualUnlocked; an object in hand at
            // save time isn't "gone" — it comes back at its home spot.
            discardedPickups: refs?.pickups.enumerated()
                .filter { $0.element.heldOrConsumed && !$0.element.kind.isWeaponStick
                          && $0.element !== carried }
                .map { $0.offset } ?? [])
    }

    /// Launch a run from the saved snapshot.
    func resumeSavedRun() {
        guard let data = UserDefaults.standard.data(forKey: RunSave.defaultsKey),
              let save = try? JSONDecoder().decode(RunSave.self, from: data) else { return }
        level = LevelID(rawValue: save.levelRaw) ?? .desk
        selectedRoom = save.roomName.flatMap { name in RoomStore.list().first { $0.name == name } }
        endlessMode = save.endless
        pendingResume = save
        launch(ar: save.arMode)
    }

    private func applyResume(_ save: RunSave, refs: SceneRefs) {
        scrap = save.scrap
        playerHP = min(Config.playerMaxHP, max(10, save.playerHP))
        beaconHP = min(Config.beaconMaxHP, max(10, save.beaconHP))
        for (key, count) in save.materials {
            if let kind = MaterialKind(rawValue: key) { materials[kind] = count }
        }
        for (key, count) in save.stock {
            if let kind = UsableKind(rawValue: key) { stock[kind] = count }
        }
        hasSwatter = save.hasSwatter
        hasElectricSwatter = save.hasElectricSwatter
        hasCrossbow = save.hasCrossbow
        hasMagnet = save.hasMagnet
        hasNeedleBlaster = save.hasNeedleBlaster
        hasStormSticks = save.hasStormSticks
        hasNeedleBallista = save.hasNeedleBallista ?? false
        ascensionShards = save.ascensionShards ?? 0
        if save.hasNeedleBlaster { fusedAway.formUnion([.rapier, .slingshot]) }
        if save.hasStormSticks { fusedAway.formUnion([.dualSticks, .swatter, .electricSwatter]) }
        if hasNeedleBallista { fusedAway.formUnion([.crossbow, .needleBlaster]) }
        if save.dualUnlocked {
            dualUnlocked = true
            stickCount = 2
            // The sticks on the desk were already scavenged in the saved run.
            for obj in refs.pickups where obj.kind.isWeaponStick {
                obj.heldOrConsumed = true
                obj.collider = nil
                obj.entity.removeFromParent()
            }
            rebuildColliders(refs)
        }
        for (key, lvl) in save.weaponLevels {
            if let weapon = WeaponType(rawValue: key) { weaponLevels[weapon] = lvl }
        }
        hasAutoHitter = save.hasAutoHitter ?? false
        hasScatter = save.hasScatter ?? false
        // Re-apply conversions: the originals stay consumed and their
        // defenses come back exactly where (and how upgraded) they were.
        for key in save.converted ?? [] {
            guard let interactable = refs.interactables.first(where: { $0.kind.rawValue == key }) else { continue }
            interactable.converted = true
            interactable.entity?.isEnabled = false
        }
        // Objects thrown off the desk (or consumed) stay gone on resume.
        for index in save.discardedPickups ?? [] where refs.pickups.indices.contains(index) {
            let obj = refs.pickups[index]
            obj.heldOrConsumed = true
            obj.collider = nil
            obj.entity.removeFromParent()
        }
        for saved in save.defenses ?? [] {
            guard let kind = DefenseDevice.Kind(rawValue: saved.kind) else { continue }
            let pos = SIMD3<Float>(saved.x, saved.y, saved.z)
            let device: DefenseDevice
            switch kind {
            case .turret: device = addTurretDevice(at: pos, refs: refs)
            case .steam: device = addSteamDevice(at: pos, refs: refs)
            case .stapler: device = addStaplerDevice(at: pos, refs: refs)
            case .glue: device = addGlueDevice(at: pos, refs: refs)
            case .tripwire:
                device = addTripwireDevice(from: [saved.ax, saved.y, saved.az],
                                           to: [saved.bx, saved.y, saved.bz], refs: refs)
            }
            device.level = saved.level
            device.entity.scale = SIMD3<Float>(repeating: device.deployedScale)
        }
        rebuildColliders(refs)
        if let first = availableWeapons.first, fusedAway.contains(currentWeapon) {
            currentWeapon = first
            showWeaponModel(first, refs: refs)
        }
        waveNumber = save.wave - 1
        waveState = .countdown(6)
        showMessage("Run resumed — wave \(save.wave) incoming!", duration: 5)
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
        updateAutoHitter(refs)
        updateTurrets(dt: dt, refs: refs)
        updateWaves(dt: dt, refs: refs)
        updateConvertAim(refs)
        updatePickupAim(refs)
        updatePlacementGhost(refs)
        autoScavengeSticks(refs)
        updateDieRoll(refs)
        updateDieRecharge()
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
        playerHP -= amount * easeMult
        lastDamagedAt = time
        if damageEffectsEnabled {
            damageFlash = 1
            shakeTime = 0.35
        }
    }

    private func damageBeacon(_ amount: Double) {
        beaconHP -= amount * easeMult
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
        var speed: Float = sprinting ? Config.sprintSpeed : Config.walkSpeed
        // Spider web: wading through silk is slow going.
        if time < webbedUntil { speed *= 0.45 }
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

    /// Rebuilds the combined collision list (furniture + unconverted
    /// convertibles + placed pickups) and the minimap footprints. Converted
    /// objects vanish from the desk, so their footprints are dropped too.
    private func rebuildColliders(_ refs: SceneRefs) {
        var list = refs.colliders
        for interactable in refs.interactables where !interactable.converted {
            list += interactable.colliders
        }
        allColliders = list + refs.pickups.compactMap { $0.collider }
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
            obj.entity.scale = .one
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
        upgradePrompt = nil
        device.entity.removeFromParent()
        refs.carryMount.addChild(device.entity)
        device.entity.position = .zero
        device.entity.orientation = simd_quatf(angle: 0, axis: [0, 1, 0])
        device.entity.scale = SIMD3<Float>(repeating: device.kind.carryScale)
        if device.kind == .tripwire {
            // The wire's geometry lives at absolute coordinates, so a clone
            // won't re-anchor — preview with a simple glowing line instead.
            makeTripwireGhost(refs: refs)
        } else {
            makePlacementGhost(from: device.entity, refs: refs)
        }
        showMessage("Carrying the \(device.kind.title.lowercased()) — tap PLACE to redeploy it.")
    }

    private func placeDevice(_ refs: SceneRefs) {
        guard let device = carriedDevice else { return }
        let target = placementSpot(refs)
        device.entity.removeFromParent()
        device.entity.scale = SIMD3<Float>(repeating: device.deployedScale)
        if device.kind == .tripwire {
            // Lay the wire across the player's view, clamped to the desk.
            let (_, dir) = cameraRay(refs)
            let halfLen = max(3, simd_distance(device.endA, device.endB) / 2)
            let (a, b) = tripwireEndpoints(around: target, facing: dir, halfLen: halfLen)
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
        removePlacementGhost()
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
            makePlacementGhost(from: obj.entity, refs: refs)
            obj.entity.scale = SIMD3<Float>(repeating: obj.kind.carryScale)
            if obj.kind == .die {
                showMessage("Carrying the die — tap PLACE to roll it for a lucky boon!")
            } else {
                showMessage("Carrying the \(obj.kind.title.lowercased()) — tap PLACE to drop it as a barricade.")
            }
        }
        rebuildColliders(refs)
    }

    /// Where a carried pickup would land right now (shared by placement and
    /// the hologram preview).
    private func carriedPlacementTarget(_ refs: SceneRefs) -> SIMD3<Float> {
        let (origin, dir) = cameraRay(refs)
        let flatLen = simd_length(SIMD2<Float>(dir.x, dir.z))
        let flatDir = flatLen > 0.01 ? SIMD3<Float>(dir.x / flatLen, 0, dir.z / flatLen) : SIMD3<Float>(0, 0, -1)
        let base = arMode ? origin : playerPos
        var target = base + flatDir * 3.5
        target.x = max(-arenaHalfX + 1.2, min(arenaHalfX - 1.2, target.x))
        target.z = max(-arenaHalfZ + 1.0, min(arenaHalfZ - 1.0, target.z))
        target.y = max(0, groundHeight(x: target.x, z: target.z, feetY: 50,
                                       radius: 0.8, climb: 100, refs: refs))
        return target
    }

    /// Where the carried object would land if the player is aiming past the
    /// desk edge — nil when the drop point is safely on the desk.
    private func overboardTarget(_ refs: SceneRefs) -> SIMD3<Float>? {
        let (origin, dir) = cameraRay(refs)
        let flatLen = simd_length(SIMD2<Float>(dir.x, dir.z))
        let flatDir = flatLen > 0.01 ? SIMD3<Float>(dir.x / flatLen, 0, dir.z / flatLen) : SIMD3<Float>(0, 0, -1)
        let base = arMode ? origin : playerPos
        let target = base + flatDir * 3.5
        guard abs(target.x) > arenaHalfX || abs(target.z) > arenaHalfZ else { return nil }
        return SIMD3<Float>(target.x, max(0.5, base.y + 0.5), target.z)
    }

    private func placeCarried(_ refs: SceneRefs) {
        guard let obj = carried else { return }

        // Aiming past the desk edge throws the object overboard — books,
        // erasers, dice, anything carriable is gone for the rest of the run.
        if let spot = overboardTarget(refs) {
            obj.heldOrConsumed = true
            obj.collider = nil
            carried = nil
            obj.entity.removeFromParent()
            refs.dynamicRoot.addChild(obj.entity)
            obj.entity.position = spot
            obj.entity.orientation = obj.homeOrientation
            obj.entity.scale = .one
            let away = SIMD3<Float>(spot.x - playerPos.x, 0, spot.z - playerPos.z)
            let flat = simd_length(away)
            let push = flat > 0.01 ? away / flat * 6 : SIMD3<Float>(0, 0, -6)
            corpses.append(Corpse(entity: obj.entity, velocity: push + SIMD3<Float>(0, 1.5, 0)))
            rebuildColliders(refs)
            removePlacementGhost()
            showMessage("The \(obj.kind.title.lowercased()) tumbles off the desk — gone for good.")
            return
        }

        let target = carriedPlacementTarget(refs)

        obj.entity.removeFromParent()
        refs.root.addChild(obj.entity)
        obj.entity.position = target
        obj.entity.orientation = obj.homeOrientation
        obj.entity.scale = .one
        let size = obj.colliderSize
        obj.collider = BoxCollider(center: target + SIMD3<Float>(0, size.y / 2, 0), size: size)
        obj.heldOrConsumed = false
        carried = nil
        rebuildColliders(refs)
        removePlacementGhost()
        if obj.kind == .die { startDieRoll(obj) }
    }

    // MARK: - Placement hologram

    /// Clones whatever just landed on the carry mount into a translucent
    /// hologram that previews the drop spot each frame.
    private func makePlacementGhost(from entity: Entity, refs: SceneRefs) {
        removePlacementGhost()
        let ghost = entity.clone(recursive: true)
        ghost.scale = .one
        ghost.orientation = simd_quatf(angle: 0, axis: [0, 1, 0])
        ghost.components.set(OpacityComponent(opacity: 0.3))
        refs.dynamicRoot.addChild(ghost)
        placementGhost = ghost
    }

    /// Unit-length glowing line previewing where a carried tripwire would lie;
    /// stretched and oriented per frame.
    private func makeTripwireGhost(refs: SceneRefs) {
        removePlacementGhost()
        var mat = UnlitMaterial(color: UIColor.yellow)
        mat.blending = .transparent(opacity: .init(floatLiteral: 0.3))
        let line = ModelEntity(mesh: .generateBox(width: 1, height: 0.25, depth: 0.25),
                               materials: [mat])
        refs.dynamicRoot.addChild(line)
        placementGhost = line
    }

    private func removePlacementGhost() {
        placementGhost?.removeFromParent()
        placementGhost = nil
    }

    private func updatePlacementGhost(_ refs: SceneRefs) {
        guard let ghost = placementGhost else { return }
        if let device = carriedDevice {
            let target = placementSpot(refs)
            if device.kind == .tripwire {
                // Preview the wire laid perpendicular to the view direction.
                let (_, dir) = cameraRay(refs)
                let halfLen = max(3, simd_distance(device.endA, device.endB) / 2)
                let (a, b) = tripwireEndpoints(around: target, facing: dir, halfLen: halfLen)
                let span = b - a
                let len = max(0.5, simd_length(span))
                ghost.position = (a + b) / 2 + SIMD3<Float>(0, 0.45, 0)
                ghost.orientation = simd_quatf(angle: atan2f(-span.z, span.x), axis: [0, 1, 0])
                ghost.scale = [len, 1, 1]
            } else {
                ghost.position = target
                ghost.scale = SIMD3<Float>(repeating: device.deployedScale)
            }
        } else if carried != nil {
            // Preview hangs off the edge when the drop would discard the item.
            ghost.position = overboardTarget(refs) ?? carriedPlacementTarget(refs)
        } else {
            removePlacementGhost()
        }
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
            label = overboardTarget(refs) == nil
                ? "PLACE \(carried.kind.title.uppercased())"
                : "TOSS \(carried.kind.title.uppercased()) OFF THE DESK"
            aimedDevice = nil
        } else {
            updatePickupAimTargets(refs)
            label = pickupTargetLabel()
        }
        if pickupPrompt != label {
            pickupPrompt = label
        }
        // Offer an upgrade for the deployed defense under the crosshair.
        let newUpgrade: ConvertPrompt? = aimedDevice.flatMap { device in
            guard let cost = device.upgradeCost else { return nil }
            return ConvertPrompt(title: "UPGRADE → LV \(device.level + 1)",
                                 cost: cost, affordable: scrap >= cost)
        }
        if upgradePrompt != newUpgrade {
            upgradePrompt = newUpgrade
        }
    }

    private func pickupTargetLabel() -> String? {
        if let device = aimedDevice {
            return "PICK UP \(device.kind.title) LV \(device.level)"
        }
        if let obj = aimedPickup {
            return "PICK UP \(obj.kind.title.uppercased())"
        }
        return nil
    }

    private func updatePickupAimTargets(_ refs: SceneRefs) {
        let (origin, dir) = cameraRay(refs)
        // Candidates are ranked by how squarely the crosshair sits on them
        // (alignment), not by which generous aim sphere the ray enters first —
        // otherwise a big nearby object steals the prompt from the die you're
        // actually staring at.
        var bestPickup: (PickupObject, Float)?
        // Weapon sticks are excluded: they auto-scavenge on walk-over.
        for obj in refs.pickups where !obj.heldOrConsumed && !obj.kind.isWeaponStick {
            let center = obj.entity.position + SIMD3<Float>(0, 0.8, 0)
            guard flatDistance(origin, obj.entity.position) < 14 else { continue }
            if let align = aimAlignment(origin: origin, dir: dir, center: center,
                                        radius: obj.kind.aimRadius, maxDist: 16) {
                if bestPickup == nil || align > bestPickup!.1 { bestPickup = (obj, align) }
            }
        }
        // Deployed defenses can be grabbed and repositioned too. Generous
        // aim spheres (and several along a tripwire's length) so the pick-up
        // and upgrade prompts appear reliably whenever the crosshair is on one.
        var bestDevice: (DefenseDevice, Float)?
        for device in devices where !device.held {
            guard flatDistance(origin, device.pos) < 22 else { continue }
            let centers: [SIMD3<Float>]
            if device.kind == .tripwire {
                centers = [device.endA, (device.endA + device.endB) / 2, device.endB]
                    .map { $0 + SIMD3<Float>(0, 0.6, 0) }
            } else {
                centers = [device.pos + SIMD3<Float>(0, 1.2, 0)]
            }
            let radius: Float = (device.kind == .steam || device.kind == .glue) ? 4.0 : 3.5
            for center in centers {
                if let align = aimAlignment(origin: origin, dir: dir, center: center,
                                            radius: radius, maxDist: 25) {
                    if bestDevice == nil || align > bestDevice!.1 { bestDevice = (device, align) }
                }
            }
        }
        if let (device, deviceAlign) = bestDevice,
           bestPickup == nil || deviceAlign > bestPickup!.1 {
            aimedDevice = device
            aimedPickup = nil
        } else {
            aimedDevice = nil
            aimedPickup = bestPickup?.0
        }
    }

    /// How squarely the crosshair is on a target: the cosine of the angle
    /// between the view ray and the target's center, or nil when the ray
    /// misses the target's aim sphere entirely. Higher = closer to
    /// dead-center, independent of the sphere's size or distance.
    private func aimAlignment(origin: SIMD3<Float>, dir: SIMD3<Float>,
                              center: SIMD3<Float>, radius: Float,
                              maxDist: Float) -> Float? {
        guard let t = raySphereDistance(origin: origin, direction: dir,
                                        center: center, radius: radius),
              t < maxDist else { return nil }
        let to = center - origin
        let dist = simd_length(to)
        guard dist > 0.01 else { return 1 }
        return simd_dot(to / dist, dir)
    }

    /// Publishes the lucky-die recharge countdown for the HUD.
    private func updateDieRecharge() {
        let remaining = max(0, Int(ceil(nextDieRollAllowed - time)))
        if dieRecharge != remaining {
            dieRecharge = remaining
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

        let fastSwing = currentWeapon == .dualSticks || currentWeapon == .stormSticks
        attackAnim = max(0, attackAnim - dt * (fastSwing ? 8 : 4))
        let swing = sinf(attackAnim * .pi)
        refs.rapier.position.z = -0.55 - swing * 0.7       // thrust forward
        refs.slingshot.position.z = -0.6 + swing * 0.25    // recoil back
        refs.dualSticks.position.z = -0.5 - swing * 0.5    // quick jabs
        refs.extraWeapons[.needleBlaster]?.position.z = -0.55 - swing * 0.6   // stab + shot
        refs.extraWeapons[.stormSticks]?.position.z = -0.5 - swing * 0.5      // quick jabs
        refs.extraWeapons[.crossbow]?.position.z = -0.6 + swing * 0.3         // recoil back
        refs.extraWeapons[.needleBallista]?.position.z = -0.6 + swing * 0.35  // heavy recoil
        if let sprayCan = refs.extraWeapons[.sprayGun] {
            sprayCan.position.z = -0.55 + swing * 0.1
            // Squeeze tilt while spraying.
            sprayCan.orientation = simd_quatf(angle: -swing * 0.25, axis: [1, 0, 0])
        }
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
        let power = weaponDamage(currentWeapon)
        switch currentWeapon {
        case .rapier:
            // Generous cone, plus anything at point-blank range regardless
            // of angle.
            meleeCone(origin: origin, direction: direction,
                      closeRange: 2.0, range: 4.5, minDot: 0.25,
                      damage: power, knock: 5)
        case .dualSticks:
            // Rapid twin jabs: shorter reach than the rapier but a generous
            // cone and relentless cadence.
            meleeCone(origin: origin, direction: direction,
                      closeRange: 1.8, range: 3.9, minDot: 0.3,
                      damage: power, knock: 3)
        case .stormSticks:
            // Fusion: the electric swatter's wide crashing arc at full pencil
            // speed. Every swing slams the whole area, stuns, and arcs
            // lightning onward from the first victim.
            spawnSwatShock(electric: true, refs: refs, origin: origin, direction: direction)
            var stormVictims: [EnemyUnit] = []
            for unit in enemies where !unit.dead {
                let to = unit.center - origin
                let dist = simd_length(to)
                if dist < 2.2 || (dist < 5.2 && simd_dot(to / dist, direction) > 0.1) {
                    stormVictims.append(unit)
                }
            }
            for unit in stormVictims {
                unit.knockback += direction * 7
                unit.stunnedUntil = time + 0.5
                damage(unit, power, impulseFrom: origin)
            }
            if let first = stormVictims.first {
                chainLightning(from: first, damage: 18, stun: 0.5)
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
                damage(unit, power, impulseFrom: origin)
                if electric { chainLightning(from: unit, damage: 30, stun: 0.8) }
            }
        case .slingshot:
            launchPellets(origin: origin, direction: direction, refs: refs,
                          speed: 42, damage: power, pierce: 0)
        case .crossbow:
            // Staple bolt: slower cadence, flies flat and fast, and punches
            // through up to three extra enemies.
            launchProjectile(origin: origin, direction: direction, refs: refs,
                             speed: 55, damage: power, pierce: 3)
        case .needleBlaster:
            // Fusion: a rapier thrust AND a piercing needle every attack.
            meleeCone(origin: origin, direction: direction,
                      closeRange: 2.0, range: 4.5, minDot: 0.25,
                      damage: power, knock: 5)
            launchPellets(origin: origin, direction: direction, refs: refs,
                          speed: 48, damage: power * 0.8, pierce: 2)
        case .needleBallista:
            // Fusion: a stab AND a massive skewering needle every attack.
            meleeCone(origin: origin, direction: direction,
                      closeRange: 2.0, range: 4.5, minDot: 0.25,
                      damage: power, knock: 6)
            launchPellets(origin: origin, direction: direction, refs: refs,
                          speed: 60, damage: power, pierce: 4)
        case .sprayGun:
            fireSpray(refs: refs, origin: origin, direction: direction, damage: power)
        }
    }

    /// Shared melee cone hit test used by the stabbing weapons.
    private func meleeCone(origin: SIMD3<Float>, direction: SIMD3<Float>,
                           closeRange: Float, range: Float, minDot: Float,
                           damage amount: Double, knock: Float) {
        for unit in enemies where !unit.dead {
            let to = unit.center - origin
            let dist = simd_length(to)
            if dist < closeRange || (dist < range && simd_dot(to / dist, direction) > minDot) {
                // Shove survivors back; killed enemies get launched.
                unit.knockback += direction * knock
                damage(unit, amount, impulseFrom: origin)
            }
        }
    }

    /// Arcs electricity from a struck enemy to its nearest living neighbor.
    private func chainLightning(from unit: EnemyUnit, damage amount: Double, stun: Double) {
        guard let chained = enemies.filter({ !$0.dead && $0 !== unit }).min(by: {
            simd_distance($0.center, unit.center) < simd_distance($1.center, unit.center)
        }), simd_distance(chained.center, unit.center) < 5 else { return }
        chained.stunnedUntil = time + stun
        damage(chained, amount, impulseFrom: unit.center)
    }

    /// Slingshot-family shot: one pellet normally, a 3-pellet shotgun spread
    /// with Scatter Bands. Side pellets skip aim assist so they actually fan
    /// out instead of converging on one target.
    private func launchPellets(origin: SIMD3<Float>, direction: SIMD3<Float>,
                               refs: SceneRefs, speed: Float,
                               damage amount: Double, pierce: Int) {
        launchProjectile(origin: origin, direction: direction, refs: refs,
                         speed: speed, damage: amount, pierce: pierce)
        guard hasScatter else { return }
        for angle: Float in [-0.14, 0.14] {
            let spread = simd_quatf(angle: angle, axis: [0, 1, 0]).act(direction)
            launchProjectile(origin: origin, direction: spread, refs: refs,
                             speed: speed, damage: amount * 0.6, pierce: pierce,
                             assist: false)
        }
    }

    /// Fires a pellet/bolt with slingshot-style aim assist.
    private func launchProjectile(origin: SIMD3<Float>, direction: SIMD3<Float>,
                                  refs: SceneRefs, speed: Float,
                                  damage amount: Double, pierce: Int,
                                  assist: Bool = true) {
        // Aim assist: if an enemy is within ~8 degrees of the crosshair,
        // snap the shot onto it.
        var aimDir = direction
        var bestDot = cosf(8 * .pi / 180)
        for unit in enemies where assist && !unit.dead && !isUntouchable(unit) {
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
        projectiles.append(Projectile(entity: pellet, velocity: aimDir * speed,
                                      life: 2.5, damage: amount, pierce: pierce))
    }

    /// The spray wielded as a weapon: each attack burns one charge from the
    /// crafted stock.
    private func fireSpray(refs: SceneRefs, origin: SIMD3<Float>,
                           direction: SIMD3<Float>, damage amount: Double) {
        guard stock[.spray, default: 0] > 0 else { return }
        stock[.spray, default: 0] -= 1
        sprayCone(color: UIColor(red: 0.2, green: 0.85, blue: 0.7, alpha: 1),
                  refs: refs, origin: origin, direction: direction)
        for unit in enemies where !unit.dead {
            let to = unit.center - origin
            let dist = simd_length(to)
            guard dist < 12, simd_dot(to / max(dist, 0.01), direction) > 0.55 else { continue }
            if unit.kind == .glider {
                damage(unit, 1000, impulseFrom: origin)   // soggy paper drops instantly
            } else {
                unit.knockback += direction * 4
                damage(unit, amount, impulseFrom: origin)
            }
        }
        if stock[.spray, default: 0] <= 0 {
            showMessage("Spray can empty — craft another at the bench!")
            selectWeapon(availableWeapons.first ?? .rapier)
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
                // Hit an enemy? Piercing bolts pass through and keep going.
                // Burrowed worms are safely underground — bolts fly over.
                for unit in enemies where !unit.dead && !isUntouchable(unit) {
                    let unitID = ObjectIdentifier(unit)
                    guard !proj.hitUnits.contains(unitID) else { continue }
                    if simd_distance(pos, unit.center) < unit.kind.radius + 0.9 {
                        unit.knockback += simd_normalize(proj.velocity) * 4
                        damage(unit, proj.damage, impulseFrom: pos)
                        if proj.pierce > 0 {
                            proj.pierce -= 1
                            proj.hitUnits.insert(unitID)
                        } else {
                            remove = true
                            break
                        }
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
            updateBurrowing(unit, refs: refs)
            switch unit.kind {
            case .wasp:
                updateWasp(unit, dt: dt, refs: refs, playerCenter: playerCenter)
            case .glider:
                updateGlider(unit, dt: dt, refs: refs)
            case .waspHive, .antNest:
                updateSpawnerStructure(unit, refs: refs)
            default:
                updateGroundEnemy(unit, dt: dt, refs: refs, playerCenter: playerCenter)
            }
            guard !unit.dead else { continue }
            // Queens birth a fresh swarmer every few seconds.
            if unit.kind == .queen, time >= unit.nextBirthAllowed {
                unit.nextBirthAllowed = time + 7
                if enemies.count < 60 {
                    spawnEnemy(.swarmer, refs: refs, at: unit.pos + SIMD3<Float>(0, 0, 1.5))
                    showMessage("The queen births another swarmer!", duration: 2)
                }
            }
            // Spiders fling webbing at the player every few seconds.
            if unit.kind == .spider, time >= unit.nextBirthAllowed {
                unit.nextBirthAllowed = time + 7
                if flatDistance(unit.pos, playerPos) < 16 {
                    webbedUntil = time + 2.5
                    spawnZap(from: unit.center, to: playerPos + SIMD3<Float>(0, 0.9, 0),
                             refs: refs, color: UIColor.white)
                    showMessage("The spider webs you — movement slowed!", duration: 2.5)
                }
            }
            // Worms sink below the surface while burrowed, leaving only a
            // squashed mound you can't hit.
            if unit.kind == .worm {
                unit.entity.position = unit.pos + SIMD3<Float>(0, unit.burrowed ? -0.55 : 0, 0)
                unit.entity.scale = unit.burrowed ? [1, 0.25, 1] : .one
            } else {
                unit.entity.position = unit.pos
            }
            updateMandibles(unit)
            updateHealthBar(unit, camPos: camPos)
        }

        let killed = enemies.contains { $0.dead }
        if killed {
            enemies.removeAll { $0.dead }
        }
        syncEnemiesRemaining()
    }

    /// Worms alternate between the surface and digging into the desk. While
    /// burrowed they're untargetable, move faster, and can't be hurt — they
    /// pop back up when their timer flips or when they reach the beacon.
    private func updateBurrowing(_ unit: EnemyUnit, refs: SceneRefs) {
        guard unit.kind == .worm else { return }
        if unit.nextBurrowToggle == 0 {
            unit.nextBurrowToggle = time + Double.random(in: 2...4)
        }
        if time >= unit.nextBurrowToggle {
            unit.burrowed.toggle()
            unit.nextBurrowToggle = time + (unit.burrowed ? Double.random(in: 2.5...4)
                                                          : Double.random(in: 3.5...5.5))
        }
        // Surface to bite: no gnawing from underground.
        if unit.burrowed, flatDistance(unit.pos, refs.beaconPos) < 2.6 {
            unit.burrowed = false
            unit.nextBurrowToggle = time + Double.random(in: 3.5...5.5)
        }
    }

    /// True when a unit can't currently be hit or targeted.
    private func isUntouchable(_ unit: EnemyUnit) -> Bool {
        unit.kind == .worm && unit.burrowed
    }

    /// Hive/nest bosses never move — they cling to the desk edge and pump out
    /// their respective bugs until the structure itself is destroyed.
    private func updateSpawnerStructure(_ unit: EnemyUnit, refs: SceneRefs) {
        // Throb so the structure reads as alive.
        unit.entity.scale = SIMD3<Float>(repeating: 1 + 0.05 * sinf(Float(time) * 2 + unit.bobPhase))
        guard time >= unit.nextBirthAllowed else { return }
        unit.nextBirthAllowed = time + 4.5
        guard enemies.count < 60 else { return }
        // Offspring emerge on the beacon-facing side, so an edge-hugging
        // structure never drops them straight off the desk.
        let toBeacon = refs.beaconPos - unit.pos
        let flat = simd_length(SIMD2<Float>(toBeacon.x, toBeacon.z))
        let dir = flat > 0.01 ? SIMD3<Float>(toBeacon.x / flat, 0, toBeacon.z / flat)
                              : SIMD3<Float>(0, 0, 1)
        if unit.kind == .waspHive {
            spawnEnemy(.wasp, refs: refs, at: unit.pos + dir * 2 + SIMD3<Float>(0, 2.0, 0))
        } else {
            spawnEnemy(Bool.random() ? .crawler : .swarmer, refs: refs, at: unit.pos + dir * 2)
        }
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
        unit.pos += dir * unit.speed * dt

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

    /// Wasps ignore the beacon and dive-bomb the player, stinging on contact.
    private func updateWasp(_ unit: EnemyUnit, dt: Float, refs: SceneRefs,
                            playerCenter: SIMD3<Float>) {
        let stunned = time < unit.stunnedUntil
        unit.chewing = false
        let target = decoyActive ? decoyPos : playerCenter

        if !stunned {
            let to = target - unit.pos
            let dist = simd_length(to)
            if dist > 1.2 {
                let dir = to / dist
                unit.pos += dir * unit.speed * dt
                faceDirection(unit, SIMD3<Float>(dir.x, 0, dir.z))
            }
            // Angry hover bob.
            unit.pos.y += sinf(Float(time) * 9 + unit.bobPhase) * 0.6 * dt
            unit.pos.y = max(0.6, unit.pos.y)
        }

        // Knockback from hits.
        if simd_length_squared(unit.knockback) > 0.001 {
            unit.pos += unit.knockback * dt
            unit.knockback *= max(0, 1 - dt * 4)
        }

        // Sting on contact.
        if !decoyActive, simd_distance(unit.center, playerCenter) < 1.6 {
            hurtPlayer(unit.kind.playerDPS * Double(dt))
            unit.chewing = true
        }
    }

    private func updateGroundEnemy(_ unit: EnemyUnit, dt: Float, refs: SceneRefs,
                                   playerCenter: SIMD3<Float>) {
        let stunned = time < unit.stunnedUntil
        unit.chewing = false

        // Hazard: steam zones slow and scald ground units. Burrowed worms
        // tunnel safely beneath every surface hazard.
        var slowFactor: Float = 1
        for steam in defenses where steam.kind == .steam && !steam.held && !unit.burrowed {
            if flatDistance(unit.pos, steam.pos) < Config.mugRadius * steam.reach {
                slowFactor = min(slowFactor, Config.mugSlowFactor)
                damage(unit, Config.mugDPS * steam.power * Double(dt))
                if unit.dead { return }
            }
        }

        // Hazard: glue traps all but stop anything wading through.
        for glue in defenses where glue.kind == .glue && !glue.held && !unit.burrowed {
            if flatDistance(unit.pos, glue.pos) < Config.glueRadius * glue.reach {
                slowFactor = min(slowFactor, Config.glueSlowFactor)
            }
        }

        // Hazard: electrified tripwires zap and stun.
        for trip in defenses where trip.kind == .tripwire && !trip.held && !unit.burrowed {
            if time >= unit.nextZapAllowed,
               pointToSegmentDistanceXZ(unit.pos, trip.endA, trip.endB) < 1.0,
               unit.pos.y < 1.5 {
                damage(unit, Config.cableDamage * trip.power)
                if unit.dead { return }
                unit.stunnedUntil = time + Config.cableStun
                unit.nextZapAllowed = time + max(0.8, Config.cableRearmTime - 0.25 * Double(trip.level - 1))
            }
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
            if targetDist < 2.2 && gnawsBeacon && !unit.burrowed {
                // In gnawing range: stop and chew on the beacon.
                damageBeacon(unit.kind.beaconDPS * Double(dt))
                unit.chewing = true
            } else if targetDist < 2.0 && decoyActive {
                // Mesmerized by the fake beacon: mill around it harmlessly.
            } else {
                let flat = SIMD3<Float>(target.x - unit.pos.x, 0, target.z - unit.pos.z)
                let dist = simd_length(flat)
                let dir = dist > 0.01 ? flat / dist : SIMD3<Float>(0, 0, 1)
                // Burrowed worms tunnel fast, under every hazard's reach.
                let burrowBoost: Float = unit.burrowed ? 1.8 : 1
                let speed = unit.speed * slowFactor * burrowBoost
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

        // Contact damage to the player (not from underground).
        if unit.kind.playerDPS > 0, !unit.burrowed,
           simd_distance(unit.center, playerCenter) < 1.6 + max(0, unit.kind.radius - 0.8) {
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
        guard !unit.dead, !isUntouchable(unit) else { return }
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
            // Chance to drop a crafting material where they fell. Batteries
            // are rare but DO drop — they're no longer limited to the one
            // scattered at level start.
            if let refs, Float.random(in: 0...1) < 0.4, abs(unit.pos.x) < arenaHalfX, abs(unit.pos.z) < arenaHalfZ {
                let drop: MaterialKind
                if Float.random(in: 0...1) < 0.12 {
                    drop = .battery
                } else {
                    switch unit.kind {
                    case .crawler: drop = [MaterialKind.metal, .rubber, .match].randomElement()!
                    case .glider: drop = [MaterialKind.droplet, .fluff].randomElement()!
                    case .swarmer: drop = [MaterialKind.fluff, .rubber].randomElement()!
                    case .wasp: drop = [MaterialKind.droplet, .match].randomElement()!
                    case .toyCar: drop = [MaterialKind.metal, .rubber, .battery].randomElement()!
                    case .roach: drop = [MaterialKind.metal, .match, .rubber].randomElement()!
                    case .worm: drop = [MaterialKind.fluff, .droplet].randomElement()!
                    case .queen, .spider, .waspHive, .antNest: drop = .battery
                    }
                }
                spawnMaterial(drop, at: [unit.pos.x, max(0, unit.pos.y), unit.pos.z], refs: refs)
            }
            // Bosses always burst into bonus loot.
            if let refs, unit.kind == .queen || unit.kind == .spider || unit.kind.isStructure {
                for _ in 0..<3 {
                    let offset = SIMD3<Float>(Float.random(in: -2...2), 0, Float.random(in: -2...2))
                    var spot = unit.pos + offset
                    spot.x = max(-arenaHalfX + 1, min(arenaHalfX - 1, spot.x))
                    spot.z = max(-arenaHalfZ + 1, min(arenaHalfZ - 1, spot.z))
                    spot.y = max(0, spot.y)
                    spawnMaterial(MaterialKind.allCases.randomElement()!, at: spot, refs: refs)
                }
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
        let hurt = unit.hp < unit.maxHP
        if bar.isEnabled != hurt { bar.isEnabled = hurt }
        guard hurt else { return }
        bar.position = unit.pos + SIMD3<Float>(0, unit.kind.centerLift * 2 + 0.9, 0)
        bar.orientation = simd_quatf(angle: atan2f(camPos.x - unit.pos.x, camPos.z - unit.pos.z),
                                     axis: [0, 1, 0])
        let frac = Float(max(0, unit.hp / unit.maxHP))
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

    private func nearestEnemy(to point: SIMD3<Float>, maxDist: Float,
                              skipStructures: Bool = false) -> EnemyUnit? {
        var best: EnemyUnit?
        var bestDist = maxDist
        for unit in enemies where !unit.dead && !isUntouchable(unit) {
            if skipStructures && unit.kind.isStructure { continue }
            let d = simd_distance(unit.center, point)
            if d < bestDist {
                bestDist = d
                best = unit
            }
        }
        return best
    }

    // MARK: - Defenses

    private func updateTurrets(dt: Float, refs: SceneRefs) {
        for turret in defenses where turret.kind == .turret {
            guard let beam = turret.beam else { continue }
            if turret.held {
                beam.isEnabled = false
                turret.spotlight?.isEnabled = false
                continue
            }
            turret.spotlight?.isEnabled = true
            let head = turret.pos + SIMD3<Float>(0, 2.8, 0)
            // Hive/nest structures are immune to turret fire — skip them.
            if let target = nearestEnemy(to: head, maxDist: Config.lampRange * turret.reach,
                                         skipStructures: true) {
                let to = target.center - head
                let len = simd_length(to)
                beam.isEnabled = true
                beam.position = head + to / 2
                beam.orientation = simd_quatf(from: [0, 1, 0], to: to / len)
                beam.scale = [1, len, 1]
                turret.spotlight?.look(at: target.center, from: head, relativeTo: nil)
                damage(target, Config.lampDPS * turret.power * Double(dt))
            } else {
                beam.isEnabled = false
            }
        }

        // Staple turrets: slower, chunkier — they spit staple bolts.
        for stapler in defenses where stapler.kind == .stapler && !stapler.held {
            guard time >= stapler.nextFireAllowed else { continue }
            let muzzle = stapler.pos + SIMD3<Float>(0, 1.3, 0)
            guard let target = nearestEnemy(to: muzzle,
                                            maxDist: Config.staplerRange * stapler.reach,
                                            skipStructures: true) else { continue }
            stapler.nextFireAllowed = time + Config.staplerInterval
            let dir = simd_normalize(target.center - muzzle)
            stapler.entity.orientation = simd_quatf(angle: atan2f(dir.x, dir.z) - .pi / 2,
                                                    axis: [0, 1, 0])
            let bolt = DeskScene.makeProjectile()
            bolt.position = muzzle + dir * 0.6
            refs.dynamicRoot.addChild(bolt)
            projectiles.append(Projectile(entity: bolt, velocity: dir * 38, life: 2,
                                          damage: Config.staplerDamage * stapler.power,
                                          pierce: 0))
        }
    }

    // MARK: - Auto-Basher drone

    /// The bought drone orbits the player and automatically bonks the nearest
    /// enemy in reach.
    private func updateAutoHitter(_ refs: SceneRefs) {
        guard hasAutoHitter else { return }
        if autoHitterEntity == nil || autoHitterEntity?.parent == nil {
            let drone = DeskScene.makeAutoDrone()
            refs.dynamicRoot.addChild(drone)
            autoHitterEntity = drone
        }
        guard let drone = autoHitterEntity else { return }
        let angle = Float(time) * 1.8
        drone.position = playerPos + SIMD3<Float>(cosf(angle) * 2.2,
                                                  2.0 + sinf(Float(time) * 3) * 0.25,
                                                  sinf(angle) * 2.2)
        drone.orientation = simd_quatf(angle: -angle, axis: [0, 1, 0])
        if time >= nextAutoHitAllowed,
           let target = nearestEnemy(to: playerPos + SIMD3<Float>(0, 0.9, 0), maxDist: 8) {
            nextAutoHitAllowed = time + 0.8
            spawnZap(from: drone.position, to: target.center, refs: refs)
            damage(target, 24 * ascensionDamageMult, impulseFrom: drone.position)
        }
    }

    /// Brief glowing bolt between two points (drone bonks, spider webs).
    private func spawnZap(from a: SIMD3<Float>, to b: SIMD3<Float>, refs: SceneRefs,
                          color: UIColor = .cyan) {
        let d = b - a
        let len = max(0.1, simd_length(d))
        let bolt = ModelEntity(mesh: .generateCylinder(height: 1, radius: 0.06),
                               materials: [DeskScene.glow(color)])
        bolt.position = (a + b) / 2
        bolt.orientation = simd_quatf(from: [0, 1, 0], to: d / len)
        bolt.scale = [1, len, 1]
        refs.dynamicRoot.addChild(bolt)
        timedFX.append((bolt, time + 0.12))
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
        addTurretDevice(at: spot, refs: refs)
    }

    private func revertConversions(_ refs: SceneRefs) {
        if !originalBulbMaterials.isEmpty {
            refs.lampBulb.model?.materials = originalBulbMaterials
        }
        // Carried devices live on the carry mount, not dynamicRoot, so
        // detach every device entity explicitly.
        for device in defenses {
            device.entity.removeFromParent()
            device.beam?.removeFromParent()
            device.spotlight?.removeFromParent()
        }
        defenses = []
        carriedDevice = nil
        aimedDevice = nil
        upgradePrompt = nil
        removePlacementGhost()
        // Bring the consumed originals back for the fresh run.
        for interactable in refs.interactables {
            interactable.converted = false
            interactable.entity?.isEnabled = true
        }
    }

    // MARK: - Waves

    /// Between-wave breather length, adjustable in Settings (3–15 s).
    private var waveBreakDuration: Double {
        let stored = UserDefaults.standard.double(forKey: GameSettings.waveBreakKey)
        return stored == 0 ? 8 : min(15, max(3, stored))
    }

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
                // Later waves still ramp up in bursts, but gently — a wave
                // should be a fight, not a ten-second dump of the whole queue.
                let batch = min(queue.count, min(4, 1 + max(0, waveNumber - 7) / 3))
                for _ in 0..<batch {
                    spawnEnemy(queue.removeFirst(), refs: refs)
                }
                nextIn = max(0.45, 0.9 - 0.04 * Double(max(0, waveNumber - 1)))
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
                    // The run is complete — its save would only replay it.
                    UserDefaults.standard.removeObject(forKey: RunSave.defaultsKey)
                } else {
                    showMessage("Wave \(waveNumber) cleared! +\(Config.waveClearBonus) scrap · progress autosaved.", duration: 5)
                    scatterWaveLoot(refs)
                    waveState = .countdown(waveBreakDuration)
                    autosave()
                }
            }
        }
    }

    /// Fresh materials between waves so crafting stays alive late-game —
    /// including a guaranteed battery every other wave.
    private func scatterWaveLoot(_ refs: SceneRefs) {
        var loot: [MaterialKind] = (0..<3).map { _ in MaterialKind.allCases.randomElement()! }
        if waveNumber % 2 == 0 { loot.append(.battery) }
        for kind in loot {
            let x = Float.random(in: -(arenaHalfX - 2)...(arenaHalfX - 2))
            let z = Float.random(in: -(arenaHalfZ - 2)...(arenaHalfZ - 2))
            let y = max(0, groundHeight(x: x, z: z, feetY: 50, radius: 0.4, climb: 100, refs: refs))
            spawnMaterial(kind, at: [x, y, z], refs: refs)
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

    /// Late-game specials layered on top of the wave table: wasps from wave 3,
    /// toy cars and roaches from wave 4, worms from wave 5, a queen ant every
    /// third wave from 5, and a spider boss every third wave from 7.
    private func specials(forWave n: Int)
        -> (wasps: Int, cars: Int, queens: Int, roaches: Int, worms: Int, spiders: Int,
            hives: Int, nests: Int) {
        let wasps = n >= 3 ? min(6, (n - 2) * 2) : 0
        let cars = n >= 4 ? min(4, n - 3) : 0
        let queens = (n >= 5 && (n - 5) % 3 == 0) ? 1 : 0
        let roaches = n >= 4 ? min(6, n - 3) : 0
        let worms = n >= 5 ? min(5, n - 4) : 0
        let spiders = (n >= 7 && (n - 7) % 3 == 0) ? 1 : 0
        // Boss structures: a wasp hive or ant nest clings to the desk edge
        // every fourth wave from 6 (alternating), endlessly spawning its bugs
        // until the player tears it down.
        let hives = (n >= 6 && (n - 6) % 8 == 0) ? 1 : 0
        let nests = (n >= 10 && (n - 10) % 8 == 0) ? 1 : 0
        return (wasps, cars, queens, roaches, worms, spiders, hives, nests)
    }

    private func startWave(_ refs: SceneRefs) {
        waveNumber += 1
        var spec = waveSpec(forWave: waveNumber)
        let extra = specials(forWave: waveNumber)
        spec.wasps = max(spec.wasps, extra.wasps)
        spec.cars = max(spec.cars, extra.cars)
        spec.queens = max(spec.queens, extra.queens)
        spec.roaches = max(spec.roaches, extra.roaches)
        spec.worms = max(spec.worms, extra.worms)
        spec.spiders = max(spec.spiders, extra.spiders)

        var queue: [EnemyKind] = []
        queue.append(contentsOf: Array(repeating: EnemyKind.crawler, count: spec.crawlers))
        queue.append(contentsOf: Array(repeating: EnemyKind.glider, count: spec.gliders))
        queue.append(contentsOf: Array(repeating: EnemyKind.swarmer, count: spec.swarmers))
        queue.append(contentsOf: Array(repeating: EnemyKind.wasp, count: spec.wasps))
        queue.append(contentsOf: Array(repeating: EnemyKind.toyCar, count: spec.cars))
        queue.append(contentsOf: Array(repeating: EnemyKind.roach, count: spec.roaches))
        queue.append(contentsOf: Array(repeating: EnemyKind.worm, count: spec.worms))
        queue.shuffle()
        // Boss structures latch onto the desk edge first, so their spawn
        // stream starts pressuring immediately.
        queue.insert(contentsOf: Array(repeating: EnemyKind.waspHive, count: extra.hives), at: 0)
        queue.insert(contentsOf: Array(repeating: EnemyKind.antNest, count: extra.nests), at: 0)
        // Bosses stride in last, after their escort.
        queue.append(contentsOf: Array(repeating: EnemyKind.queen, count: spec.queens))
        queue.append(contentsOf: Array(repeating: EnemyKind.spider, count: spec.spiders))
        waveState = .spawning(queue, 0.2)
        if extra.hives > 0 {
            showMessage("Wave \(waveNumber) — a WASP HIVE grips the desk edge! Your turrets can't hurt it — tear it down yourself!", duration: 6)
        } else if extra.nests > 0 {
            showMessage("Wave \(waveNumber) — an ANT NEST erupts at the desk edge! Your turrets can't hurt it — tear it down yourself!", duration: 6)
        } else if spec.spiders > 0 {
            showMessage("Wave \(waveNumber) — A GIANT SPIDER descends! Watch for its webs!", duration: 5)
        } else if spec.queens > 0 {
            showMessage("Wave \(waveNumber) — A QUEEN ANT approaches! Defend the Home Beacon!", duration: 5)
        } else if spec.worms > 0 && waveNumber == 5 {
            showMessage("Wave \(waveNumber) — worms are tunneling in! They can't be hit underground.", duration: 5)
        } else {
            showMessage("Wave \(waveNumber) — defend the Home Beacon!")
        }
    }

    private func spawnEnemy(_ kind: EnemyKind, refs: SceneRefs, at fixed: SIMD3<Float>? = nil) {
        guard var pos = fixed ?? refs.spawnPoints.randomElement() else { return }
        if fixed == nil {
            pos.x += Float.random(in: -1.2...1.2)
            pos.z += Float.random(in: -0.8...0.8)
            if kind.flies {
                // Fliers launch from beyond the desk edge at cruise altitude —
                // spawning higher made them visibly plummet on arrival.
                pos = SIMD3<Float>(pos.x * 1.25, 2.8, pos.z * 1.25)
            } else {
                // Ground spawns must be on the desk, or they'd fall immediately
                // now that enemies obey gravity.
                pos.x = max(-arenaHalfX + 1.2, min(arenaHalfX - 1.2, pos.x))
                pos.z = max(-arenaHalfZ + 1.0, min(arenaHalfZ - 1.0, pos.z))
            }
        }
        let entity = DeskScene.makeEnemy(kind)
        entity.position = pos
        refs.dynamicRoot.addChild(entity)

        // Mobs toughen up sharply with every wave (the quadratic term keeps
        // late-game bugs from being one-shot even by maxed weapons);
        // transcension permanently halves their HP per level.
        let w = Double(max(0, waveNumber - 1))
        let hpMult = (1 + 0.15 * w + 0.02 * w * w) * easeMult
        let speedMult = min(1.6, 1 + 0.04 * Float(max(0, waveNumber - 1)))
        let unit = EnemyUnit(kind: kind, entity: entity, pos: pos,
                             hpMult: hpMult, speedMult: speedMult)
        unit.nextBirthAllowed = time + 5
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
        sprayFX.removeAll()
        decoyEntity = nil
        decoyExpiry = 0
        traps.removeAll()
        scatterMaterials(refs)
    }

    /// Sprinkles crafting materials around the arena at level start.
    private func scatterMaterials(_ refs: SceneRefs) {
        let pool: [MaterialKind] = [.metal, .metal, .metal, .rubber, .rubber,
                                    .fluff, .fluff, .droplet, .droplet,
                                    .battery, .battery, .match]
        for kind in pool {
            let x = Float.random(in: -(arenaHalfX - 2)...(arenaHalfX - 2))
            let z = Float.random(in: -(arenaHalfZ - 2)...(arenaHalfZ - 2))
            let y = max(0, groundHeight(x: x, z: z, feetY: 50, radius: 0.4, climb: 100, refs: refs))
            spawnMaterial(kind, at: [x, y, z], refs: refs)
        }
    }

    private func spawnMaterial(_ kind: MaterialKind, at pos: SIMD3<Float>, refs: SceneRefs) {
        // Stack onto a nearby orb of the same kind instead of spawning yet
        // another entity — late-game loot piles were tanking the frame rate.
        // A stacked orb grows so its value reads at a glance.
        for index in materialDrops.indices where materialDrops[index].kind == kind {
            if flatDistance(materialDrops[index].entity.position, pos) < 3 {
                materialDrops[index].count += 1
                let grow = 1 + 0.18 * Float(min(5, materialDrops[index].count - 1))
                materialDrops[index].entity.scale = SIMD3<Float>(repeating: grow)
                return
            }
        }
        let orb = DeskScene.makeMaterialOrb(kind)
        orb.position = pos
        refs.dynamicRoot.addChild(orb)
        materialDrops.append((kind, orb, 1))
    }

    /// Walk-over collection, with spin/bob so the orbs read as loot. With the
    /// scrap magnet crafted, nearby orbs fly to the player on their own.
    private func updateMaterials(dt: Float, refs: SceneRefs) {
        guard !materialDrops.isEmpty else { return }
        let reach: Float = arMode ? 3.0 : 1.8
        let magnetRange: Float = 9
        var collected: [Int] = []
        for (index, drop) in materialDrops.enumerated() {
            drop.entity.orientation = simd_quatf(angle: Float(time) * 2 + Float(index), axis: [0, 1, 0])
            if hasMagnet {
                let toPlayer = playerPos - drop.entity.position
                let dist = simd_length(toPlayer)
                if dist < magnetRange, dist > 0.01 {
                    drop.entity.position += toPlayer / dist * min(14 * dt, dist)
                }
            }
            if simd_distance(drop.entity.position, playerPos) < reach ||
               flatDistance(drop.entity.position, playerPos) < reach * 0.8 {
                collected.append(index)
            }
        }
        guard !collected.isEmpty else { return }
        for index in collected.reversed() {
            let drop = materialDrops.remove(at: index)
            drop.entity.removeFromParent()
            materials[drop.kind, default: 0] += drop.count
            if drop.count > 1 {
                showMessage("Picked up ×\(drop.count) \(drop.kind.displayName.lowercased())!", duration: 1.5)
            }
        }
    }

    func canCraft(_ recipe: Recipe) -> Bool {
        if recipe.id == .swatter && (hasSwatter || hasElectricSwatter) { return false }
        if recipe.id == .electricSwatter && (!hasSwatter || hasElectricSwatter) { return false }
        if recipe.id == .crossbow && hasCrossbow { return false }
        if recipe.id == .magnet && hasMagnet { return false }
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
            showMessage("Fly Swatter crafted — tap it in the hotbar to equip!")
        case .electricSwatter:
            hasElectricSwatter = true
            showMessage("Electric Swatter crafted — it stuns and chains!")
        case .crossbow:
            hasCrossbow = true
            showMessage("Paperclip Crossbow crafted — its bolts pierce through enemy lines!")
        case .magnet:
            hasMagnet = true
            showMessage("Scrap Magnet crafted — nearby materials now fly straight to you!")
        case .spray:
            stock[.spray, default: 0] += recipe.uses
            showMessage("Spray can ready — equip it from the weapon hotbar!")
        case .shoe:
            stock[.shoe, default: 0] += recipe.uses
            showMessage("THE SHOE is ready. Use it wisely.")
        case .decoy:
            stock[.decoy, default: 0] += recipe.uses
            showMessage("Fake Beacon ready — place it to taunt the swarm.")
        case .trap:
            stock[.trap, default: 0] += recipe.uses
            showMessage("Poison Traps ready — drop them in a chokepoint.")
        case .scrapPress:
            scrap += 20
            showMessage("Materials pressed into +20 scrap!")
        case .ascensionShard:
            ascensionShards += 1
            showMessage("Ascension Shard forged — ascending now costs \(ascensionPrice) scrap at the bench.")
        }
        autosave()
    }

    /// How many of a stackable recipe the current materials could afford.
    func maxCraftCount(_ recipe: Recipe) -> Int {
        guard recipe.isStackable else { return canCraft(recipe) ? 1 : 0 }
        var count = Int.max
        for (kind, needed) in recipe.costs {
            count = min(count, materials[kind, default: 0] / needed)
        }
        return count == Int.max ? 0 : count
    }

    /// One-tap MAX buy: craft as many of a stackable recipe as the materials
    /// allow, with a single message and autosave.
    func craftMax(_ recipe: Recipe) {
        guard phase == .playing, recipe.isStackable else { return }
        let count = maxCraftCount(recipe)
        guard count > 0 else { return }
        for (kind, needed) in recipe.costs {
            materials[kind, default: 0] -= needed * count
        }
        switch recipe.id {
        case .spray:
            stock[.spray, default: 0] += recipe.uses * count
            showMessage("×\(count) spray cans filled — \(recipe.uses * count) charges added!")
        case .shoe:
            stock[.shoe, default: 0] += recipe.uses * count
            showMessage("×\(count) Shoes readied. Use them wisely.")
        case .decoy:
            stock[.decoy, default: 0] += recipe.uses * count
            showMessage("×\(count) Fake Beacons ready to place.")
        case .trap:
            stock[.trap, default: 0] += recipe.uses * count
            showMessage("\(recipe.uses * count) Poison Traps ready to drop.")
        case .scrapPress:
            scrap += 20 * count
            showMessage("Spare materials pressed into +\(20 * count) scrap!")
        case .ascensionShard:
            ascensionShards += count
            showMessage("×\(count) Ascension Shards forged — ascending now costs \(ascensionPrice) scrap at the bench.")
        default:
            break
        }
        autosave()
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
                if unit.kind == .glider {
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
        // Starts narrow at the nozzle and billows outward (animated per frame).
        cone.scale = [1, length * 0.3, 1]
        refs.dynamicRoot.addChild(cone)
        sprayFX.append((cone, time, 0.45))
    }

    /// Billowing spray animation: the cone swells to full size while fading,
    /// so the blast reads as a burst of mist instead of a static shape.
    private func updateSprayFX() {
        guard !sprayFX.isEmpty else { return }
        let length: Float = 8
        for fx in sprayFX {
            let t = Float((time - fx.start) / fx.duration)
            if t >= 1 {
                fx.entity.removeFromParent()
                continue
            }
            // Fast ease-out growth with a soft pulse at the nose.
            let grow = 1 - (1 - t) * (1 - t)
            let wobble = 1 + 0.08 * sinf(Float(time) * 40)
            fx.entity.scale = [max(0.5, 6 * grow * wobble),
                               length * (0.3 + 0.7 * grow),
                               max(0.5, 6 * grow * wobble)]
            fx.entity.components.set(OpacityComponent(opacity: 0.85 * (1 - t)))
        }
        sprayFX.removeAll { time - $0.start >= $0.duration }
    }

    private func updateCraftingWorld(dt: Float, refs: SceneRefs) {
        updateMaterials(dt: dt, refs: refs)
        updateSprayFX()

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
        // The beacon slowly mends itself once nothing has chewed on it for a
        // while — a trickle, not a bailout.
        if time - beaconDamagedAt > Config.beaconRegenDelay, beaconHP > 0, beaconHP < Config.beaconMaxHP {
            beaconHP = min(Config.beaconMaxHP, beaconHP + Config.beaconRegenRate * Double(dt))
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

    // MARK: - Revival

    /// Scrap threshold that unlocks a second chance after defeat.
    static let reviveCost = 5000

    /// Players sitting on a mountain of scrap can trade ALL of it to undo a
    /// defeat and keep the run going.
    var canRevive: Bool { phase == .defeat && scrap >= Self.reviveCost }

    func revive() {
        guard canRevive else { return }
        scrap = 0
        playerHP = Config.playerMaxHP
        // If the beacon fell, patch it back to half so the run is viable.
        beaconHP = max(beaconHP, Config.beaconMaxHP * 0.5)
        lastDamagedAt = time
        beaconDamagedAt = time
        webbedUntil = 0
        damageFlash = 0
        // Revival shockwave: blast and stun the swarm that got you, so you
        // aren't instantly overrun again.
        for unit in enemies where !unit.dead {
            if flatDistance(unit.pos, playerPos) < 14 {
                damage(unit, 60, impulseFrom: playerPos)
            }
            unit.stunnedUntil = time + 2.5
        }
        phase = .playing
        showMessage("REVIVED — every last gear of scrap spent. Make it count!", duration: 5)
        autosave()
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
