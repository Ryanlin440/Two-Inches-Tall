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
    static let walkBobKey = "walkBob"
    static let damageEffectsKey = "damageEffects"
}

struct SettingsView: View {
    @AppStorage(GameSettings.joystickFixedKey) private var joystickFixed = false
    @AppStorage(GameSettings.joystickPosXKey) private var joystickPosX = 0.18
    @AppStorage(GameSettings.joystickPosYKey) private var joystickPosY = 0.62
    @AppStorage(GameSettings.walkBobKey) private var walkBob = true
    @AppStorage(GameSettings.damageEffectsKey) private var damageEffects = true
    @Environment(\.dismiss) private var dismiss
    @State private var showJoystickEditor = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Joystick", selection: $joystickFixed) {
                        Text("Free-floating").tag(false)
                        Text("Fixed position").tag(true)
                    }
                    .pickerStyle(.inline)
                } header: {
                    Text("Movement Controls")
                } footer: {
                    Text("Free-floating: the joystick appears wherever your thumb touches on the left half of the screen. Fixed: the joystick stays anchored where you place it below.")
                }

                if joystickFixed {
                    Section {
                        Button {
                            showJoystickEditor = true
                        } label: {
                            Label("Set Position On Screen", systemImage: "hand.draw.fill")
                        }
                    } header: {
                        Text("Fixed Joystick Position")
                    } footer: {
                        Text("Opens a full-screen editor so you can drag the joystick to exactly where your thumb rests — at the real size it'll be in the game. It stays on the left half; the right half is reserved for looking around.")
                    }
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
        .fullScreenCover(isPresented: $showJoystickEditor) {
            JoystickScreenEditor(x: $joystickPosX, y: $joystickPosY)
        }
    }
}

/// Full-screen editor where the player drags the joystick to exactly where
/// their thumb rests, seeing it at the real size and position it'll occupy
/// in-game. Position is stored normalized so it works on any screen.
private struct JoystickScreenEditor: View {
    @Binding var x: Double
    @Binding var y: Double
    @Environment(\.dismiss) private var dismiss

    /// Matches the in-game joystick ring radius so this is truly WYSIWYG.
    private let stickRadius: CGFloat = 55

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.92).ignoresSafeArea()

                // Right half: look area, off-limits to the joystick.
                Rectangle()
                    .fill(.white.opacity(0.04))
                    .frame(width: geo.size.width / 2)
                    .position(x: geo.size.width * 0.75, y: geo.size.height / 2)
                    .ignoresSafeArea()
                Text("LOOK AREA")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.white.opacity(0.22))
                    .position(x: geo.size.width * 0.75, y: geo.size.height / 2)

                // Divider between move and look halves.
                Rectangle()
                    .fill(.white.opacity(0.12))
                    .frame(width: 1)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .ignoresSafeArea()

                VStack {
                    Text("Drag the joystick to where your thumb rests")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.5), in: Capsule())
                        .padding(.top, 20)
                    Spacer()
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
                    .padding(.bottom, 28)
                }

                // The joystick at its real size, draggable across the left half.
                ZStack {
                    Circle()
                        .stroke(.white.opacity(0.45), lineWidth: 2)
                        .frame(width: stickRadius * 2, height: stickRadius * 2)
                    Circle()
                        .fill(.white.opacity(0.45))
                        .frame(width: 44, height: 44)
                }
                .position(x: geo.size.width * x, y: geo.size.height * y)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            x = min(max(Double(value.location.x / geo.size.width), 0.06), 0.45)
                            y = min(max(Double(value.location.y / geo.size.height), 0.12), 0.9)
                        }
                )
            }
            // Let a drag anywhere on the left half reposition the stick too.
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard value.location.x < geo.size.width / 2 else { return }
                        x = min(max(Double(value.location.x / geo.size.width), 0.06), 0.45)
                        y = min(max(Double(value.location.y / geo.size.height), 0.12), 0.9)
                    }
            )
        }
        .preferredColorScheme(.dark)
    }
}

#Preview {
    SettingsView()
}
