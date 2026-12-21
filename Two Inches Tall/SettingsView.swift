//
//  SettingsView.swift
//  Two Inches Tall
//
//  Player-facing settings, persisted via AppStorage.
//

import SwiftUI

enum GameSettings {
    static let joystickFixedKey = "joystickFixed"
    /// Normalized (0-1) screen position of the fixed joystick.
    static let joystickPosXKey = "joystickPosX"
    static let joystickPosYKey = "joystickPosY"
    /// Normalized positions of the attack and jump buttons.
    static let attackPosXKey = "attackPosX"
    static let attackPosYKey = "attackPosY"
    static let jumpPosXKey = "jumpPosX"
    static let jumpPosYKey = "jumpPosY"
    /// Joystick ring size multiplier (1.0 = the default size).
    static let joystickSizeKey = "joystickSize"
    /// The default joystick size multiplier, shared by the controls and editor.
    static let defaultJoystickSize = 1.0
    static let walkBobKey = "walkBob"
    static let damageEffectsKey = "damageEffects"
    /// Seconds of breather between waves (3–15; 0/unset means the default 8).
    static let waveBreakKey = "waveBreakSeconds"
}

struct SettingsView: View {
    /// Present when opened from inside a run, enabling mid-run actions
    /// like saving progress.
    var engine: GameEngine? = nil

    @AppStorage(GameSettings.joystickFixedKey) private var joystickFixed = false
    @AppStorage(GameSettings.joystickSizeKey) private var joystickSize = GameSettings.defaultJoystickSize
    @AppStorage(GameSettings.walkBobKey) private var walkBob = true
    @AppStorage(GameSettings.damageEffectsKey) private var damageEffects = true
    @AppStorage(GameSettings.waveBreakKey) private var waveBreak = 8.0
    @Environment(\.dismiss) private var dismiss
    @State private var showLayoutEditor = false
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                if let engine, engine.phase == .playing {
                    Section {
                        Button {
                            engine.saveRun()
                            saved = true
                        } label: {
                            Label(saved ? "Progress Saved ✓" : "Save Progress",
                                  systemImage: "square.and.arrow.down.fill")
                        }
                        .disabled(saved)
                    } header: {
                        Text("Progress")
                    } footer: {
                        Text("Saves your wave, scrap, materials, weapons, conversions, and deployed defenses. The game also autosaves after every cleared wave. Resume the run anytime from the main menu — the current wave restarts from its countdown.")
                    }
                }

                Section {
                    Picker("Joystick", selection: $joystickFixed) {
                        Text("Free-floating").tag(false)
                        Text("Fixed position").tag(true)
                    }
                    .pickerStyle(.inline)

                    HStack {
                        Text("Joystick size")
                        Spacer()
                        Text("\(Int(joystickSize * 100))%")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.cyan)
                    }
                    Slider(value: $joystickSize, in: 0.7...1.8, step: 0.05) {
                        Text("Joystick size")
                    } minimumValueLabel: {
                        Image(systemName: "smallcircle.filled.circle").font(.caption2)
                    } maximumValueLabel: {
                        Image(systemName: "circle.circle").font(.body)
                    }
                    Button {
                        joystickSize = GameSettings.defaultJoystickSize
                    } label: {
                        Label("Default size", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(joystickSize == GameSettings.defaultJoystickSize)
                } header: {
                    Text("Movement Controls")
                } footer: {
                    Text("Free-floating: the joystick appears wherever your thumb touches on the left half of the screen. Fixed: the joystick stays anchored where you place it in the layout editor. Joystick size scales the ring — tap Default size to restore it.")
                }

                Section {
                    Button {
                        showLayoutEditor = true
                    } label: {
                        Label("Customize Button Layout", systemImage: "hand.draw.fill")
                    }
                } header: {
                    Text("Button Layout")
                } footer: {
                    Text("Opens a full-screen editor to drag the joystick, attack button, and jump button exactly where your thumbs rest. The weapon hotbar and item bar ride above the attack button.")
                }

                Section {
                    HStack {
                        Text("Break between waves")
                        Spacer()
                        Text("\(Int(waveBreak))s")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.orange)
                    }
                    Slider(value: $waveBreak, in: 3...15, step: 1) {
                        Text("Break between waves")
                    } minimumValueLabel: {
                        Text("3s").font(.caption2)
                    } maximumValueLabel: {
                        Text("15s").font(.caption2)
                    }
                } header: {
                    Text("Wave Pacing")
                } footer: {
                    Text("How long the countdown between waves lasts. Shorten it if the breather feels too long — you can still open the crafting bench during the fight.")
                }

