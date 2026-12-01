import Foundation
import Testing
@testable import HeadroomKit

/// The kind of a refusal, so tests can assert the rule that fired without pinning the payload.
private enum Refused: Equatable {
    case protectedPath, gitFolder, outsideLocation, outsideAllowedZone, unresolvable
}

private func refusal(_ body: () throws -> Void) -> Refused? {
    do {
        try body()
        return nil
    } catch let error as GuardRefusal {
        switch error {
        case .protectedPath: return .protectedPath
        case .gitFolder: return .gitFolder
        case .outsideLocation: return .outsideLocation
        case .outsideAllowedZone: return .outsideAllowedZone
        case .unresolvable: return .unresolvable
        }
    } catch {
        Issue.record("unexpected error \(error)")
        return nil
    }
}

private let allOperations: [GuardOperation] = [.remove, .copy, .rename, .link]

/// A fake home and a fake drive, both realpath-resolved temp folders.
///
/// home: Library, Documents, Desktop, Downloads, Pictures, Movies, Music,
///       Library/Developer/Xcode/DerivedData/App-abc, Projects/app/.git/objects,
///       .npm -> drive/Headroom/npm
/// drive: Headroom/npm/_cacache/x, Other/file, Code/app/node_modules
/// zones: drive/Headroom (headroomFolder), drive/Headroom/npm (relocationDestination),
///        drive/Code/app (projectRoot)
final class PathGuardTests {
    let home = TempHome()
    let drive = TempHome()
    let pathGuard: PathGuard

    var derivedData: URL { home.root.appending(path: "Library/Developer/Xcode/DerivedData") }
    var headroom: URL { drive.root.appending(path: "Headroom") }
    var npmDestination: URL { drive.root.appending(path: "Headroom/npm") }
    var projectRoot: URL { drive.root.appending(path: "Code/app") }

    init() {
        for name in ["Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music"] {
            home.dir(name)
        }
        home.dir("Library/Developer/Xcode/DerivedData/App-abc")
        home.dir("Projects/app/.git/objects")
        drive.file("Headroom/npm/_cacache/x", bytes: 1)
        drive.file("Other/file", bytes: 1)
        drive.dir("Code/app/node_modules")
        home.link(".npm", to: drive.root.appending(path: "Headroom/npm"))
        pathGuard = PathGuard(home: HomePaths(home: home.root).home, driveZones: [
            DriveZone(root: drive.root.appending(path: "Headroom"), kind: .headroomFolder),
            DriveZone(root: drive.root.appending(path: "Headroom/npm"), kind: .relocationDestination),
            DriveZone(root: drive.root.appending(path: "Code/app"), kind: .projectRoot),
        ])
    }

    deinit {
        home.remove()
        drive.remove()
    }

    // MARK: Protected paths

