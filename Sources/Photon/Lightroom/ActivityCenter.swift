import PhotonCore
import SwiftUI

/// Long work going on in the background (merging many stacks, exporting several presets): a row
/// each over the photos with its progress and a cancel button, as Lightroom's activity at the top left.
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
        VStack(alignment: .leading, spacing: 6) {
            ForEach(center.running) { a in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(a.title).font(.system(size: 12, weight: .semibold))
                            Spacer(minLength: 12)
                            Text(a.cancelling ? "Cancelling…" : a.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)).monospacedDigit().lineLimit(1)
                        }
                        ProgressView(value: min(1, max(0, a.fraction))).progressViewStyle(.linear).controlSize(.small)
                    }
                    Button { a.cancel() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 15)) }
                        .buttonStyle(.plain).disabled(a.cancelling)
                        .help("Cancel. What's finished stays").accessibilityLabel("Cancel \(a.title)")
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(width: 340)
                .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.14), lineWidth: 1))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
