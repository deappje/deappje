import DeappjeApp
import DeappjeCore
import SwiftUI

/// `-watch yes`: at the top of every screen, what Bob's phone receives of
/// the signed-in member's position, read off Bob's core every few seconds
/// after a sync, and how many positions this phone handed to its core.
/// A preview's look behind the screens, to see a moved simulated location
/// arrive on the other phone; the app itself never says where anyone is.
struct PreviewWatch: View {
    let seeded: PreviewSeed.Seeded
    let model: AppModel
    @State private var line = "Waiting for the first look at Bob's phone."

    var body: some View {
        Text(line)
            .font(.caption2.monospaced())
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(Color.yellow.opacity(0.3), ignoresSafeAreaEdges: .top)
            .accessibilityIdentifier("preview-watch")
            .task {
                while !Task.isCancelled {
                    _ = try? await seeded.other.core.sync()
                    let positions = await seeded.other.core.liveLocations(groupId: seeded.group)
                    let handed = model.positions.fixesHandled
                    if let mine = positions.first(where: { $0.userId == seeded.me.userId }) {
                        let taken = Date(timeIntervalSince1970: Double(mine.recordedAtMs) / 1000).formatted(date: .omitted, time: .standard)
                        line = "\(handed) positions to the core. Bob has yours of \(taken) at \(String(format: "%.4f, %.4f", mine.geo.lat, mine.geo.lng))."
                    } else {
                        line = "\(handed) positions to the core. Bob has none of yours."
                    }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }
}

extension View {
    /// The watch line on top, where `-watch yes` asked for it.
    func previewWatch(_ seeded: PreviewSeed.Seeded?, model: AppModel) -> some View {
        modifier(PreviewWatchAbove(seeded: seeded, model: model))
    }
}

/// The watch line, then the screens under it.
private struct PreviewWatchAbove: ViewModifier {
    let seeded: PreviewSeed.Seeded?
    let model: AppModel

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if let seeded {
                PreviewWatch(seeded: seeded, model: model)
            }
            content
        }
    }
}