    @Test(arguments: ["", "Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "documents", "Documents/"])
    func refusesProtectedPaths(_ rel: String) {
        #expect(throws: GuardRefusal.self) {
            try self.pathGuard.check(self.home.root.appending(path: rel), for: .remove, within: self.home.root)
        }
        #expect(refusal { try pathGuard.check(home.root.appending(path: rel), for: .remove, within: home.root) } == .protectedPath)
    }

    @Test func refusesProtectedPathsForEveryOperation() {
        for operation in allOperations {
            #expect(refusal { try pathGuard.check(home.root.appending(path: "Documents"), for: operation, within: nil) } == .protectedPath)
            #expect(refusal { try pathGuard.check(home.root.appending(path: "MUSIC"), for: operation, within: nil) } == .protectedPath)
            #expect(refusal { try pathGuard.check(home.root, for: operation, within: nil) } == .protectedPath)
            #expect(refusal { try pathGuard.check(URL(filePath: "/"), for: operation, within: nil) } == .protectedPath)
        }
    }

    @Test func refusesProtectedPathsThatDoNotExistInAnyCase() {
        let bare = TempHome(); defer { bare.remove() }
        let g = PathGuard(home: bare.root, driveZones: [])
        #expect(refusal { try g.check(bare.root.appending(path: "documents"), for: .remove, within: bare.root.appending(path: "Projects")) } == .protectedPath)
        #expect(refusal { try g.check(bare.root.appending(path: "LIBRARY/"), for: .rename, within: nil) } == .protectedPath)
    }

    @Test func refusesProtectedPathReachedThroughDotDotOrLink() {
        let viaDotDot = derivedData.appending(path: "../../../../Documents")
        #expect(refusal { try pathGuard.check(viaDotDot, for: .remove, within: derivedData) } == .protectedPath)
        home.link("Projects/docs", to: home.root.appending(path: "Documents"))
        #expect(refusal { try pathGuard.check(home.root.appending(path: "Projects/docs"), for: .copy, within: nil) } == .protectedPath)
    }

    // MARK: .git

    @Test func refusesGitFolders() {
        let git = home.root.appending(path: "Projects/app/.git")
        #expect(refusal { try pathGuard.check(git, for: .remove, within: home.root.appending(path: "Projects")) } == .gitFolder)
        #expect(refusal { try pathGuard.check(git.appending(path: "objects"), for: .remove, within: git) } == .gitFolder)
        for operation in allOperations {
            #expect(refusal { try pathGuard.check(git, for: operation, within: home.root.appending(path: "Projects")) } == .gitFolder)
        }
    }

    @Test func gitComparisonIsCaseInsensitiveAndExact() throws {
        let projects = home.root.appending(path: "Projects")
        #expect(refusal { try pathGuard.check(projects.appending(path: "app/.GIT/objects"), for: .remove, within: projects) } == .gitFolder)
        try pathGuard.check(projects.appending(path: "app/.github"), for: .remove, within: projects)
        try pathGuard.check(projects.appending(path: "app/.gitignore"), for: .remove, within: projects)
    }

    @Test func refusesGitFolderReachedThroughLink() {
        let projects = home.root.appending(path: "Projects")
        home.link("Projects/sneaky", to: projects.appending(path: "app/.git"))
        #expect(refusal { try pathGuard.check(projects.appending(path: "sneaky"), for: .remove, within: projects) } == .gitFolder)
    }

    @Test func refusesGitFolderOnDrive() {
        drive.dir("Code/app/.git")
        #expect(refusal { try pathGuard.check(projectRoot.appending(path: ".git"), for: .remove, within: nil) } == .gitFolder)
    }

    // MARK: Location

    @Test func allowsPathInsideLocation() throws {
        let target = derivedData.appending(path: "App-abc")
        let checked = try pathGuard.check(target, for: .remove, within: derivedData)
        #expect(checked.path == target.path)
        try pathGuard.check(derivedData, for: .remove, within: derivedData)
        try pathGuard.check(derivedData.appending(path: "Not-there-yet"), for: .remove, within: derivedData)
    }

    @Test func refusesDotDotEscape() {
        let escape = derivedData.appending(path: "../../Documents/x")
        #expect(refusal { try pathGuard.check(escape, for: .remove, within: derivedData) } == .outsideLocation)
        let intoDocuments = derivedData.appending(path: "../../../../Documents/x")
        #expect(refusal { try pathGuard.check(intoDocuments, for: .remove, within: derivedData) } == .outsideLocation)
    }

    @Test func refusesSymlinkEscape() {
        home.link("Library/Developer/Xcode/DerivedData/evil", to: home.root.appending(path: "Documents"))
        let evil = derivedData.appending(path: "evil")
        // `evil` resolves to exactly ~/Documents, so rule 3 (protected) fires before rule 4 (location).
        #expect(refusal { try pathGuard.check(evil, for: .remove, within: derivedData) } == .protectedPath)
        #expect(refusal { try pathGuard.check(evil.appending(path: "x"), for: .remove, within: derivedData) } == .outsideLocation)
        home.link("Library/Developer/Xcode/DerivedData/evil2", to: home.root.appending(path: "Projects"))
        #expect(refusal { try pathGuard.check(derivedData.appending(path: "evil2"), for: .remove, within: derivedData) } == .outsideLocation)
    }

    @Test func refusesDanglingSymlinkEscape() throws {
        home.link("Library/Developer/Xcode/DerivedData/dangling", to: home.root.appending(path: "Documents/not-yet"))
        let dangling = derivedData.appending(path: "dangling")
        // Components after a dangling link are judged at its target.
        #expect(refusal { try pathGuard.check(dangling.appending(path: "x/y"), for: .remove, within: derivedData) } == .outsideLocation)
        #expect(refusal { try pathGuard.check(dangling.appending(path: "x"), for: .copy, within: derivedData) } == .outsideLocation)
        // A trailing slash means the folder it points to.
        #expect(refusal { try pathGuard.check(URL(filePath: dangling.path + "/"), for: .remove, within: derivedData) } == .outsideLocation)
        // The dangling link as the final component is the link itself, which lies inside the location.
        let checked = try pathGuard.check(dangling, for: .remove, within: derivedData)
        #expect(checked.path == dangling.path)
    }

    @Test func staleRelocationLinkCanBeRewritten() throws {
        // The drive is now mounted at another path, so ~/.npm points at a folder that does not exist.
        let fresh = TempHome(); defer { fresh.remove() }
        let volumes = TempHome(); defer { volumes.remove() }
        let link = fresh.link(".npm", to: volumes.root.appending(path: "T7/Headroom/npm"))
        let g = PathGuard(home: fresh.root, driveZones: [
            DriveZone(root: volumes.root.appending(path: "T7 1/Headroom"), kind: .headroomFolder),
        ])
        for operation in [GuardOperation.link, .rename] {
            let checked = try g.check(link, for: operation, within: nil)
            #expect(checked.path == link.path)
        }
        try g.check(link, for: .remove, within: link)
        #expect(refusal { try g.check(link, for: .remove, within: nil) } == .outsideLocation)
        #expect(refusal { try g.check(link, for: .remove, within: fresh.root) } == .protectedPath)
        #expect(refusal { try g.check(link.appending(path: "_cacache"), for: .remove, within: link) } == .outsideLocation)
    }

    @Test func refusesSymlinkReachedAfterMissingComponentAndDotDot() {
        home.link("Library/Developer/Xcode/DerivedData/evil", to: home.root.appending(path: "Documents"))
        let path = derivedData.appending(path: "missing/../evil/x")
        #expect(refusal { try pathGuard.check(path, for: .remove, within: derivedData) } == .outsideLocation)
    }

    @Test func refusesLocationReachedOnlyLexically() {
        // `escape` is a link to ~/Documents; escape/.. is ~ physically, not DerivedData.
        home.link("Library/Developer/Xcode/DerivedData/escape", to: home.root.appending(path: "Documents"))
        let path = derivedData.appending(path: "escape/../Projects")
        #expect(refusal { try pathGuard.check(path, for: .remove, within: derivedData) } == .outsideLocation)
    }

    @Test func locationCannotBeLeftThroughLinkOntoDrive() throws {
        let caches = home.dir("Library/Caches")
        home.link("Library/Caches/evil", to: projectRoot)
        home.link("Library/Caches/evil2", to: npmDestination)
        for rel in ["evil/node_modules", "evil/src", "evil", "evil2/_cacache", "evil2"] {
            #expect(refusal { try pathGuard.check(caches.appending(path: rel), for: .remove, within: caches) } == .outsideLocation)
        }
        #expect(refusal { try pathGuard.check(caches.appending(path: "evil2/_cacache"), for: .copy, within: caches) } == .outsideLocation)
        // Without a location, the zone rules alone decide.
        try pathGuard.check(caches.appending(path: "evil/node_modules"), for: .remove, within: nil)
    }

    @Test func locationMustBeStrictlyInsideHomeOrInsideZone() throws {
        let target = derivedData.appending(path: "App-abc")
        for location in [home.root, home.root.appending(path: "Library"), home.root.appending(path: "library"),
                         home.root.deletingLastPathComponent(), URL(filePath: "/")] {
            #expect(refusal { try pathGuard.check(target, for: .remove, within: location) } == .protectedPath)
        }
        #expect(refusal { try pathGuard.check(drive.root.appending(path: "Other/file"), for: .remove, within: drive.root) } == .outsideAllowedZone)
        try pathGuard.check(npmDestination.appending(path: "_cacache"), for: .remove, within: npmDestination)
        try pathGuard.check(headroom.appending(path: "npm"), for: .rename, within: headroom)
        try pathGuard.check(target, for: .copy, within: derivedData)
        #expect(refusal { try pathGuard.check(home.root.appending(path: "Projects/x"), for: .copy, within: derivedData) } == .outsideLocation)
    }

    @Test func removeInsideHomeRequiresLocation() {
        #expect(refusal { try pathGuard.check(derivedData.appending(path: "App-abc"), for: .remove, within: nil) } == .outsideLocation)
    }

    @Test func otherOperationsInsideHomeNeedNoLocation() throws {
        for operation in [GuardOperation.copy, .rename, .link] {
            try pathGuard.check(home.root.appending(path: "Projects/app/node_modules"), for: operation, within: nil)
        }
    }

    @Test func locationComparisonIsCaseInsensitive() throws {
        try pathGuard.check(derivedData.appending(path: "App-abc"), for: .remove,
                            within: home.root.appending(path: "library/developer/xcode/deriveddata"))
        let bare = TempHome(); defer { bare.remove() }
        let g = PathGuard(home: bare.root, driveZones: [])
        try g.check(bare.root.appending(path: "Cache/Sub/x"), for: .remove, within: bare.root.appending(path: "cache/sub"))
    }

    @Test func comparisonUsesNoFullCaseFolding() throws {
        let bare = TempHome(); defer { bare.remove() }
        let g = PathGuard(home: bare.root, driveZones: [])
        #expect(refusal { try g.check(bare.root.appending(path: "Straße/x"), for: .remove, within: bare.root.appending(path: "STRASSE")) } == .outsideLocation)
        #expect(refusal { try g.check(bare.root.appending(path: "Strasse/x"), for: .remove, within: bare.root.appending(path: "straße")) } == .outsideLocation)
        try g.check(bare.root.appending(path: "Straße/x"), for: .remove, within: bare.root.appending(path: "STRAßE"))
        try g.check(bare.root.appending(path: "Projekti c\u{030C}/x"), for: .remove, within: bare.root.appending(path: "PROJEKTI Č"))
    }

    @Test func locationIsComparedByComponentNotPrefix() {
        home.dir("Library/Developer/Xcode/DerivedDataOld")
        let sibling = home.root.appending(path: "Library/Developer/Xcode/DerivedDataOld")
        #expect(refusal { try pathGuard.check(sibling, for: .remove, within: derivedData) } == .outsideLocation)
    }

    @Test func allowsRelocationDestinationAsLocation() throws {
        // Only the relocation destination is a zone, so the headroomFolder zone cannot be what allows it.
        let g = PathGuard(home: home.root, driveZones: [DriveZone(root: npmDestination, kind: .relocationDestination)])
        let npm = home.root.appending(path: ".npm")
        let checked = try g.check(npm.appending(path: "_cacache/x"), for: .remove, within: npm.appending(path: "_cacache"))
        #expect(checked.path == npmDestination.appending(path: "_cacache/x").path)
    }

    // MARK: Drive zones

    @Test func outsideHomeNeedsZone() throws {
        for operation in allOperations {
            #expect(refusal { try pathGuard.check(drive.root.appending(path: "Other/file"), for: operation, within: nil) } == .outsideAllowedZone)
            try pathGuard.check(headroom.appending(path: "x"), for: operation, within: nil)
        }
        #expect(refusal { try pathGuard.check(URL(filePath: "/usr/bin"), for: .remove, within: URL(filePath: "/usr")) } == .outsideAllowedZone)
    }

    @Test func zoneComparisonIsCaseInsensitiveAndByComponent() throws {
        try pathGuard.check(drive.root.appending(path: "headroom/new-folder"), for: .copy, within: nil)
        drive.dir("HeadroomOld")
        #expect(refusal { try pathGuard.check(drive.root.appending(path: "HeadroomOld/x"), for: .copy, within: nil) } == .outsideAllowedZone)
    }

    @Test func driveMountPathIsRefused() {
        for operation in allOperations {
            #expect(refusal { try pathGuard.check(drive.root, for: operation, within: nil) } == .outsideAllowedZone)
        }
    }

    @Test func projectRootZoneAllowsRemoveOnly() throws {
        let modules = projectRoot.appending(path: "node_modules")
        try pathGuard.check(modules, for: .remove, within: nil)
        for operation in [GuardOperation.copy, .rename, .link] {
            #expect(refusal { try pathGuard.check(modules, for: operation, within: nil) } == .outsideAllowedZone)
        }
    }

    @Test func zoneRootItselfIsNotRemovable() {
        #expect(refusal { try pathGuard.check(headroom, for: .remove, within: nil) } == .outsideAllowedZone)
        #expect(refusal { try pathGuard.check(projectRoot, for: .remove, within: nil) } == .outsideAllowedZone)
    }

    @Test func relocationDestinationRootIsRemovable() throws {
        // Undo and restore delete the drive copy, which is the zone root itself.
        let g = PathGuard(home: home.root, driveZones: [DriveZone(root: npmDestination, kind: .relocationDestination)])
        for operation in allOperations {
            try g.check(npmDestination, for: operation, within: nil)
        }
        try pathGuard.check(npmDestination, for: .remove, within: nil)
    }

    @Test func zoneRootsAreResolved() throws {
        let volumes = TempHome(); defer { volumes.remove() }
        volumes.link("T7 1", to: drive.root)
        let unresolvedRoot = volumes.root.appending(path: "T7 1/Code/../Headroom")
        let g = PathGuard(home: home.root, driveZones: [DriveZone(root: unresolvedRoot, kind: .headroomFolder)])
        try g.check(headroom.appending(path: "npm"), for: .rename, within: nil)
        try g.check(volumes.root.appending(path: "T7 1/Headroom/npm"), for: .remove, within: nil)
        #expect(refusal { try g.check(volumes.root.appending(path: "T7 1/Headroom"), for: .remove, within: nil) } == .outsideAllowedZone)
    }

    @Test func ignoresZonesInsideHome() throws {
        let projects = home.root.appending(path: "Projects")
        let g = PathGuard(home: home.root, driveZones: [
            DriveZone(root: projects, kind: .relocationDestination),
            DriveZone(root: home.root.appending(path: ".npm"), kind: .relocationDestination), // resolves onto the drive: kept
        ])
        #expect(refusal { try g.check(projects.appending(path: "app"), for: .remove, within: nil) } == .outsideLocation)
        #expect(refusal { try g.check(projects.appending(path: "app"), for: .remove, within: derivedData) } == .outsideLocation)
        #expect(refusal { try g.check(projects.appending(path: "app/x"), for: .remove, within: projects.appending(path: "y")) } == .outsideLocation)
        try g.check(npmDestination.appending(path: "_cacache"), for: .remove, within: nil)
    }

    @Test func ignoresZonesThatContainHome() {
        let g = PathGuard(home: home.root, driveZones: [
            DriveZone(root: URL(filePath: "/"), kind: .headroomFolder),
            DriveZone(root: home.root.deletingLastPathComponent(), kind: .relocationDestination),
        ])
        #expect(refusal { try g.check(URL(filePath: "/usr/local/x"), for: .remove, within: nil) } == .outsideAllowedZone)
        #expect(refusal { try g.check(drive.root.appending(path: "Other/file"), for: .remove, within: nil) } == .outsideAllowedZone)
        #expect(refusal { try g.check(derivedData.appending(path: "App-abc"), for: .remove, within: nil) } == .outsideLocation)
    }

    @Test func linkOnDriveIntoHomeIsJudgedByItsTarget() {
        drive.link("Headroom/back", to: home.root.appending(path: "Documents"))
        #expect(refusal { try pathGuard.check(headroom.appending(path: "back"), for: .remove, within: nil) } == .protectedPath)
        drive.link("Headroom/back2", to: derivedData)
        #expect(refusal { try pathGuard.check(headroom.appending(path: "back2/App-abc"), for: .remove, within: nil) } == .outsideLocation)
    }

    // MARK: Names

    @Test func handlesSpacesAndUnicode() throws {
        let support = home.dir("Library/Developer/Xcode/iOS DeviceSupport/17.4 (21E219)").deletingLastPathComponent()
        try pathGuard.check(support.appending(path: "17.4 (21E219)"), for: .remove, within: support)

        let project = home.dir("Projekti č/app/node_modules").deletingLastPathComponent()
        try pathGuard.check(project.appending(path: "node_modules"), for: .remove, within: project)

        // The same name in decomposed form (c + combining caron) is the same folder.
        let decomposed = home.root.appending(path: "Projekti c\u{030C}/app/node_modules")
        try pathGuard.check(decomposed, for: .remove, within: project)

        drive.dir("Projekti č/app/node_modules")
        let onDrive = PathGuard(home: home.root, driveZones: [
            DriveZone(root: drive.root.appending(path: "Projekti č/app"), kind: .projectRoot),
        ])
        try onDrive.check(drive.root.appending(path: "Projekti č/app/node_modules"), for: .remove, within: nil)
    }

    // MARK: Resolution

    @Test func resolveKeepsPrivatePrefix() throws {
        #expect(try PathGuard.resolve(home.root).path.hasPrefix("/private/"))
        let viaVar = URL(filePath: String(home.root.path.dropFirst("/private".count)))
        #expect(try PathGuard.resolve(viaVar).path == home.root.path)
    }

    @Test func resolveAppendsMissingComponentsToNearestExistingAncestor() throws {
        let resolved = try PathGuard.resolve(derivedData.appending(path: "a/./b/../c/"))
        #expect(resolved.path == derivedData.appending(path: "a/c").path)
        let popped = try PathGuard.resolve(derivedData.appending(path: "a/../../Archives"))
        #expect(popped.path == home.root.appending(path: "Library/Developer/Xcode/Archives").path)
    }

    @Test func resolveFollowsLinks() throws {
        let resolved = try PathGuard.resolve(home.root.appending(path: ".npm/_cacache/missing"))
        #expect(resolved.path == npmDestination.appending(path: "_cacache/missing").path)
    }

    @Test func refusesUnresolvablePaths() {
        home.link("loop-a", to: home.root.appending(path: "loop-b"))
        home.link("loop-b", to: home.root.appending(path: "loop-a"))
        #expect(refusal { try pathGuard.check(home.root.appending(path: "loop-a/x"), for: .copy, within: nil) } == .unresolvable)
        #expect(refusal { try pathGuard.check(URL(string: "https://example.com/x")!, for: .copy, within: nil) } == .unresolvable)
        #expect(refusal { try pathGuard.check(URL(filePath: home.root.path + "/a\u{0}/../../.."), for: .copy, within: nil) } == .unresolvable)
    }

    @Test func refusesUnresolvableLocation() {
        home.link("loop-a", to: home.root.appending(path: "loop-b"))
        home.link("loop-b", to: home.root.appending(path: "loop-a"))
        #expect(refusal { try pathGuard.check(derivedData.appending(path: "App-abc"), for: .remove, within: home.root.appending(path: "loop-a")) } == .unresolvable)
    }

    @Test func checkReturnsResolvedURL() throws {
        let checked = try pathGuard.check(home.root.appending(path: ".npm/_cacache/x"), for: .copy, within: nil)
        #expect(checked.path == npmDestination.appending(path: "_cacache/x").path)
    }
}
