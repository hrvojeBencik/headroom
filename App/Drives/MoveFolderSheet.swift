import SwiftUI
import AppKit
import HeadroomKit

/// What a target's source is on disk, as the checklist shows it.
enum SourceStatus: Equatable {
    case measuring
    case notFound
    /// A link or a file: already moved, or not something Headroom moves.
    case notFolder
    case unreadable
    case size(Int64)
}

/// Picks folders to move to a drive, checks their preconditions and runs the moves one after another.
struct MoveFolderSheet: View {
    @Environment(AppModel.self) private var model
    let drive: Drive

    @State private var statuses: [String: SourceStatus] = [:]
    @State private var checked: Set<String> = []
    @State private var projectsSource: URL?
    @State private var failures: [String: [RelocationFailure]] = [:]
    @State private var isChecking = false
    @State private var rejection: String?
    /// Measures the folder picked with Choose…; cancelled when the sheet closes.
    @State private var projectsMeasure: Task<Void, Never>?

    /// The drive as currently mounted, for its free space.
    private var currentDrive: Drive { model.drives.first { $0.id == drive.id } ?? drive }
    private var isConnected: Bool { model.drives.contains { $0.id == drive.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move folders to \(drive.name)").font(.headline)
            if model.moveProgress.isEmpty {
                checklist
                footer
            } else {
                progress
            }
        }
        .padding(20)
        .frame(width: 540)
        .interactiveDismissDisabled(model.isMoving)
        .onExitCommand { model.dismissMoveSheet() }
        .task { await measureAll() }
        .onDisappear { projectsMeasure?.cancel() }
        .alert("Choose another folder", isPresented: Binding(get: { rejection != nil }, set: { if !$0 { rejection = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(rejection ?? "")
        }
    }

    // MARK: Checklist

    private var checklist: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(RelocationTarget.all) { target in
                    row(for: target)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 380)
    }

    private func row(for target: RelocationTarget) -> some View {
        let isOn = Binding<Bool>(
            get: { checked.contains(target.id) },
            set: { on in
                if on { checked.insert(target.id) } else { checked.remove(target.id) }
                failures[target.id] = nil
            })
        let choose: (() -> Void)? = target.id == "projects" ? { chooseProjectsFolder() } : nil
        return TargetChecklistRow(
            target: target,
            sourcePath: sourceURL(for: target).map { model.displayPath($0.path(percentEncoded: false)) },
            status: status(for: target),
            movedTo: movedTo(target),
            failures: failures[target.id] ?? [],
            isOn: isOn,
            choose: choose,
            onFixed: { failures[target.id] = nil })
        .disabled(isChecking)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 4) {
                Text("Total")
                SizeText(totalBytes)
                Text("of")
                SizeText(currentDrive.freeBytes)
                Text("free on \(drive.name)")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if totalBytes + ByteUnits.spaceMargin > currentDrive.freeBytes && totalBytes > 0 {
                Text("The checked folders need more space than \(drive.name) has free, with 2 GB to spare.")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            if !isConnected {
                Text("This drive is no longer connected.").font(.callout).foregroundStyle(.secondary)
            }
            if !failures.isEmpty {
                Text("Fix the problems above, then click Move again.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if isChecking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { model.dismissMoveSheet() }
                    .keyboardShortcut(.cancelAction)
                Button("Move", action: move)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.isEmpty || isChecking || model.relocationActionsDisabled || !isConnected)
            }
        }
    }

    // MARK: Progress

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.moveProgress) { item in
                ProgressRow(title: title(item), state: state(item))
            }
            if !model.isMoving {
                let moved = model.moveProgress.compactMap(\.movedBytes).reduce(0, +)
                if moved > 0 {
                    Text("Moved \(moved.formatted(ByteCountFormatStyle(style: .file)))").font(.title)
                    Text("Check that your tools work with the moved folders, then choose Delete backup or Undo for each on the Drives screen.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                if model.isMoving {
                    Button("Stop") { model.stopRelocationOperation() }
                        .keyboardShortcut(".", modifiers: .command)
                        .disabled(model.relocationActivity?.stoppable != true)
                } else {
                    Button("Done") { model.dismissMoveSheet() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func title(_ item: MoveProgressItem) -> String {
        switch item.step {
        case .waiting, .failed: item.title
        case .copying: String(localized: "\(item.title): Copying…")
        case .verifying: String(localized: "\(item.title): Verifying…")
        case .linking: String(localized: "\(item.title): Linking…")
        case .puttingBack: String(localized: "\(item.title): Putting things back…")
        case .done:
            if let bytes = item.movedBytes {
                String(localized: "\(item.title): Moved \(bytes.formatted(ByteCountFormatStyle(style: .file)))")
            } else {
                item.title
            }
        }
    }

    private func state(_ item: MoveProgressItem) -> ProgressRow.State {
        switch item.step {
        case .waiting: .waiting
        case .copying, .verifying, .linking, .puttingBack: .running
        case .done: .done
        case .failed(let reason): .failed(reason)
        }
    }

    // MARK: Sources

    private func sourceURL(for target: RelocationTarget) -> URL? {
        if let pattern = target.sourcePattern { return HomePaths(home: model.homeURL).expand(pattern) }
        return projectsSource
    }

    private func status(for target: RelocationTarget) -> SourceStatus? {
        guard sourceURL(for: target) != nil else { return nil }
        return statuses[target.id] ?? .measuring
    }

    /// The drive name a cache target is already moved to. A projects folder is checked by its own source instead.
    private func movedTo(_ target: RelocationTarget) -> String? {
        guard target.id != "projects", let r = model.relocations.first(where: { $0.targetId == target.id }) else { return nil }
        return model.driveName(for: r)
    }

    private var selection: [(RelocationTarget, URL)] {
        RelocationTarget.all.compactMap { target in
            guard checked.contains(target.id), movedTo(target) == nil, case .size = status(for: target),
                  let url = sourceURL(for: target) else { return nil }
            return (target, url)
        }
    }

    private var totalBytes: Int64 {
        selection.reduce(0) { total, entry in
            if case .size(let bytes) = statuses[entry.0.id] { return total + bytes }
            return total
        }
    }

    private func measureAll() async {
        let targets = RelocationTarget.all.compactMap { t in sourceURL(for: t).map { (t.id, $0) } }
        await withTaskGroup(of: (String, SourceStatus).self) { group in
            for (id, url) in targets {
                group.addTask { (id, await Self.status(of: url)) }
            }
            for await (id, status) in group {
                statuses[id] = status
            }
        }
    }

    /// Reads the source's kind and measures a real folder, off the main actor.
    nonisolated static func status(of url: URL) async -> SourceStatus {
        let path = url.path(percentEncoded: false)
        guard let type = try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType else {
            return .notFound
        }
        guard type == .typeDirectory else { return .notFolder }
        do {
            return .size(try await SizeCalculator().measure(url).allocatedBytes)
        } catch {
            return .unreadable
        }
    }

    private func chooseProjectsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = model.homeURL
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose a folder in your home folder to move to \(drive.name).")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let refusal = model.projectsSourceRefusal(url) {
            rejection = refusal
            return
        }
        projectsSource = url
        failures["projects"] = nil
        statuses["projects"] = .measuring
        checked.insert("projects")
        projectsMeasure?.cancel()
        projectsMeasure = Task {
            let status = await Self.status(of: url)
            if !Task.isCancelled && projectsSource == url { statuses["projects"] = status }
        }
    }

    // MARK: Move

    /// Checks every checked target's preconditions; runs the moves only when none failed.
    private func move() {
        let targets = selection
        guard !targets.isEmpty else { return }
        let destination = currentDrive
        isChecking = true
        failures = [:]
        Task {
            var found: [String: [RelocationFailure]] = [:]
            for (target, source) in targets {
                let result = await model.preconditionFailures(target, source: source, drive: destination)
                if !result.isEmpty { found[target.id] = result }
            }
            failures = found
            isChecking = false
            if found.isEmpty { model.relocate(targets, to: destination) }
        }
    }
}

/// One target in the Move folder sheet: available with its size, already moved, not found, or with the precondition
/// failures that stopped it.
struct TargetChecklistRow: View {
    let target: RelocationTarget
    let sourcePath: String?
    let status: SourceStatus?
    let movedTo: String?
    let failures: [RelocationFailure]
    @Binding var isOn: Bool
    let choose: (() -> Void)?
    let onFixed: () -> Void

    private var isAvailable: Bool {
        guard movedTo == nil, case .size = status else { return false }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Toggle(isOn: $isOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(target.displayName)
                        if let sourcePath {
                            Text(sourcePath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        } else {
                            Text("Choose a folder in your home folder").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!isAvailable)
                Spacer()
                if let choose { Button("Choose…", action: choose) }
                statusView.font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(failures.enumerated()), id: \.offset) { _, failure in
                RelocationFailureView(failure: failure, onFixed: onFixed)
                    .padding(.leading, 20)
            }
        }
    }

    @ViewBuilder private var statusView: some View {
        if let movedTo {
            Text("Moved to \(movedTo)")
        } else {
            switch status {
            case nil: EmptyView()
            case .measuring?: ProgressView().controlSize(.small)
            case .notFound?: Text("Not found")
            case .notFolder?: Text("Not a folder")
            case .unreadable?: Text("Cannot read")
            case .size(let bytes)?: SizeText(bytes)
            }
        }
    }
}

/// A refusal in the shared wording, with its fix: quit an app (the user does it), stop Gradle daemons or shut down
/// simulators.
struct RelocationFailureView: View {
    @Environment(AppModel.self) private var model
    let failure: RelocationFailure
    var onFixed: () -> Void = {}

    @State private var appToQuit: RunningApp?
    @State private var isFixing = false
    @State private var fixError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(RelocationText.failure(failure), systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            fixButtons
            if let fixError {
                Text(fixError).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert(
            "Quit \(appToQuit?.name ?? "")",
            isPresented: Binding(get: { appToQuit != nil }, set: { if !$0 { appToQuit = nil } }),
            presenting: appToQuit
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { app in
            Text("Save your work in \(app.name) and quit it, then try again. Headroom does not quit apps for you.")
        }
    }

    @ViewBuilder private var fixButtons: some View {
        switch failure {
        case .appsRunning(let apps):
            HStack {
                ForEach(apps, id: \.bundleID) { app in
                    Button("Quit \(app.name)") { appToQuit = app }
                }
            }
            .controlSize(.small)
        case .gradleDaemonsRunning:
            fixButton("Stop Gradle daemons") { await model.stopGradleDaemons() }
        case .simulatorsBooted:
            fixButton("Shut down simulators") { await model.shutDownSimulators() }
        default:
            EmptyView()
        }
    }

    private func fixButton(_ title: LocalizedStringKey, _ action: @escaping @MainActor () async -> String?) -> some View {
        HStack {
            Button(title) {
                isFixing = true
                fixError = nil
                Task {
                    let error = await action()
                    isFixing = false
                    if let error { fixError = error } else { onFixed() }
                }
            }
            .disabled(isFixing)
            if isFixing { ProgressView().controlSize(.small) }
        }
        .controlSize(.small)
    }
}
