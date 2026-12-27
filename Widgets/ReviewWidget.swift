import SwiftUI
import WidgetKit

private nonisolated struct ReviewEntry: TimelineEntry {
    let date: Date
    let stats: WidgetSnapshot.Display?

    static var example: Self {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let days = [4, 8, 0, 6, 9, 3, 7].enumerated().map { index, count in
            WidgetSnapshot.Day(
                date: calendar.date(byAdding: .day, value: index - 6, to: today) ?? today,
                attempts: count, correct: max(0, count - 1))
        }
        return Self(date: .now, stats: .init(due: 12, days: days))
    }
}

private nonisolated struct ReviewProvider: TimelineProvider {
    func placeholder(in context: Context) -> ReviewEntry { .example }

    func getSnapshot(in context: Context, completion: @escaping (ReviewEntry) -> Void) {
        let now = Date.now
        let stats = WidgetSnapshot.location.flatMap(WidgetSnapshot.read)?.display(at: now)
        completion(context.isPreview && stats == nil ? .example : ReviewEntry(date: now, stats: stats))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ReviewEntry>) -> Void) {
        let now = Date.now
        guard let file = WidgetSnapshot.location, let snapshot = WidgetSnapshot.read(from: file),
            let current = snapshot.display(at: now)
        else {
            // The app reloads this timeline as soon as there's a fresh count.
            completion(Timeline(entries: [ReviewEntry(date: now, stats: nil)], policy: .never))
            return
        }
        var entries = [ReviewEntry(date: now, stats: current)]
        entries += snapshot.dates(after: now).map { ReviewEntry(date: $0, stats: snapshot.display(at: $0)) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

@main
struct ReviewWidget: Widget {
    private var families: [WidgetFamily] {
        #if os(iOS)
            [.systemSmall, .systemMedium, .accessoryCircular, .accessoryInline, .accessoryRectangular]
        #else
            [.systemSmall, .systemMedium]
        #endif
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: ReviewProvider()) { entry in
            ReviewWidgetView(entry: entry)
                .widgetURL(WidgetSnapshot.reviewURL)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Daily Review")
        .description("See what’s due and how you’ve reviewed this week. Tap to start a review.")
        .supportedFamilies(families)
    }
}

private struct ReviewWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ReviewEntry

    var body: some View {
        Group {
            if let stats = entry.stats {
                content(stats).privacySensitive()
            } else {
                unavailable
            }
        }
        .accessibilityHint("Open Cardstock for a review")
    }

    @ViewBuilder
    private func content(_ stats: WidgetSnapshot.Display) -> some View {
        switch family {
        #if os(iOS)
            case .accessoryInline:
                Label("\(stats.due) due", systemImage: "rectangle.stack")
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: -1) {
                        Text(stats.due, format: .number.notation(.compactName)).font(.headline).bold()
                        Text("due").font(.caption2)
                    }
                    .minimumScaleFactor(0.65).lineLimit(1)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(stats.due) cards due")
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Label("\(stats.due) due", systemImage: "rectangle.stack.fill").font(.headline)
                    Text(stats.today == 1 ? "1 review today" : "\(stats.today) reviews today").font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.7)
        #endif
        case .systemMedium:
            HStack(spacing: 16) {
                summary(stats)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Last 7 days").font(.subheadline.weight(.semibold))
                    bars(stats.days, labels: true)
                    if let recall = stats.recall {
                        Text("\(recall.formatted(.percent.precision(.fractionLength(0)))) recall")
                            .foregroundStyle(.secondary).font(.caption).lineLimit(1)
                    } else {
                        Text("No reviews yet").foregroundStyle(.secondary).font(.caption)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        default:
            VStack(alignment: .leading, spacing: 10) {
                summary(stats)
                bars(stats.days, labels: false).frame(maxHeight: 28)
            }
        }
    }

    private func summary(_ stats: WidgetSnapshot.Display) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Cardstock", systemImage: "rectangle.stack.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.indigo)
                .widgetAccentable()
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(stats.due, format: .number.notation(.compactName))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                Text("due").font(.headline)
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("\(stats.due) cards due")
            Text(stats.today == 1 ? "1 review today" : "\(stats.today) reviews today")
                .font(.caption).foregroundStyle(.secondary)
            if family == .systemMedium {
                Spacer(minLength: 0)
                Label("Review", systemImage: "play.fill").font(.callout.weight(.medium))
                    .foregroundStyle(.indigo).widgetAccentable()
            }
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func bars(_ days: [WidgetSnapshot.Day], labels: Bool) -> some View {
        let peak = CGFloat(max(1, days.map(\.attempts).max() ?? 0))
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(days, id: \.date) { day in
                VStack(spacing: 4) {
                    GeometryReader { space in
                        let barHeight = space.size.height * CGFloat(day.attempts) / peak
                        Capsule()
                            .fill(day.attempts == 0 ? Color.secondary.opacity(0.24) : Color.indigo)
                            .frame(height: max(3, barHeight))
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .widgetAccentable(day.attempts > 0)
                    }
                    if labels {
                        Text(day.date, format: .dateTime.weekday(.narrow))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(day.date, format: .dateTime.weekday(.wide)))
                .accessibilityValue(day.attempts == 1 ? "1 review" : "\(day.attempts) reviews")
            }
        }
    }

    @ViewBuilder
    private var unavailable: some View {
        #if os(iOS)
            if family == .accessoryCircular {
                Image(systemName: "rectangle.stack").accessibilityLabel("Open Cardstock")
            } else {
                Label("Open Cardstock", systemImage: "rectangle.stack").font(.headline)
            }
        #else
            Label("Open Cardstock", systemImage: "rectangle.stack").font(.headline)
        #endif
    }
}
