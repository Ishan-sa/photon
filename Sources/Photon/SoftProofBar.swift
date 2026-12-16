import PhotonCore
import SwiftUI

/// Soft proofing controls, shown above the photo while proofing. STUB until implemented.
struct SoftProofBar: View {
    @Bindable var model: LibraryModel

    var body: some View {
        HStack {
            Text("Soft Proofing").font(.callout.weight(.medium))
            Spacer()
            Button("Done") { model.softProof = nil }.controlSize(.small)
        }
        .padding(.horizontal, 12).frame(height: 30).background(Color(white: 0.16))
    }
}
