import Foundation
import HeadroomKit

/// How the last erase ended, with the message to show for a failure.
enum EraseResult: Equatable {
    case done
    case failed(String, needsAdministrator: Bool)

    init(error: Error) {
        if let refusal = error as? EraseRefusal {
            self = .failed(Self.message(for: refusal), needsAdministrator: false)
        } else if let eraseError = error as? EraseError {
            switch eraseError {
            case .needsAdministrator:
                self = .failed(
                    String(localized: "macOS needs administrator rights to erase this drive. Open Disk Utility, select the drive, and click Erase."),
                    needsAdministrator: true)
            case .failed(let text):
                self = .failed(text, needsAdministrator: false)
            }
        } else if let processError = error as? ProcessError {
            self = .failed(Self.message(for: processError), needsAdministrator: false)
        } else if error is CancellationError {
            self = .failed(String(localized: "Cancelled"), needsAdministrator: false)
        } else {
            self = .failed(error.localizedDescription, needsAdministrator: false)
        }
    }

    static func message(for refusal: EraseRefusal) -> String {
        switch refusal {
        case .driveChanged:
            String(localized: "The drive changed since you confirmed. Nothing was erased.")
        case .unresolvedDisk:
            Drive.unresolvedHelp
        case .holdsRelocations(let count):
            String(localized: "This drive holds \(count) relocated folders. Move them back first.")
        case .invalidName:
            String(localized: "Use a name of 1 to 255 bytes without / or : or control characters.")
        case .startupDisk, .internalDisk:
            String(localized: "Headroom does not erase internal or startup disks.")
        case .invalidDisk:
            String(localized: "This is not an external physical disk.")
        case .cannotListVolumes:
            String(localized: "Headroom could not list the drive's volumes, so it cannot rule out relocated folders on it. Nothing was erased.")
        }
    }

    private static func message(for error: ProcessError) -> String {
        switch error {
        case .notFound(let executable): String(localized: "Not found: \(executable)")
        case .timedOut(let seconds): String(localized: "Timed out after \(seconds) seconds")
        case .launchFailed(let text): text
        }
    }
}
