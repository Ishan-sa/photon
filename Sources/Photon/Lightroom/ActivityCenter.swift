import PhotonCore
import SwiftUI

/// Long work going on in the background (merging many stacks, exporting several presets): a row
/// each above the photos with its progress and a cancel button, as Lightroom's activity at the top left.
@MainActor @Observable final class ActivityCenter {
    static let shared = ActivityCenter()

    @MainActor @Observable final class Activity: Identifiable {
        let id = UUID()
        let title: String
        var detail = ""
        /// 0…1.
        var fraction = 0.0
        var cancelling = false
        let flag = EnhanceSession.CancelFlag()
        init(_ title: String) { self.title = title }
        func cancel() { cancelling = true; flag.set() }
    }

    private(set) var running: [Activity] = []

    func start(_ title: String) -> Activity {
        let a = Activity(title)
        running.append(a)
        return a
    }

    func end(_ a: Activity) { running.removeAll { $0.id == a.id } }
}

struct ActivityRows: View {
    private var center: ActivityCenter { .shared }

    var body: some View {
        ForEach(center.running) { a in
            HStack(spacing: 12) {
                Text(a.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).layoutPriority(1)
                ProgressView(value: min(1, max(0, a.fraction))).progressViewStyle(.linear).controlSize(.small).frame(minWidth: 60, maxWidth: 260)
                Text(a.cancelling ? "Cancelling…" : a.detail).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button { a.cancel() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 14)) }
                    .buttonStyle(.plain).disabled(a.cancelling)
                    .help("Cancel. What's finished stays").accessibilityLabel("Cancel \(a.title)")
            }
            .padding(.horizontal, 14).frame(height: 30)
            .background(Color.accentColor.opacity(0.16)).background(Color(nsColor: .windowBackgroundColor))
            Divider()
        }
    }
}
