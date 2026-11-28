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
                        JoystickPlacementPad(x: $joystickPosX, y: $joystickPosY)
                            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    } header: {
                        Text("Fixed Joystick Position")
                    } footer: {
                        Text("Drag the dummy joystick to where your thumb rests. It stays on the left half — the right half is reserved for looking around.")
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
    }
}

/// Miniature landscape screen where the player drags a dummy joystick to
/// choose its anchored position (stored normalized so it works on any screen).
private struct JoystickPlacementPad: View {
    @Binding var x: Double
    @Binding var y: Double

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.black.opacity(0.4))
                // Right half: look area, off-limits to the joystick.
                Rectangle()
                    .fill(.white.opacity(0.05))
                    .frame(width: geo.size.width / 2)
                    .position(x: geo.size.width * 0.75, y: geo.size.height / 2)
                Text("LOOK AREA")
                    .font(.caption2.weight(.heavy))
                    .foregroundStyle(.white.opacity(0.25))
                    .position(x: geo.size.width * 0.75, y: geo.size.height / 2)

                // The dummy joystick.
                ZStack {
                    Circle()
                        .stroke(.white.opacity(0.5), lineWidth: 2)
                        .frame(width: 54, height: 54)
                    Circle()
                        .fill(.white.opacity(0.45))
                        .frame(width: 24, height: 24)
                }
                .position(x: geo.size.width * x, y: geo.size.height * y)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        x = min(max(Double(value.location.x / geo.size.width), 0.06), 0.45)
                        y = min(max(Double(value.location.y / geo.size.height), 0.15), 0.88)
                    }
            )
        }
        .frame(height: 170)
    }
}

#Preview {
    SettingsView()
}
