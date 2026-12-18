import PhotonCore
import SwiftUI

/// Bits of UI shared by everything that runs Select Subject (Photos and Compose).
enum SubjectEngineUI {
    /// "Select Subject (Cloud: fal.ai (BiRefNet v2))" while a cloud or model engine works.
    static func busyLabel(_ label: String, choice: SubjectEngineChoice = .auto) -> String {
        let p = SubjectEngines.plan(choice).primary
        switch p.processing {
        case .cloud: return "\(label) (Cloud: \(p.name))"
        case .device: return p.id == "vision" ? label : "\(label) (\(p.name))"
        }
    }
}

/// Photoshop's dropdown beside the options bar's Select Subject button: Cloud (Detailed results)
/// or Device (Quicker results). It's the same setting as Settings ▸ AI & Remove.
struct SubjectProcessingMenu: View {
    @AppStorage("subject.processing") private var stored = ""
    @Environment(\.openSettings) private var openSettings

    private var current: SubjectProcessing {
        _ = stored      // re-read when the setting changes
        return SubjectEngines.effectiveProcessing
    }

    var body: some View {
        Menu {
            ForEach(SubjectProcessing.allCases, id: \.self) { p in
                Button { stored = p.rawValue } label: {
                    if current == p { Label(p.label, systemImage: "checkmark") } else { Text(p.label) }
                }
            }
            Divider()
            Text(detail)
            Button("Select Subject Settings…") { openSettings() }
        } label: {
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Select Subject processing: \(current.label)")
    }

    /// Which engine runs now, e.g. "Using fal.ai (BiRefNet v2)".
    private var detail: String {
        _ = stored
        let plan = SubjectEngines.plan()
        return "Using \(plan.primary.name)" + (plan.note == nil ? "" : " (cloud isn't set up)")
    }
}
