import Foundation

struct GraphInspection {
    let pointer: CGPoint
    let samples: [MetricSnapshot]
    let selected: MetricSnapshot
    private let processHistory: [Date: ProcessRankings]

    var rankings: ProcessRankings? { processHistory[selected.timestamp] }

    static func update(
        _ previous: Self?, pointer: CGPoint, width: Double,
        samples: [MetricSnapshot], processHistory: [Date: ProcessRankings]
    ) -> Self? {
        if let previous, previous.pointer == pointer { return previous }
        // Only take a fresh snapshot when the pointer enters the plot.
        let frozenSamples = previous?.samples ?? samples
        guard width > 0,
              let selected = GraphTimeline.nearestSample(in: frozenSamples, at: pointer.x / width) else { return previous }
        return Self(pointer: pointer, samples: frozenSamples, selected: selected,
                    processHistory: previous?.processHistory ?? processHistory)
    }
}

enum GraphTimeline {
    static func position(of timestamp: Date, from start: Date, to end: Date) -> Double? {
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return nil }
        return min(1, max(0, timestamp.timeIntervalSince(start) / span))
    }

    static func nearestSample(in samples: [MetricSnapshot], at fraction: Double) -> MetricSnapshot? {
        guard fraction.isFinite, let first = samples.first, let last = samples.last else { return nil }
        let target = first.timestamp.addingTimeInterval(
            last.timestamp.timeIntervalSince(first.timestamp) * min(1, max(0, fraction))
        )
        return samples.min {
            abs($0.timestamp.timeIntervalSince(target)) < abs($1.timestamp.timeIntervalSince(target))
        }
    }

    // The chart plots at most 48 samples; its left edge is the oldest plotted sample.
    static func label(for samples: [MetricSnapshot]) -> String {
        guard let first = samples.suffix(48).first, let last = samples.last else { return "0s ago" }
        let seconds = max(0, Int(last.timestamp.timeIntervalSince(first.timestamp).rounded()))
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        let remainder = seconds % 60
        return remainder == 0 ? "\(minutes)m ago" : "\(minutes)m \(remainder)s ago"
    }
}
