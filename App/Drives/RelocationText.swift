import Foundation
import HeadroomKit

/// The words for relocation targets, states, refusals and recovery outcomes. Every screen uses these, so a refusal
/// reads the same in the Move folder sheet as in a relocation row.
enum RelocationText {
    /// The path with the home folder shown as "~".
    static func displayPath(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private static func size(_ bytes: Int64) -> String { bytes.formatted(ByteCountFormatStyle(style: .file)) }

    /// "the drive" when the drive's name is unknown.
    static func driveName(_ name: String?) -> String { name ?? String(localized: "the drive") }

    // MARK: States

    /// The explanation shown in place of actions for states the user cannot act on here.
    static func explanation(_ state: RelocationState, driveName: String, destination: String) -> String? {
        switch state {
        case .driveMissing:
            String(localized: "Connect \(driveName) to use this folder. Tools that use it fail until then.")
        case .destinationMissing:
            String(localized: "\(driveName) is connected, but the folder \(destination) is gone from it.")
        case .broken:
            String(localized: "The original path is no longer a link to the folder on \(driveName).")
        case .awaitingConfirmation, .active:
            nil
        }
    }

    // MARK: Refusals

    /// A precondition failure or refusal, worded the same for Move, Undo, Move back and Repair.
    static func failure(_ failure: RelocationFailure) -> String {
        switch failure {
        case .sourceNotRealFolder:
            String(localized: "The folder is not a real folder: it is missing or is a link.")
        case .protectedSource:
            String(localized: "Headroom does not move the home folder or the folders macOS protects.")
        case .destinationExists:
            String(localized: "A folder with this name already exists on the drive.")
        case .backupExists:
            String(localized: "A Headroom backup of this folder already exists next to it.")
        case .driveNotSuitable:
            String(localized: "This drive's format breaks the file permissions and links that developer tools need.")
        case .insufficientSpace(let needed, let available):
            String(localized: "Needs \(size(needed)) of free space, including 2 GB to spare; \(size(available)) is free.")
        case .appsRunning(let apps):
            String(localized: "Quit \(apps.map(\.name).formatted(.list(type: .and))) first.")
        case .gradleDaemonsRunning:
            String(localized: "Gradle daemons are running. Stop them first.")
        case .simulatorsBooted:
            String(localized: "Simulators are running. Shut them down first.")
        case .driveNotConnected:
            String(localized: "The drive is not connected.")
        }
    }

    /// After Stop, the kit's journal did not clear: recovery at the next launch finishes the rollback.
    static let unfinishedRollback = String(
        localized: "Headroom could not finish putting things back. Quit and reopen Headroom to complete it.")

    /// Any error from a relocation operation, in words. `driveName` names the relocation's drive; `driveConnected`
    /// tells a journal left by a stopped operation (drive here) from one waiting for its drive.
    static func message(for error: Error, driveName: String, home: String, driveConnected: Bool = false) -> String {
        switch error {
        case let failure as RelocationFailure:
            return Self.failure(failure)
        case let refusal as RelocatorError:
            return relocatorError(refusal, driveName: driveName, home: home)
        case let repair as RepairError:
            return repairError(repair, home: home)
        case let mismatch as VerificationMismatch:
            return verification(mismatch)
        case let copy as FolderCopyError:
            if case .failed(let code, let stderr) = copy {
                return String(localized: "Copying failed (exit code \(code)): \(stderr)")
            }
        case let journal as JournalError:
            switch journal {
            case .entryExists:
                if driveConnected { return unfinishedRollback }
                return String(localized: "An interrupted operation is still unfinished. Connect its drive and open Headroom again to finish it.")
            case .noEntry:
                return String(localized: "Headroom lost track of this operation's journal.")
            }
        case let refusal as GuardRefusal:
            return guardRefusal(refusal, home: home)
        case is CancellationError:
            return String(localized: "Stopped")
        default:
            break
        }
        return error.localizedDescription
    }

    private static func relocatorError(_ error: RelocatorError, driveName: String, home: String) -> String {
        switch error {
        case .relocationNotFound:
            String(localized: "Headroom no longer has a record of this move.")
        case .wrongState(let state):
            String(localized: "This folder's state changed to \(StateBadge.title(state)). Try again.")
        case .sourceNotLink:
            String(localized: "The original path is no longer the link Headroom created.")
        case .backupMissing:
            String(localized: "The internal backup is missing or has moved.")
        case .destinationMissing:
            String(localized: "The folder on \(driveName) is missing.")
        case .stillRelocated:
            String(localized: "The copy on \(driveName) is still in use, so Headroom kept it.")
        case .driveCopyChanged:
            String(localized: "The copy on \(driveName) has changed since the move. To keep those changes, use Delete backup, then Move back.")
        case .tombstoneExists(let path):
            String(localized: "Something is already at \(displayPath(path, home: home)). Move it away, then try again.")
        case .commandFailed(let code, let stderr):
            String(localized: "The command failed (exit code \(code)): \(stderr)")
        }
    }

    private static func repairError(_ error: RepairError, home: String) -> String {
        switch error {
        case .conflict(let path):
            String(localized: "\(displayPath(path, home: home)) is a file in one copy and a folder in the other. Nothing was changed; sort it out in Finder, then repair again.")
        case .incomplete(let path):
            String(localized: "\(displayPath(path, home: home)) did not reach the copy on the drive, or is newer than it. Nothing was changed.")
        }
    }

    private static func guardRefusal(_ refusal: GuardRefusal, home: String) -> String {
        switch refusal {
        case .protectedPath(let path), .gitFolder(let path), .outsideLocation(let path), .outsideAllowedZone(let path),
             .unresolvable(let path):
            String(localized: "Headroom's safety check refused \(displayPath(path, home: home)).")
        }
    }

    /// Every count that differs between the folder and its copy.
    static func verification(_ mismatch: VerificationMismatch) -> String {
        let lines = mismatch.differences.map { d -> String in
            switch d.field {
            case "files":
                String(localized: "Files: \(d.source) in the folder, \(d.copy) in the copy")
            case "links":
                String(localized: "Links: \(d.source) in the folder, \(d.copy) in the copy")
            case "directories":
                String(localized: "Folders: \(d.source) in the folder, \(d.copy) in the copy")
            case "bytes":
                String(localized: "Size: \(size(d.source)) in the folder, \(size(d.copy)) in the copy")
            case "modified":
                String(localized: "Newest change: \(date(d.source)) in the folder, \(date(d.copy)) in the copy")
            default:
                "\(d.field): \(d.source), \(d.copy)"
            }
        }
        return String(localized: "The copy does not match the folder, so nothing was changed. \(lines.joined(separator: "; ")).")
    }

    private static func date(_ seconds: Int64) -> String {
        seconds == 0 ? String(localized: "none")
            : Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .standard)
    }

