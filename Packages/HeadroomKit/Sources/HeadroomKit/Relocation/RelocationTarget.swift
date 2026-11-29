import Foundation

public enum TargetPrecondition: Sendable { case gradleDaemonsStopped, simulatorsShutDown }

/// One row of the relocation table in the spec.
public struct RelocationTarget: Sendable, Identifiable, Equatable {
    public let id: String
    /// The source as written in the spec (`~/…`); nil for `projects`, where the user picks the source.
    public let sourcePattern: String?
    /// Bundle ids of apps that must be quit first; each appears in `KnownApps.names`.
    public let quitFirst: [String]
    public let extraPrecondition: TargetPrecondition?

    /// Destination folder relative to the drive mount path.
    public func destinationRelativePath(source: URL) -> String {
        id == "projects" ? source.lastPathComponent : "Headroom/" + id
    }

    private static let xcode = "com.apple.dt.Xcode"
    private static let simulator = "com.apple.iphonesimulator"
    private static let androidStudio = "com.google.android.studio"
    private static let vsCode = "com.microsoft.VSCode"

    public static let all: [RelocationTarget] = [
        RelocationTarget(id: "projects", sourcePattern: nil, quitFirst: [xcode, androidStudio, vsCode], extraPrecondition: nil),
        RelocationTarget(id: "xcode.derived-data", sourcePattern: "~/Library/Developer/Xcode/DerivedData", quitFirst: [xcode], extraPrecondition: nil),
        RelocationTarget(id: "xcode.archives", sourcePattern: "~/Library/Developer/Xcode/Archives", quitFirst: [xcode], extraPrecondition: nil),
        RelocationTarget(id: "xcode.device-support", sourcePattern: "~/Library/Developer/Xcode/iOS DeviceSupport", quitFirst: [xcode], extraPrecondition: nil),
        RelocationTarget(id: "simulator.devices", sourcePattern: "~/Library/Developer/CoreSimulator/Devices", quitFirst: [simulator, xcode], extraPrecondition: .simulatorsShutDown),
        RelocationTarget(id: "android.sdk", sourcePattern: "~/Library/Android/sdk", quitFirst: [androidStudio], extraPrecondition: nil),
        RelocationTarget(id: "android.avd", sourcePattern: "~/.android/avd", quitFirst: [androidStudio], extraPrecondition: nil),
        RelocationTarget(id: "gradle", sourcePattern: "~/.gradle", quitFirst: [androidStudio], extraPrecondition: .gradleDaemonsStopped),
        RelocationTarget(id: "pub-cache", sourcePattern: "~/.pub-cache", quitFirst: [], extraPrecondition: nil),
        RelocationTarget(id: "npm", sourcePattern: "~/.npm", quitFirst: [], extraPrecondition: nil),
        RelocationTarget(id: "cocoapods", sourcePattern: "~/Library/Caches/CocoaPods", quitFirst: [], extraPrecondition: nil),
    ]
}
