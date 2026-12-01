import SwiftUI
import HeadroomKit

/// Trash or Delete permanently. A nil selection means the covered findings differ ("Mixed").
struct ActionPicker: View {
    let selection: CleanAction?
    let onChange: (CleanAction) -> Void

    var body: some View {
        Picker("Action", selection: Binding<CleanAction?>(
            get: { selection },
            set: { if let action = $0 { onChange(action) } }
        )) {
            if selection == nil {
                Text("Mixed").tag(CleanAction?.none)
            }
            Text("Move to Trash").tag(CleanAction?.some(.trash))
            Text("Delete permanently").tag(CleanAction?.some(.delete))
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
    }
}
