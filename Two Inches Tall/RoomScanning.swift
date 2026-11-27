//
//  RoomScanning.swift
//  Two Inches Tall
//
//  Scan-your-room mode (non-LiDAR): ARKit plane detection sweeps the room
//  for flat surfaces, which are saved as a named battlefield and rebuilt at
//  34x scale as a playable level.
//

import SwiftUI
import RealityKit
import ARKit
import Observation

// MARK: - Saved room model

struct ScannedSurface: Codable, Identifiable {
    var id: String
    var x: Float
    var y: Float
    var z: Float
    var width: Float    // extent along the plane's local X, meters
    var length: Float   // extent along local Z (or height for vertical planes)
    var vertical: Bool
}

struct ScannedRoom: Codable, Identifiable {
    var name: String
    var surfaces: [ScannedSurface]

    var id: String { name }
    var bestWaveKey: String { "bestWave.room.\(name)" }
}

// MARK: - Persistence

enum RoomStore {
    private static var directory: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScannedRooms", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func fileURL(_ name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-")
        return directory.appendingPathComponent("\(safe).json")
    }

    static func list() -> [ScannedRoom] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                  includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(ScannedRoom.self, from: data)
        }.sorted { $0.name < $1.name }
    }

    static func save(_ room: ScannedRoom) {
        if let data = try? JSONEncoder().encode(room) {
            try? data.write(to: fileURL(room.name))
        }
    }

    static func delete(_ room: ScannedRoom) {
        try? FileManager.default.removeItem(at: fileURL(room.name))
    }
}

// MARK: - Live scanner

/// Runs an ARKit world-tracking session with plane detection and collects
/// every detected surface. Works without LiDAR — it just needs texture and
/// slow panning.
@Observable
final class RoomScanner: NSObject, ARSessionDelegate {
    private(set) var surfaces: [UUID: ScannedSurface] = [:]
    @ObservationIgnored private let arSession = ARSession()
    @ObservationIgnored private let spatialSession = SpatialTrackingSession()

    var horizontalCount: Int { surfaces.values.filter { !$0.vertical }.count }
    var verticalCount: Int { surfaces.values.filter { $0.vertical }.count }
    var readyToSave: Bool { horizontalCount >= 1 }

    func start() async {
        arSession.delegate = self
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        _ = await spatialSession.run(SpatialTrackingSession.Configuration(tracking: [.plane]),
                                     session: arSession, arConfiguration: config)
    }

    func stop() {
        arSession.pause()
    }

    func makeRoom(named name: String) -> ScannedRoom {
        ScannedRoom(name: name, surfaces: Array(surfaces.values))
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        ingest(anchors)
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        ingest(anchors)
    }

    private nonisolated func ingest(_ anchors: [ARAnchor]) {
        let planes: [(UUID, ScannedSurface)] = anchors.compactMap { anchor in
            guard let plane = anchor as? ARPlaneAnchor else { return nil }
            let worldCenter = plane.transform * SIMD4<Float>(plane.center.x, plane.center.y, plane.center.z, 1)
            let surface = ScannedSurface(id: plane.identifier.uuidString,
                                         x: worldCenter.x, y: worldCenter.y, z: worldCenter.z,
                                         width: plane.planeExtent.width,
                                         length: plane.planeExtent.height,
                                         vertical: plane.alignment == .vertical)
            return (plane.identifier, surface)
        }
        guard !planes.isEmpty else { return }
        Task { @MainActor in
            for (id, surface) in planes {
                self.surfaces[id] = surface
            }
        }
    }
}

// MARK: - Scanner UI

struct RoomScannerView: View {
    let onSave: (ScannedRoom) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scanner = RoomScanner()
    @State private var roomName = "My Room"

    var body: some View {
        ZStack {
            RealityView { content in
                content.camera = .spatialTracking
                await scanner.start()
            }
            .ignoresSafeArea()

            VStack {
                VStack(spacing: 6) {
                    Text("SCANNING ROOM")
                        .font(.headline.weight(.black))
                    Text("Pan your phone slowly across desks, tables, floors, and walls. Good lighting helps.")
                        .font(.caption)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 16) {
                        Label("\(scanner.horizontalCount) surfaces", systemImage: "square.3.layers.3d.top.filled")
                        Label("\(scanner.verticalCount) walls", systemImage: "rectangle.portrait.fill")
                    }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.cyan)
                }
                .foregroundStyle(.white)
                .padding(14)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
                .padding(.top, 8)

                Spacer()

                VStack(spacing: 10) {
                    TextField("Room name", text: $roomName)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                    HStack(spacing: 12) {
                        Button {
                            scanner.stop()
                            dismiss()
                        } label: {
                            Text("CANCEL")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 12)
                                .background(.white.opacity(0.2), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            let room = scanner.makeRoom(named: roomName.isEmpty ? "My Room" : roomName)
                            scanner.stop()
                            onSave(room)
                            dismiss()
                        } label: {
                            Label("SAVE ROOM", systemImage: "square.and.arrow.down.fill")
                                .font(.headline.weight(.black))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 12)
                                .background(scanner.readyToSave ? AnyShapeStyle(.cyan) : AnyShapeStyle(.gray),
                                            in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!scanner.readyToSave)
                    }
                }
                .padding(.bottom, 24)
            }
            .padding()
        }
        .statusBarHidden()
    }
}
