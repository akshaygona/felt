import Charts
import PokerKit
import SwiftUI

extension Int {
    var tone: Color { self > 0 ? .good : self < 0 ? .bad : .ink }

    /// For VoiceOver, which can skip the sign in "-$3".
    var spokenResult: String { self > 0 ? "won \(money)" : self < 0 ? "lost \((-self).money)" : "broke even" }

    /// "1 hand", "32 hands".
    func counted(_ word: String) -> String { "\(formatted()) \(word)\(self == 1 ? "" : "s")" }
}

extension Date {
    /// "Dec 19, 2026".
    var day: String { formatted(.dateTime.month(.abbreviated).day().year()) }
}

extension View {
    func heading() -> some View { font(.title2.bold()).accessibilityAddTraits(.isHeader) }
}

/// The one number a page leads with.
struct BigResult: View {
    let cents: Int
    @ScaledMetric(relativeTo: .largeTitle) private var size = 54

    var body: some View {
        Text(cents.signedMoney)
            .font(.system(size: size, weight: .bold, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.5)
            .foregroundStyle(cents.tone)
            .accessibilityLabel(cents.spokenResult)
    }
}

/// A figure with what it means under it.
struct Stat: View {
    let value: String
    let label: String
    var color = Color.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).figure(.title3).foregroundStyle(color)
            Text(label).font(.footnote).foregroundStyle(Color.dim)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Stats side by side, or two by two when they do not fit.
struct StatRow: View {
    let stats: [Stat]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(stats.indices, id: \.self) { i in
                    if i > 0 { Spacer(minLength: 14) }
                    stats[i]
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: 2), spacing: 14) {
                ForEach(stats.indices, id: \.self) { stats[$0] }
            }
        }
    }
}

/// A line through numbered points. While a finger is on it, `touched` is the point under the finger.
struct TrendLine: View {
    struct Point: Identifiable {
        let id: Int
        let value: Double
        /// What VoiceOver says: which point this is, and its value.
        let name: String
        let spoken: String
    }

    let title: String
    let points: [Point]
    @Binding var touched: Int?
    /// Results are green above zero and red below it. Every other line is brass.
    var isResult = false
    var includesZero = true
    /// What stands under the two ends.
    var ends: [String] = []
    let label: (Double) -> String

    var body: some View {
        // Spelled out types and small steps, here and in the other views, because newer compilers give up without them.
        let last = points[points.count - 1], marked = points.first { $0.id == touched } ?? last
        let values: [Double] = points.map(\.value) + (includesZero ? [0] : [])
        let lowest: Double = values.min()!, highest: Double = values.max()!
        // Without a spread, three gridlines within a cent of each other would all say $0.
        let room: Double = highest > lowest ? (highest - lowest) * 0.07 : isResult ? 10_00 : 0.01
        let low = lowest - room, high = highest + room
        let zero = CGFloat(high / (high - low))
        let line: [Gradient.Stop] = isResult ? [.init(color: .good, location: zero), .init(color: .bad, location: zero)] : [.init(color: .brass, location: 0)]
        let wash: [Gradient.Stop] = [.init(color: .good.opacity(0.3), location: 0), .init(color: .good.opacity(0.03), location: zero),
                                     .init(color: .bad.opacity(0.03), location: zero), .init(color: .bad.opacity(0.3), location: 1)]
        let places: ClosedRange<Int> = min(points[0].id, last.id - 1)...last.id
        VStack(spacing: 6) {
            Chart {
                ForEach(points) { point in
                    if isResult {
                        AreaMark(x: .value("Place", point.id), yStart: .value("Zero", 0), yEnd: .value("Value", point.value))
                            .foregroundStyle(.linearGradient(stops: wash, startPoint: .top, endPoint: .bottom))
                            .alignsMarkStylesWithPlotArea()
                            .accessibilityHidden(true)
                    }
                    LineMark(x: .value("Place", point.id), y: .value("Value", point.value))
                        .foregroundStyle(.linearGradient(stops: line, startPoint: .top, endPoint: .bottom))
                        .alignsMarkStylesWithPlotArea()
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .accessibilityLabel(point.name)
                        .accessibilityValue(point.spoken)
                }
                if isResult {
                    RuleMark(y: .value("Zero", 0)).lineStyle(StrokeStyle(lineWidth: 1)).foregroundStyle(Color.ink.opacity(0.35)).accessibilityHidden(true)
                }
                if touched != nil {
                    RuleMark(x: .value("Place", marked.id)).lineStyle(StrokeStyle(lineWidth: 1)).foregroundStyle(Color.ink.opacity(0.5)).accessibilityHidden(true)
                }
                PointMark(x: .value("Place", marked.id), y: .value("Value", marked.value))
                    .symbolSize(70)
                    .foregroundStyle(!isResult ? .brass : marked.value < 0 ? Color.bad : .good)
                    .accessibilityHidden(true)
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { mark in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.ink.opacity(0.08))
                    AxisValueLabel {
                        if let value = mark.as(Double.self) { Text(label(value)).figure(.caption, weight: .medium).foregroundStyle(Color.dim) }
                    }
                }
            }
            .chartYScale(domain: low...high)
            .chartXScale(domain: places, range: .plotDimension(startPadding: 2, endPadding: 8))
            .chartXSelection(value: Binding { touched } set: { place in
                touched = place.flatMap { place in points.min { abs($0.id - place) < abs($1.id - place) }?.id }
            })
            if ends.count == 2 {
                HStack { Text(ends[0]); Spacer(); Text(ends[1]) }.font(.caption).foregroundStyle(Color.dim)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
