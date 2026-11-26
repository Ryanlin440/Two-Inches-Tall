//
//  GameView.swift
//  Two Inches Tall
//
//  Hosts the RealityKit scene and the touch control layer:
//  left half = virtual joystick, right half = look, plus action buttons.
//

import SwiftUI
import RealityKit

struct GameScreen: View {
    let engine: GameEngine

    var body: some View {
        ZStack {
            RealityView { content in
                engine.build(content: &content)
            }
            .id(engine.sceneToken)
            .ignoresSafeArea()

            if engine.phase == .playing {
                if !engine.arMode {
                    TouchControlsView(engine: engine)
                }
                HUDView(engine: engine)
            }

            switch engine.phase {
            case .menu:
                MenuOverlay(engine: engine)
            case .victory:
                EndOverlay(engine: engine,
                           title: "DESK DEFENDED!",
                           subtitle: "All 3 waves repelled. The beacon hums happily.",
                           tint: .cyan)
            case .defeat:
                EndOverlay(engine: engine,
                           title: "OVERRUN",
                           subtitle: engine.defeatReason,
                           tint: .red)
            case .playing:
                EmptyView()
            }
        }
        .persistentSystemOverlays(.hidden)
        .statusBarHidden()
    }
}

// MARK: - Touch controls

private struct TouchControlsView: View {
    let engine: GameEngine

    @State private var stickOrigin: CGPoint?
    @State private var stickOffset: CGSize = .zero
    @State private var lastLookPoint: CGPoint?

    private let stickRadius: CGFloat = 55

    var body: some View {
        GeometryReader { _ in
            HStack(spacing: 0) {
                // Left half: movement joystick.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if stickOrigin == nil { stickOrigin = value.startLocation }
                                var dx = value.location.x - value.startLocation.x
                                var dy = value.location.y - value.startLocation.y
                                let len = max(1, sqrt(dx * dx + dy * dy))
                                if len > stickRadius {
                                    dx = dx / len * stickRadius
                                    dy = dy / len * stickRadius
                                }
                                stickOffset = CGSize(width: dx, height: dy)
                                engine.moveInput = SIMD2(Float(dx / stickRadius),
                                                         Float(-dy / stickRadius))
                            }
                            .onEnded { _ in
                                stickOrigin = nil
                                stickOffset = .zero
                                engine.moveInput = .zero
                            }
                    )

                // Right half: look.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let last = lastLookPoint ?? value.location
                                engine.pendingLook += SIMD2(Float(value.location.x - last.x),
                                                            Float(value.location.y - last.y))
                                lastLookPoint = value.location
                            }
                            .onEnded { _ in lastLookPoint = nil }
                    )
            }
            .ignoresSafeArea()

            // Joystick visual.
            if let origin = stickOrigin {
                ZStack {
                    Circle()
                        .stroke(.white.opacity(0.35), lineWidth: 2)
                        .frame(width: stickRadius * 2, height: stickRadius * 2)
                    Circle()
                        .fill(.white.opacity(0.45))
                        .frame(width: 44, height: 44)
                        .offset(stickOffset)
                }
                .position(origin)
                .allowsHitTesting(false)
            }
        }
    }
}
