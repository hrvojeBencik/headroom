import SwiftUI
import AppKit

struct MainWindowView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.selection }, set: { if let item = $0 { model.selection = item } })) {
                ForEach(SidebarItem.allCases) { item in
                    Label(String(localized: item.title), systemImage: item.symbol).tag(item)
                }
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            switch model.selection {
            case .overview: OverviewView()
            case .clean: CleanView()
            case .drives: DrivesView()
            case .history: HistoryView()
            case .apps: AppsView()
            }
        }
        .frame(minWidth: 720, minHeight: 460)
        .tracksWindowPresence()
        .sheet(item: Bindable(model).eraseSheetDrive) { drive in
            EraseSheet(drive: drive)
        }
        .sheet(item: Binding(get: { model.moveSheetDrive }, set: { if $0 == nil { model.dismissMoveSheet() } })) { drive in
            MoveFolderSheet(drive: drive)
        }
        .alert(
            "Delete the copy on \(model.driveCopyPrompt?.driveName ?? "")?",
            isPresented: Binding(get: { model.driveCopyPrompt != nil }, set: { if !$0 { model.driveCopyPrompt = nil } }),
            presenting: model.driveCopyPrompt
        ) { prompt in
            // The spec makes Delete the default here; the kit still refuses a copy that anything uses.
            Button("Delete", role: .destructive) { model.deleteDriveCopy(prompt) }
                .keyboardShortcut(.defaultAction)
            Button("Keep", role: .cancel) {}
        } message: { prompt in
            Text("\(model.displayPath(prompt.relocation.sourcePath)) is back on this Mac. The copy on \(prompt.driveName) is no longer used.")
        }
        .alert(
            "Interrupted operation",
            isPresented: Binding(get: { model.recoveryMessage != nil }, set: { if !$0 { model.recoveryMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.recoveryMessage ?? "")
        }
        .alert(
            "Headroom could not finish",
            isPresented: Binding(get: { model.relocationAlert != nil }, set: { if !$0 { model.relocationAlert = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.relocationAlert ?? "")
        }
    }
}