                Section {
                    Toggle("Walking head bob", isOn: $walkBob)
                    Toggle("Damage shake & red flash", isOn: $damageEffects)
                } header: {
                    Text("Camera Feel")
                } footer: {
                    Text("Head bob sways the camera realistically while moving. Damage effects shake the camera and flash the screen edges red when you get hurt.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $showLayoutEditor) {
            ControlLayoutEditor()
        }
    }
}

/// Full-screen editor where the player drags each control to exactly where
/// their thumbs rest, seeing them at the real size and position they'll
/// occupy in-game. Positions are stored normalized so they work on any screen.
private struct ControlLayoutEditor: View {
    @AppStorage(GameSettings.joystickPosXKey) private var joyX = 0.18
    @AppStorage(GameSettings.joystickPosYKey) private var joyY = 0.62
    @AppStorage(GameSettings.attackPosXKey) private var attackX = 0.9
    @AppStorage(GameSettings.attackPosYKey) private var attackY = 0.76
    @AppStorage(GameSettings.jumpPosXKey) private var jumpX = 0.76
    @AppStorage(GameSettings.jumpPosYKey) private var jumpY = 0.85
    @AppStorage(GameSettings.joystickSizeKey) private var joystickSize = GameSettings.defaultJoystickSize
    @Environment(\.dismiss) private var dismiss

    /// Matches the in-game joystick ring radius (scaled by the size setting)
    /// so this is truly WYSIWYG.
    private var stickRadius: CGFloat { 55 * joystickSize }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.92).ignoresSafeArea()

                VStack {
                    Text("Drag each control to where your thumbs rest")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.5), in: Capsule())
                        .padding(.top, 20)
                    Spacer()
                    HStack(spacing: 14) {
                        Button {
                            joyX = 0.18; joyY = 0.62
                            attackX = 0.9; attackY = 0.76
                            jumpX = 0.76; jumpY = 0.85
                        } label: {
                            Text("RESET")
                                .font(.headline.weight(.black))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 28)
                                .padding(.vertical, 14)
                                .background(.white.opacity(0.15), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Button {
                            dismiss()
                        } label: {
                            Text("DONE")
                                .font(.title3.weight(.black))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 48)
                                .padding(.vertical, 14)
                                .background(.cyan, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.bottom, 28)
                }

                // The joystick at its real size — left half only (the right
                // half is the look area). Only applies in fixed-joystick mode.
                ZStack {
                    Circle()
                        .stroke(.white.opacity(0.45), lineWidth: 2)
                        .frame(width: stickRadius * 2, height: stickRadius * 2)
                    Circle()
                        .fill(.white.opacity(0.45))
                        .frame(width: 44 * joystickSize, height: 44 * joystickSize)
                    Text("MOVE")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.black.opacity(0.6))
                }
                .position(x: geo.size.width * joyX, y: geo.size.height * joyY)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            joyX = min(max(Double(value.location.x / geo.size.width), 0.06), 0.45)
                            joyY = min(max(Double(value.location.y / geo.size.height), 0.12), 0.9)
                        }
                )

                // Attack button at its real size.
                ZStack {
                    Circle()
                        .fill(.black.opacity(0.6))
                        .frame(width: 86, height: 86)
                    Circle()
                        .stroke(.orange, lineWidth: 4)
                        .frame(width: 86, height: 86)
                    Text("ATTACK")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(.white)
                }
                .position(x: geo.size.width * attackX, y: geo.size.height * attackY)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            attackX = min(max(Double(value.location.x / geo.size.width), 0.5), 0.95)
                            attackY = min(max(Double(value.location.y / geo.size.height), 0.3), 0.92)
                        }
                )

                // Jump button at its real size.
                ZStack {
                    Circle()
                        .fill(.black.opacity(0.6))
                        .frame(width: 64, height: 64)
                    Circle()
                        .stroke(.white.opacity(0.6), lineWidth: 2)
                        .frame(width: 64, height: 64)
                    VStack(spacing: 2) {
                        Image(systemName: "arrow.up")
                            .font(.headline)
                        Text("JUMP")
                            .font(.caption2.weight(.heavy))
                    }
                    .foregroundStyle(.white)
                }
                .position(x: geo.size.width * jumpX, y: geo.size.height * jumpY)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            jumpX = min(max(Double(value.location.x / geo.size.width), 0.5), 0.95)
                            jumpY = min(max(Double(value.location.y / geo.size.height), 0.3), 0.92)
                        }
                )
            }
        }
        .preferredColorScheme(.dark)
    }
}

#Preview {
    SettingsView()
}
