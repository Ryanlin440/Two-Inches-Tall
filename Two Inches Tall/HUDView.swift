//
//  HUDView.swift
//  Two Inches Tall
//
//  In-game HUD: vitals, wave status, scrap, crosshair, action buttons,
//  the convert prompt, and the menu / end-of-game overlays.
//

import SwiftUI
import ARKit

struct HUDView: View {
    let engine: GameEngine
    @State private var showCrafting = false
    @State private var showSettings = false

    var body: some View {
        ZStack {
            damageVignette
            crosshair
            topBar
            topControls
            minimapOverlay
            centerMessages
            bottomLeftVitals
            bottomRightActions
            convertPrompt
        }
        .allowsHitTesting(true)
        .sheet(isPresented: $showSettings) {
            SettingsView(engine: engine)
        }
        .sheet(isPresented: $showCrafting) {
            CraftingView(engine: engine)
                .presentationDetents([.medium, .large])
        }
        // Opening/closing the crafting sheet freezes the game, which also
        // drops any joystick drag the modal interrupted mid-move.
        .onChange(of: showCrafting) { _, open in
            engine.setPaused(open)
        }
    }

    /// Top-right cluster: craft, pause, and settings, with a live material
    /// inventory readout tucked underneath.
    private var topControls: some View {
        VStack {
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 10) {
                    Spacer()
                    roundControl(symbol: "hammer.fill", tint: .orange) {
                        showCrafting = true
                    }
                    roundControl(symbol: "pause.fill", tint: .white) {
                        engine.pauseMenuShown = true
                        engine.setPaused(true)
                    }
                    roundControl(symbol: "gearshape.fill", tint: .white) {
                        showSettings = true
                    }
                }
                materialsReadout
            }
            .padding(.trailing, 16)
            .padding(.top, 6)
            Spacer()
        }
    }

    /// Compact material counts (top right, under the control cluster).
    private var materialsReadout: some View {
        HStack(spacing: 8) {
            ForEach(MaterialKind.allCases, id: \.self) { kind in
                let count = engine.materials[kind, default: 0]
                HStack(spacing: 2) {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 9, weight: .semibold))
                    Text("\(count)")
                        .font(.system(size: 10, weight: .heavy))
                }
                .foregroundStyle(count > 0 ? .white : .white.opacity(0.35))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.black.opacity(0.4), in: Capsule())
        .allowsHitTesting(false)
    }

    private func roundControl(symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint.opacity(0.95))
                .frame(width: 38, height: 38)
                .background(.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private var damageVignette: some View {
        RadialGradient(colors: [.clear, .red.opacity(0.55 * engine.damageFlash)],
                       center: .center, startRadius: 110, endRadius: 520)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .opacity(engine.damageFlash > 0.01 ? 1 : 0)
    }

    private var minimapOverlay: some View {
        VStack {
            HStack {
                MinimapView(engine: engine)
                Spacer()
            }
            .padding(.leading, 16)
            .padding(.top, 56)
            Spacer()
        }
    }

    // MARK: Pieces

    private var crosshair: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.7), lineWidth: 1.5)
                .frame(width: 18, height: 18)
            Circle().fill(.white.opacity(0.9))
                .frame(width: 3, height: 3)
        }
        .allowsHitTesting(false)
    }

    private var topBar: some View {
        VStack {
            HStack(spacing: 10) {
                chip {
                    Label(engine.waveLabel, systemImage: "flag.fill")
                }
                chip {
                    Label("\(engine.enemiesRemaining)", systemImage: "ant.fill")
                }
                chip {
                    Label("\(engine.scrap)", systemImage: "gearshape.2.fill")
                        .foregroundStyle(.yellow)
                }
                if engine.dieRecharge > 0 {
                    chip {
                        Label("\(engine.dieRecharge)s", systemImage: "dice.fill")
                            .foregroundStyle(.purple)
                    }
                }
                Spacer()
                beaconBar
            }
            .padding(.leading, 16)
            .padding(.trailing, 150)   // room for the craft/pause/settings cluster
            .padding(.top, 8)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    private var beaconBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "house.fill")
                .foregroundStyle(.cyan)
            bar(value: engine.beaconHP / Config.beaconMaxHP, color: .cyan, width: 120)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.4), in: Capsule())
    }

    private var centerMessages: some View {
        VStack(spacing: 10) {
            Spacer().frame(height: 60)
            if let message = engine.message {
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                    .transition(.opacity)
            }
            if let countdown = engine.countdown {
                Text("Next wave in \(countdown)")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.5), in: Capsule())
            }
            Spacer()
        }
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }

    private var bottomLeftVitals: some View {
        VStack {
            Spacer()
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "heart.fill").foregroundStyle(.green)
                        bar(value: engine.playerHP / Config.playerMaxHP, color: .green, width: 130)
                    }
                    if engine.arMode {
                        Label("Move your iPhone to aim — get low to the desk to fight!",
                              systemImage: "iphone.gen3.motion")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.45), in: Capsule())
                    }
                }
                Spacer()
            }
            .padding(.leading, 20)
            .padding(.bottom, 130)
        }
    }

    /// Action cluster positioned by the player's saved layout (Settings →
    /// Customize Button Layout). The hotbar and item bar ride above the
    /// attack button wherever it goes.
    private var bottomRightActions: some View {
        GeometryReader { geo in
            let attackCenter = CGPoint(x: geo.size.width * attackPosX,
                                       y: geo.size.height * attackPosY)
            let jumpCenter = CGPoint(x: geo.size.width * jumpPosX,
                                     y: geo.size.height * jumpPosY)
            attackButton
                .position(attackCenter)
            if !engine.arMode {
                actionButton(symbol: "arrow.up", label: "JUMP") {
                    engine.requestJump()
                }
                .position(jumpCenter)
            }
            VStack(alignment: .center, spacing: 10) {
                itemsBar
                weaponHotbar
            }
            .position(x: min(geo.size.width - 30, attackCenter.x),
                      y: attackCenter.y - 128)
        }
    }

    @AppStorage(GameSettings.attackPosXKey) private var attackPosX = 0.9
    @AppStorage(GameSettings.attackPosYKey) private var attackPosY = 0.76
    @AppStorage(GameSettings.jumpPosXKey) private var jumpPosX = 0.76
    @AppStorage(GameSettings.jumpPosYKey) private var jumpPosY = 0.85

    /// Weapon hotbar: tap an icon to equip it directly (replaces the old
    /// cycle-through SWAP button). The spray can shows its remaining charges.
    private var weaponHotbar: some View {
        HStack(spacing: 8) {
            ForEach(engine.availableWeapons, id: \.self) { weapon in
                let selected = engine.currentWeapon == weapon
                Button {
                    engine.selectWeapon(weapon)
                } label: {
                    Image(systemName: weapon.symbol)
                        .font(.headline)
                        .foregroundStyle(selected ? .black : .white)
                        .frame(width: 46, height: 46)
                        .background(selected ? AnyShapeStyle(.cyan) : AnyShapeStyle(.black.opacity(0.5)),
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(selected ? .white : .white.opacity(0.25),
                                        lineWidth: selected ? 2 : 1)
                        )
                        .overlay(alignment: .topTrailing) {
                            if weapon == .sprayGun {
                                Text("\(engine.stock[.spray, default: 0])")
                                    .font(.system(size: 10, weight: .heavy))
                                    .foregroundStyle(.black)
                                    .padding(3)
                                    .background(.green, in: Circle())
                                    .offset(x: 5, y: -5)
                            } else if engine.weaponLevel(weapon) > 1 {
                                Text("L\(engine.weaponLevel(weapon))")
                                    .font(.system(size: 9, weight: .heavy))
                                    .foregroundStyle(.black)
                                    .padding(3)
                                    .background(.yellow, in: Circle())
                                    .offset(x: 5, y: -5)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Crafted consumables, tap to use. The spray lives in the weapon hotbar
    /// now, so it's excluded here.
    private var itemsBar: some View {
        HStack(spacing: 12) {
            ForEach(UsableKind.allCases.filter { $0 != .spray }, id: \.self) { kind in
                let count = engine.stock[kind, default: 0]
                if count > 0 {
                    Button {
                        engine.useItem(kind)
                    } label: {
                        VStack(spacing: 1) {
                            Image(systemName: kind.symbol)
                                .font(.subheadline)
                            Text("\(count)")
                                .font(.caption2.weight(.heavy))
                        }
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                        .background(.purple.opacity(0.7), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.4), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var attackLabel: String {
        if engine.currentWeapon == .sprayGun { return "SPRAY" }
        return engine.currentWeapon.isRanged ? "FIRE" : "STAB"
    }

    private var attackButton: some View {
        Button {
            engine.requestAttack()
        } label: {
            ZStack {
                Circle()
                    .fill(.black.opacity(0.5))
                    .frame(width: 86, height: 86)
                Circle()
                    .trim(from: 0, to: engine.attackReady)
                    .stroke(engine.attackReady >= 1 ? Color.orange : Color.gray,
                            style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 86, height: 86)
                VStack(spacing: 2) {
                    Image(systemName: engine.currentWeapon.symbol)
                        .font(.title2)
                    Text(attackLabel)
                        .font(.caption2.weight(.heavy))
                }
                .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
    }

    /// Contextual prompt pinned just below the crosshair, so it reads as a
    /// tag on the item you're aiming at rather than a detached popup.
    private var convertPrompt: some View {
        Group {
            if engine.arMode && !engine.arSurfaceFound {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    Text("Scanning for your desk…")
                        .font(.headline.weight(.bold))
                    Text("Point the camera at a flat surface and move the phone slowly.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .padding(20)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
            } else if let pickupLabel = engine.pickupPrompt {
                VStack(spacing: 8) {
                    Button {
                        engine.interactPickup()
                    } label: {
                        Label(pickupLabel, systemImage: "hand.raised.fill")
                            .font(.subheadline.weight(.bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Color.blue.opacity(0.85), in: Capsule())
                            .overlay(Capsule().stroke(.cyan, lineWidth: 1.5))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    // Deployed defenses can also be upgraded with scrap.
                    if let upgrade = engine.upgradePrompt {
                        Button {
                            engine.upgradeAimedDevice()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "arrow.up.circle.fill")
                                Text(upgrade.title)
                                    .font(.subheadline.weight(.bold))
                                Label("\(upgrade.cost)", systemImage: "gearshape.2.fill")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(upgrade.affordable ? .yellow : .red)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(upgrade.affordable ? Color.orange.opacity(0.9) : Color.black.opacity(0.65),
                                        in: Capsule())
                            .overlay(Capsule().stroke(upgrade.affordable ? .yellow : .gray, lineWidth: 1.5))
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(!upgrade.affordable)
                    }
                }
                .offset(y: 72)
            } else if let prompt = engine.convertPrompt {
                Button {
                    engine.convertCurrent()
                } label: {
                    VStack(spacing: 3) {
                        HStack(spacing: 7) {
                            Image(systemName: "bolt.fill")
                            Text(prompt.title)
                                .font(.subheadline.weight(.bold))
                            Label("\(prompt.cost)", systemImage: "gearshape.2.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(prompt.affordable ? .yellow : .red)
                        }
                        Text(prompt.affordable ? "TAP TO BUILD" : "NEED MORE SCRAP")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(prompt.affordable ? Color.orange.opacity(0.9) : Color.black.opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(prompt.affordable ? .yellow : .gray, lineWidth: 1.5)
                    )
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(!prompt.affordable)
                .offset(y: 72)
            }
        }
    }

    // MARK: Helpers

    private func bar(value: Double, color: Color, width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.2))
            Capsule().fill(color)
                .frame(width: max(0, width * value))
        }
        .frame(width: width, height: 10)
    }

    private func chip(@ViewBuilder content: () -> some View) -> some View {
        content()
            .font(.footnote.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.4), in: Capsule())
    }

    private func actionButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.headline)
                Text(label)
                    .font(.caption2.weight(.heavy))
            }
            .foregroundStyle(.white)
            .frame(width: 64, height: 64)
            .background(.black.opacity(0.5), in: Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Minimap

/// Live 2D overhead map of the arena: obstacles, beacon, convert pins,
/// enemies, and the player's position/heading. Tap to enlarge.
struct MinimapView: View {
    let engine: GameEngine
    @State private var expanded = false

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                // Capture the tick: without a dependency on the timeline date
                // SwiftUI considers the Canvas unchanged and never redraws it.
                _ = timeline.date
                let snap = engine.mapSnapshot
                let sx = size.width / CGFloat(engine.arenaHalfX * 2)
                let sy = size.height / CGFloat(engine.arenaHalfZ * 2)

                func point(_ x: Float, _ z: Float) -> CGPoint {
                    CGPoint(x: (CGFloat(x) + CGFloat(engine.arenaHalfX)) * sx,
                            y: (CGFloat(z) + CGFloat(engine.arenaHalfZ)) * sy)
                }

                // Desk background.
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(.black.opacity(0.55)))

                // Furniture footprints.
                for rect in engine.mapObstacles {
                    let r = CGRect(x: (rect.minX + CGFloat(engine.arenaHalfX)) * sx,
                                   y: (rect.minY + CGFloat(engine.arenaHalfZ)) * sy,
                                   width: rect.width * sx,
                                   height: rect.height * sy)
                    ctx.fill(Path(r), with: .color(.white.opacity(0.22)))
                }

                // Beacon.
                let beacon = point(snap.beacon.x, snap.beacon.y)
                ctx.fill(Path(ellipseIn: CGRect(x: beacon.x - 4, y: beacon.y - 4, width: 8, height: 8)),
                         with: .color(.cyan))

                // Convert pins.
                for pin in snap.pins {
                    let p = point(pin.x, pin.y)
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)),
                             with: .color(.yellow))
                }

                // Enemies.
                for dot in snap.enemies {
                    let p = point(dot.x, dot.z)
                    let r: CGFloat = dot.small ? 2.5 : 3.5
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                             with: .color(dot.flies ? .orange : .red))
                }

                // Player arrow. The default path points screen-up (-Z in world);
                // rotating by -yaw aligns it with the camera heading.
                let p = point(snap.playerX, snap.playerZ)
                var arrow = Path()
                arrow.move(to: CGPoint(x: 0, y: -7))
                arrow.addLine(to: CGPoint(x: 5, y: 6))
                arrow.addLine(to: CGPoint(x: -5, y: 6))
                arrow.closeSubpath()
                let transform = CGAffineTransform(translationX: p.x, y: p.y)
                    .rotated(by: CGFloat(-snap.playerYaw))
                ctx.fill(arrow.applying(transform), with: .color(.green))
            }
        }
        .frame(width: expanded ? 352 : 176, height: expanded ? 192 : 96)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.3), lineWidth: 1))
        .onTapGesture {
            withAnimation(.snappy) { expanded.toggle() }
        }
    }
}

// MARK: - Menu overlay

struct MenuOverlay: View {
    let engine: GameEngine
    @State private var showSettings = false
    @State private var showScanner = false
    @State private var savedRooms: [ScannedRoom] = []

    var body: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.75), .black.opacity(0.45)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            // Settings gear, top-right.
            VStack {
                HStack {
                    Spacer()
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(14)
                            .background(.white.opacity(0.1), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding()

            // Scrollable so nothing is cut off on smaller screens.
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 12) {
                    VStack(spacing: 4) {
                        Text("TWO INCHES TALL")
                            .font(.system(size: 32, weight: .black, design: .rounded))
                            .foregroundStyle(.cyan)
                        Text("You are 2 inches tall. The desk is the battlefield.")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        if engine.ascensionLevel > 0 || engine.transcensionLevel > 0 {
                            HStack(spacing: 6) {
                                if engine.transcensionLevel > 0 {
                                    Label("TRANSCENDED ×\(engine.transcensionLevel) · enemies at 1/\(1 << engine.transcensionLevel) strength",
                                          systemImage: "crown.fill")
                                }
                                if engine.ascensionLevel > 0 {
                                    Label("ASCENSION \(engine.ascensionLevel) (this mode) · +\(engine.ascensionLevel * 10)% damage · +\(engine.ascensionBonusScrap) scrap",
                                          systemImage: "sparkles")
                                }
                            }
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.yellow.opacity(0.15), in: Capsule())
                        }
                    }
                    // Mode select: built-in arenas, endless, and scanned rooms.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(LevelID.allCases, id: \.self) { level in
                                levelCard(level)
                            }
                            endlessCard
                            ForEach(savedRooms) { room in
                                roomCard(room)
                            }
                            scanCard
                        }
                        .padding(.horizontal, 4)
                    }
                    .frame(maxWidth: 640)

                    Button {
                        engine.launch(ar: false)
                    } label: {
                        Text("START · \(startTargetName.uppercased())")
                            .font(.headline.weight(.black))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 30)
                            .padding(.vertical, 11)
                            .background(.cyan, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if engine.hasSavedRun {
                        Button {
                            engine.resumeSavedRun()
                        } label: {
                            Label("RESUME SAVED RUN", systemImage: "arrow.clockwise.circle.fill")
                                .font(.subheadline.weight(.black))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 10)
                                .background(.green, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        showScanner = true
                    } label: {
                        Label("SCAN YOUR REAL DESK · PLAY IT", systemImage: "camera.viewfinder")
                            .font(.subheadline.weight(.black))
                            .foregroundStyle(arSupported ? .black : .gray)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 10)
                            .background(arSupported ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(0.15)),
                                        in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!arSupported)

                    // How-to-play text lives below the actions, so the buttons
                    // are the first thing a player sees.
                    VStack(alignment: .leading, spacing: 6) {
                        instructionRow("l.joystick.tilt.left.fill", "Left side: move · Right side: look")
                        instructionRow("figure.run", "Push the stick to its edge to sprint · tap JUMP to climb")
                        instructionRow("square.grid.2x2.fill", "Tap the weapon hotbar to switch · walk over pens & pencils to dual-wield")
                        instructionRow("bolt.fill", "Aim at the glowing ⚡ pins to turn desk clutter — lamp, mug, cable, stapler, tape — into defenses")
                        instructionRow("house.fill", "Survive every wave. Protect the Home Beacon.")
                    }
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))

                    Text(arSupported
                         ? "Scan once and your real desk becomes a permanent battlefield — its surfaces turn into terrain, and you play it exactly like the virtual desk with normal controls. Saved desks appear as cards above."
                         : "Desk scanning needs a real device with a camera (not the Simulator).")
                        .font(.caption2)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: 420)
                }
                .padding()
                .padding(.vertical, 10)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .fullScreenCover(isPresented: $showScanner) {
            RoomScannerView { room in
                RoomStore.save(room)
                savedRooms = RoomStore.list()
                engine.selectedRoom = room
                // Jump straight into the freshly scanned desk — it plays as a
                // fixed arena with the normal controls.
                engine.launch(ar: false)
            }
        }
        .onAppear {
            savedRooms = RoomStore.list()
        }
    }

    private var arSupported: Bool {
        ARWorldTrackingConfiguration.isSupported
    }

    /// What the START button will actually launch — the chosen scanned room,
    /// or the selected built-in level — so the button names the current pick.
    private var startTargetName: String {
        engine.selectedRoom?.name ?? engine.level.displayName
    }

    private func roomCard(_ room: ScannedRoom) -> some View {
        let selected = engine.selectedRoom?.name == room.name
        let waveCount = Waves.scanned.count
        let best = engine.bestWave(forRoom: room)
        return Button {
            engine.selectedRoom = room
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "camera.metering.matrix")
                    .font(.headline)
                Text(room.name)
                    .font(.caption.weight(.heavy))
                    .lineLimit(1)
                Text("\(room.surfaces.count) surfaces · \(waveCount) waves")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.65))
                Text(best >= waveCount ? "CLEARED ✓" : (best > 0 ? "Best: wave \(best)" : "Scanned room"))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(best >= waveCount ? .green : .orange)
            }
            .foregroundStyle(.white)
            .frame(width: 128, height: 88)
            .background(selected ? Color.purple.opacity(0.35) : Color.white.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(selected ? .purple : .white.opacity(0.2), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                RoomStore.delete(room)
                if engine.selectedRoom?.name == room.name { engine.selectedRoom = nil }
                savedRooms = RoomStore.list()
            } label: {
                Label("Delete Room", systemImage: "trash")
            }
        }
    }

    /// Endless mode toggle, presented as a card right beside the levels so it
    /// reads as part of the mode select. It layers onto whichever arena is
    /// chosen: waves never stop and keep scaling.
    private var endlessCard: some View {
        let on = engine.endlessMode
        return Button {
            engine.endlessMode.toggle()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: on ? "infinity.circle.fill" : "infinity.circle")
                    .font(.headline)
                Text("ENDLESS")
                    .font(.caption.weight(.heavy))
                Text("Waves never stop")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.65))
                Text(on ? "ON" : "OFF")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(on ? .yellow : .orange)
            }
            .foregroundStyle(.white)
            .frame(width: 118, height: 88)
            .background(on ? Color.yellow.opacity(0.25) : Color.white.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(on ? .yellow : .white.opacity(0.2), lineWidth: on ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var scanCard: some View {
        Button {
            showScanner = true
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "camera.viewfinder")
                    .font(.title3)
                Text("SCAN NEW\nROOM")
                    .font(.caption.weight(.heavy))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(arSupported ? .cyan : .gray)
            .frame(width: 110, height: 88)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(.cyan.opacity(arSupported ? 0.6 : 0.15),
                            style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            )
        }
        .buttonStyle(.plain)
        .disabled(!arSupported)
    }

    private func levelCard(_ level: LevelID) -> some View {
        let selected = engine.level == level && engine.selectedRoom == nil
        let waveCount = Waves.table(for: level).count
        let best = engine.bestWave(for: level)
        return Button {
            engine.level = level
            engine.selectedRoom = nil
        } label: {
            VStack(spacing: 4) {
                Image(systemName: level.symbol)
                    .font(.headline)
                Text(level.displayName)
                    .font(.caption.weight(.heavy))
                    .multilineTextAlignment(.center)
                Text("\(waveCount) waves")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.65))
                Text(best >= waveCount ? "CLEARED ✓" : (best > 0 ? "Best: wave \(best)" : "Unplayed"))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(best >= waveCount ? .green : .orange)
            }
            .foregroundStyle(.white)
            .frame(width: 118, height: 88)
            .background(selected ? Color.cyan.opacity(0.25) : Color.white.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(selected ? .cyan : .white.opacity(0.2), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func instructionRow(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .frame(width: 24)
                .foregroundStyle(.cyan)
            Text(text)
        }
    }
}

// MARK: - End-of-game overlay

struct EndOverlay: View {
    let engine: GameEngine
    let title: String
    let subtitle: String
    let tint: Color

    var body: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
            VStack(spacing: 16) {
                Text(title)
                    .font(.system(size: 44, weight: .black, design: .rounded))
                    .foregroundStyle(tint)
                Text(subtitle)
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.9))
                HStack(spacing: 14) {
                    statChip("flag.fill", "Wave \(engine.waveNumber)")
                    statChip("gearshape.2.fill", "\(engine.scrap) scrap")
                    statChip("house.fill", "\(Int(engine.beaconHP))% beacon")
                }
                if engine.canRevive {
                    VStack(spacing: 6) {
                        Button {
                            engine.revive()
                        } label: {
                            Label("REVIVE · SPEND ALL \(engine.scrap) SCRAP", systemImage: "bolt.heart.fill")
                                .font(.title3.weight(.black))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 32)
                                .padding(.vertical, 13)
                                .background(.green, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Text("Trade every gear of scrap for a second chance: full HP, the beacon patched to at least half, and the swarm blasted back.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 340)
                    }
                }
                if engine.canAscend {
                    VStack(spacing: 6) {
                        Button {
                            engine.ascend()
                        } label: {
                            Label("ASCEND → LEVEL \(engine.ascensionLevel + 1)", systemImage: "sparkles")
                                .font(.title3.weight(.black))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 32)
                                .padding(.vertical, 13)
                                .background(.yellow, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Text("Start over, permanently stronger: +10% damage and +15 starting scrap on every future run.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 340)
                    }
                }
                HStack(spacing: 14) {
                    Button {
                        engine.startGame()
                    } label: {
                        Text("PLAY AGAIN")
                            .font(.title3.weight(.black))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 40)
                            .padding(.vertical, 13)
                            .background(tint, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        engine.backToMenu()
                    } label: {
                        Text("MENU")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 13)
                            .background(.white.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
    }

    private func statChip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.white.opacity(0.12), in: Capsule())
    }
}
