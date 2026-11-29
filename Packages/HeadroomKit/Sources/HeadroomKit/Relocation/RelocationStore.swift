import Foundation

public enum RelocationStoreError: Error, Equatable { case invalidDestination }

/// Persists relocations to `relocations.json`. Headroom's own file, so it does not use PathGuard.
public actor RelocationStore {
    private let store: JSONFileStore<[Relocation]>

    public init(fileURL: URL) { store = JSONFileStore(fileURL: fileURL) }

    public func all() throws -> [Relocation] { try store.load() ?? [] }

    /// Replaces the relocation with the same id, or appends it.
    public func upsert(_ r: Relocation) throws {
        guard Relocation.isValidDestinationPath(r.destinationPath) else { throw RelocationStoreError.invalidDestination }
        var list = try all()
        if let i = list.firstIndex(where: { $0.id == r.id }) { list[i] = r } else { list.append(r) }
        try store.save(list)
    }

    public func remove(id: UUID) throws {
        try store.save(try all().filter { $0.id != id })
    }

    private struct Marker: Codable { struct Entry: Codable { let id: UUID; let targetId: String }; let relocations: [Entry] }

    /// Writes `<drive>/Headroom/.headroom.json`, listing only the relocations on this drive.
    public static func writeMarker(_ relocations: [Relocation], driveVolumeUUID: String, driveMount: URL) throws {
        let marker = Marker(relocations: relocations.filter { $0.driveVolumeUUID == driveVolumeUUID }
            .map { Marker.Entry(id: $0.id, targetId: $0.targetId) })
        try JSONFileStore<Marker>(fileURL: driveMount.appending(path: "Headroom/.headroom.json")).save(marker)
    }
}
