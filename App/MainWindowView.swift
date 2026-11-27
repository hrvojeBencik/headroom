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
            }
        }
        .frame(minWidth: 720, minHeight: 460)
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }
}
