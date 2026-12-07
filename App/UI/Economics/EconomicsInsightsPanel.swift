import Charts
import SwiftUI

/// Where the time went, as two rings, and a few plain sentences about it:
/// client work against your own, what the agents gave back, and whether the
/// pace leaves room to rest.
struct EconomicsInsightsPanel: View {
    @ObservedObject var model: EconomicsModel
    let existing: Set<UUID>
    let names: [UUID: String]

    struct Slice: Identifiable {
        var name: String
        var seconds: TimeInterval
        var color: Color
        var id: String { name }
    }

    /// A healthy week, for the pace sentence.
    private static let weeklyHours = 40.0

    var body: some View {
        let ledger = model.ledger
        let personalIDs = model.scopeIDs(.group(personal: true), existing: existing) ?? []
        let workIDs = model.scopeIDs(.group(personal: false), existing: existing) ?? []
        let personal = ledger?.scope(for: personalIDs) ?? .init()
        let work = ledger?.scope(for: workIDs) ?? .init()
        let all = model.summary(model.scopeIDs(.overview, existing: existing))
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: String(localized: "Your time, at a glance"), count: nil)
            HStack(alignment: .top, spacing: 18) {
                ring(
                    title: String(localized: "Work vs your own"),
                    slices: [
                        Slice(name: String(localized: "Client work"), seconds: work.workTime, color: Theme.highlight),
                        Slice(name: String(localized: "Your own projects"), seconds: personal.workTime, color: Theme.ok),
                    ]
                )
                ring(title: String(localized: "By project"), slices: projectSlices(ledger))
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(sentences(work: work, personal: personal, summary: all).enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .top, spacing: 8) {
                            TablerIcon(name: item.icon, size: 14, color: item.color)
                                .frame(width: 18)
                            Text(item.text)
                                .font(Theme.mono(.small))
                                .foregroundStyle(Theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .panel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.insights")
    }

    private func projectSlices(_ ledger: EconomicsLedger?) -> [Slice] {
        let palette: [Color] = [Theme.highlight, Theme.ok, Theme.warn, Theme.text.opacity(0.7), Theme.textDim]
        let rows = (ledger?.projects ?? [:])
            .filter { existing.contains($0.key) && model.isTracked($0.key) && $0.value.workTime > 0 }
            .sorted { $0.value.workTime > $1.value.workTime }
        var slices = rows.prefix(4).enumerated().map { index, row in
            Slice(name: names[row.key] ?? "—", seconds: row.value.workTime, color: palette[index])
        }
        let rest = rows.dropFirst(4).reduce(0) { $0 + $1.value.workTime }
        if rest > 0 { slices.append(Slice(name: String(localized: "Others"), seconds: rest, color: palette[4])) }
        return slices
    }

    private func ring(title: String, slices: [Slice]) -> some View {
        let total = slices.reduce(0) { $0 + $1.seconds }
        return VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(Theme.mono(.micro, .semibold))
                .foregroundStyle(Theme.textFaint)
            ZStack {
                if total > 0 {
                    Chart(slices) { slice in
                        SectorMark(angle: .value("Time", slice.seconds), innerRadius: .ratio(0.62), angularInset: 1.5)
                            .cornerRadius(2)
                            .foregroundStyle(slice.color)
                    }
                    .chartLegend(.hidden)
                } else {
                    Circle().strokeBorder(Theme.panelActive, lineWidth: 18)
                }
                VStack(spacing: 0) {
                    Text(total > 0 ? EconomicsFormat.duration(total) : "—")
                        .font(Theme.mono(.body, .semibold))
                        .foregroundStyle(total > 0 ? Theme.text : Theme.textFaint)
                    Text("work")
                        .font(Theme.mono(.micro))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .frame(width: 132, height: 132)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(slices.filter { $0.seconds > 0 }) { slice in
                    HStack(spacing: 6) {
                        Circle().fill(slice.color).frame(width: 7, height: 7)
                        Text(slice.name)
                            .lineLimit(1)
                            .foregroundStyle(Theme.textDim)
                        Spacer(minLength: 4)
                        Text(percent(slice.seconds / max(total, 1)))
                            .foregroundStyle(Theme.text)
                            .monospacedDigit()
                    }
                    .font(Theme.mono(.micro))
                }
            }
        }
        .frame(width: 170)
    }

    private struct Sentence {
        var icon: String
        var color: Color
        var text: String
    }

    private func sentences(work: EconomicsLedger.Scope, personal: EconomicsLedger.Scope, summary: ActivitySummary) -> [Sentence] {
        var result: [Sentence] = []
        if work.workTime > 0 {
            result.append(Sentence(icon: "briefcase", color: Theme.highlight, text: String(localized:
                "\(EconomicsFormat.duration(work.workTime)) on client work, worth \(model.money(work.workValue)). Well done.")))
        }
        if personal.workTime > 0 {
            result.append(Sentence(icon: "seedling", color: Theme.ok, text: String(localized:
                "\(EconomicsFormat.duration(personal.workTime)) on your own projects — you invested \(model.money(personal.workValue)) of your time in yourself.")))
        }
        let agentsAlone = (model.ledger?.total.workTime ?? 0) - summary.human
        if agentsAlone > 60 {
            result.append(Sentence(icon: "robot", color: Theme.highlight, text: String(localized:
                "Agents worked \(EconomicsFormat.duration(agentsAlone)) while you were away — time they gave back to you.")))
        }
        let weeks = max(model.interval.duration / (7 * 86_400), 1.0 / 7)
        let pace = summary.human / 3_600 / weeks
        if summary.human > 0 {
            if pace > Self.weeklyHours + 5 {
                result.append(Sentence(icon: "zzz", color: Theme.warn, text: String(localized:
                    "You are on a \(Int(pace.rounded()))-hour week. Take an evening off — the agents can keep going.")))
            } else {
                let spare = max(0, Self.weeklyHours - pace)
                result.append(Sentence(icon: "beach", color: Theme.ok, text: String(localized:
                    "A \(Int(pace.rounded()))-hour-week pace leaves you \(Int(spare.rounded())) hours of a \(Int(Self.weeklyHours))-hour week to rest and recharge.")))
            }
        }
        if result.isEmpty {
            result.append(Sentence(icon: "info-circle", color: Theme.textDim, text: String(localized:
                "Nothing measured in this range yet. Work in a followed project and this fills in.")))
        }
        return result
    }

    private func percent(_ value: Double) -> String { (value * 100).formatted(.number.precision(.fractionLength(0))) + "%" }
}
