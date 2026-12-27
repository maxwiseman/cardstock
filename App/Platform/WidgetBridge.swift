import CardKit
import Foundation
import WidgetKit

/// Publish the latest committed state once a burst of local edits settles.
/// Incoming CloudKit or agent edits follow the same Workspace.refresh path.
@MainActor enum WidgetBridge {
    private static var pending: Task<Void, Never>?

    static func refresh(library: Library) {
        #if DEBUG
            guard !CommandLine.arguments.contains("--demo-progress"),
                !CommandLine.arguments.contains("--verify-cloud"),
                ProcessInfo.processInfo.environment["CARDSTOCK_DB"] == nil
            else { return }
        #endif
        guard let destination = WidgetSnapshot.location else { return }
        let url = library.url
        pending?.cancel()
        pending = Task {
            do {
                try await Task.sleep(for: .milliseconds(400))
                let snapshot = try await Task.detached(priority: .utility) {
                    let metrics = try Library.widgetMetrics(at: url)
                    return WidgetSnapshot(
                        due: metrics.due,
                        future: metrics.future.map { .init(date: $0.date, count: $0.count) },
                        days: metrics.days.map {
                            .init(date: $0.date, attempts: $0.score.attempts, correct: $0.score.correct)
                        },
                        expires: metrics.expires)
                }.value
                try Task.checkCancellation()
                guard snapshot != WidgetSnapshot.read(from: destination) else { return }
                try JSONEncoder().encode(snapshot).write(to: destination, options: .atomic)
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
            } catch {
                // Keep the last complete snapshot during a temporary database
                // lock or inaccessible group. The next refresh retries.
            }
        }
    }
}