    // MARK: Outcomes

    static func backupLeftover(_ path: String, home: String) -> String {
        String(localized: "Headroom could not remove \(displayPath(path, home: home)). You can delete it in Finder.")
    }

    static func repairLeftover(_ path: String, home: String) -> String {
        String(localized: "Repaired. The folder Headroom merged is still at \(displayPath(path, home: home)), because it could not be removed or changed after the merge. Check it, then delete it in Finder.")
    }

    static func journalUnreadable(_ path: String, home: String) -> String {
        String(localized: "Headroom could not read its operations journal at \(displayPath(path, home: home)).")
    }

    static func recordsUnreadable(_ path: String, home: String) -> String {
        String(localized: "Headroom could not read its relocation records at \(displayPath(path, home: home)).")
    }

    /// What launch recovery did, for the alert.
    static func recovery(_ outcome: RecoveryOutcome, home: String) -> String {
        let p = { (path: String) in displayPath(path, home: home) }
        switch outcome {
        case .completedMove(let source):
            return String(localized: "Headroom finished moving \(p(source)) after it was interrupted. Check the folder, then choose Delete backup or Undo.")
        case .rolledBack(let source, let copy):
            let base = String(localized: "Moving \(p(source)) was interrupted and undone. The folder is in its original place.")
            guard let copy else { return base }
            return base + " " + String(localized: "A copy may remain at \(p(copy)).")
        case .restoreRolledBack(let source, let name):
            return String(localized: "Moving \(p(source)) back was interrupted. The folder is still on \(driveName(name)).")
        case .restoreFinished(let source, let copy):
            return String(localized: "Moving \(p(source)) back finished after it was interrupted. The copy at \(p(copy)) is still on the drive.")
        case .repairRolledBack(let source):
            return String(localized: "Repairing \(p(source)) was interrupted and undone. Nothing was changed.")
        case .repairFinished(let source, let leftover):
            let base = String(localized: "Repairing \(p(source)) finished after it was interrupted.")
            guard let leftover else { return base }
            return base + " " + backupLeftover(leftover, home: home)
        case .connectDrive(let name, let source):
            return String(localized: "An operation on \(p(source)) was interrupted. Connect \(driveName(name)) and open Headroom again to finish it. Nothing was changed.")
        case .manualAttention(let paths):
            let list = paths.map(p).joined(separator: ", ")
            return String(localized: "An interrupted operation needs your attention. Headroom deleted nothing. Check these paths: \(list).")
        }
    }

    static func recoveryFailed(_ error: Error) -> String {
        String(localized: "Headroom could not check for interrupted operations: \(error.localizedDescription)")
    }
}

extension RelocationTarget {
    var displayName: String {
        switch id {
        case "projects": String(localized: "Projects folder")
        case "xcode.derived-data": String(localized: "Xcode DerivedData")
        case "xcode.archives": String(localized: "Xcode Archives")
        case "xcode.device-support": String(localized: "iOS DeviceSupport")
        case "simulator.devices": String(localized: "Simulator devices")
        case "android.sdk": String(localized: "Android SDK")
        case "android.avd": String(localized: "Android emulators")
        case "gradle": String(localized: "Gradle")
        case "pub-cache": String(localized: "Dart and Flutter packages")
        case "npm": String(localized: "npm cache")
        case "cocoapods": String(localized: "CocoaPods cache")
        default: id
        }
    }

    static func named(_ id: String) -> RelocationTarget? { all.first { $0.id == id } }
}
