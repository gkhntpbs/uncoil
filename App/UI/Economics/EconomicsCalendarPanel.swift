import SwiftUI

/// The calendar: weeks as rows under a month band, each day carrying a chip
/// per project worked on, in that project's own colour — the time, and what
/// it is worth. A year is twelve month cards.
struct EconomicsCalendarPanel: View {
    @ObservedObject var model: EconomicsModel
    let ids: Set<UUID>?
    @EnvironmentObject private var projectStore: ProjectStore

    private static let gridInset: CGFloat = 0
    private static let chipRadius = Theme.Radius.chip
    private static let cellHeight: CGFloat = 104
    private static let bandWidth: CGFloat = 26
    private static let weekWidth: CGFloat = 30
    private static let totalWidth: CGFloat = 112
    private static let maxChips = 3

    var body: some View {
        let buckets = model.calendarBuckets(ids)
        VStack(alignment: .leading, spacing: 0) {
            header(buckets)
            Group {
                if model.calendarMode == .year {
                    year(buckets).padding(12)
                } else {
                    grid(buckets)
                }
            }
            totals(buckets)
        }
        .panel()
        .onAppear { model.loadLongActivity() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("economics.calendar")
    }

    // MARK: Header

    private func header(_ buckets: [EconomicsCalendar.Bucket]) -> some View {
        HStack(spacing: 8) {
            circleButton("chevron-left", id: "back") { model.stepCalendar(-1) }
            Button {
                model.calendarAnchor = Date()
            } label: {
                Text(nowTitle)
                    .font(Theme.mono(.small, .semibold))
                    .foregroundStyle(isCurrent ? Theme.highlight : Theme.textDim)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .overlay(Capsule().strokeBorder(isCurrent ? Theme.highlight.opacity(0.7) : Theme.border, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.pressable)
            .accessibilityIdentifier("economics.calendar.today")
            circleButton("chevron-right", id: "forward") { model.stepCalendar(1) }
            Text(title(buckets))
                .font(Theme.mono(.large, .bold))
                .foregroundStyle(Theme.text)
                .padding(.leading, 4)
                .lineLimit(1)
            Spacer(minLength: 8)
            modePicker
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var isCurrent: Bool {
        let unit: Calendar.Component = model.calendarMode == .year ? .year : (model.calendarMode == .month ? .month : .weekOfYear)
        return Calendar.current.isDate(model.calendarAnchor, equalTo: .now, toGranularity: unit)
    }

    private var nowTitle: String {
        switch model.calendarMode {
        case .week: String(localized: "This week")
        case .month: String(localized: "This month")
        case .year: String(localized: "This year")
        }
    }

    private func circleButton(_ icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            TablerIcon(name: icon, size: 12, color: Theme.textDim)
                .frame(width: 26, height: 26)
                .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("economics.calendar.\(id)")
    }

    private var modePicker: some View {
        HStack(spacing: 2) {
            ForEach(EconomicsCalendar.Mode.allCases) { mode in
                let selected = mode == model.calendarMode
                Button {
                    model.calendarMode = mode
                    model.calendarAnchor = Date()
                } label: {
                    Text(name(mode))
                        .font(Theme.mono(.small, selected ? .bold : .medium))
                        .foregroundStyle(selected ? Theme.bg : Theme.textDim)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(selected ? Theme.highlight : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("economics.calendar.\(mode.rawValue)")
            }
        }
        .padding(3)
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
    }

    private func name(_ mode: EconomicsCalendar.Mode) -> String {
        switch mode {
        case .week: String(localized: "Weeks")
        case .month: String(localized: "Month")
        case .year: String(localized: "Year")
        }
    }

    private func title(_ buckets: [EconomicsCalendar.Bucket]) -> String {
        guard let first = buckets.first, let last = buckets.last else { return "" }
        switch model.calendarMode {
        case .week:
            return "\(first.start.formatted(.dateTime.day().month(.abbreviated))) – \(last.start.formatted(.dateTime.day().month(.abbreviated).year()))"
        case .month: return first.start.formatted(.dateTime.month(.wide).year())
        case .year: return first.start.formatted(.dateTime.year())
        }
    }

    // MARK: Grid

    private struct Week: Identifiable {
        var number: Int
        var month: Date
        var cells: [EconomicsCalendar.Bucket?]
        var id: Int { number * 10_000 + Calendar.current.component(.year, from: month) }
        var days: [EconomicsCalendar.Bucket] { cells.compactMap { $0 } }
    }

    private func weeks(_ buckets: [EconomicsCalendar.Bucket]) -> [Week] {
        let calendar = Calendar.current
        let leading = buckets.first.map { (calendar.component(.weekday, from: $0.start) - calendar.firstWeekday + 7) % 7 } ?? 0
        var cells: [EconomicsCalendar.Bucket?] = Array(repeating: nil, count: leading) + buckets.map { Optional($0) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return stride(from: 0, to: cells.count, by: 7).compactMap { index in
            let row = Array(cells[index..<index + 7])
            guard let any = row.compactMap({ $0 }).first else { return nil }
            // A week belongs to the month of its Thursday, as week numbers do.
            let middle = row[3]?.start ?? any.start
            return Week(number: calendar.component(.weekOfYear, from: any.start), month: middle, cells: row)
        }
    }

    private func grid(_ buckets: [EconomicsCalendar.Bucket]) -> some View {
        let rows = weeks(buckets)
        var bands: [(month: Date, weeks: [Week])] = []
        for week in rows {
            if let last = bands.last, Calendar.current.isDate(last.month, equalTo: week.month, toGranularity: .month) {
                bands[bands.count - 1].weeks.append(week)
            } else {
                bands.append((week.month, [week]))
            }
        }
        return VStack(spacing: 0) {
            columnHeader
            ForEach(Array(bands.enumerated()), id: \.offset) { index, band in
                // The band takes the rows' height rather than proposing one.
                VStack(spacing: 0) {
                    ForEach(band.weeks) { week in
                        row(week)
                    }
                }
                .padding(.leading, Self.bandWidth)
                .overlay(alignment: .leading) { monthBand(band.month) }
                .overlay(alignment: .top) {
                    if index > 0 { Rectangle().fill(Theme.textFaint.opacity(0.6)).frame(height: 1) }
                }
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private var columnHeader: some View {
        let calendar = Calendar.current
        let symbols = calendar.weekdaySymbols
        let ordered = Array(symbols[(calendar.firstWeekday - 1)...] + symbols[..<(calendar.firstWeekday - 1)])
        return HStack(spacing: 0) {
            Text("MO").frame(width: Self.bandWidth)
            Text("WK").frame(width: Self.weekWidth)
            ForEach(ordered, id: \.self) { day in
                Text(day.uppercased())
                    .lineLimit(1)
                    .padding(.leading, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.calendarMode == .week {
                Text("WEEK").padding(.trailing, 10).frame(width: Self.totalWidth, alignment: .trailing)
            }
        }
        .font(Theme.mono(.micro, .semibold))
        .foregroundStyle(Theme.textFaint)
        .frame(height: 26)
        .background(Theme.bg.opacity(0.35))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.textFaint.opacity(0.6)).frame(height: 1) }
    }

    private func monthBand(_ month: Date) -> some View {
        let letters = Array(month.formatted(.dateTime.month(.abbreviated)).uppercased().filter(\.isLetter))
        return VStack(spacing: 1) {
            ForEach(Array(letters.enumerated()), id: \.offset) { _, letter in
                Text(String(letter))
            }
        }
        .font(Theme.mono(.micro, .bold))
        .foregroundStyle(Theme.textDim)
        .frame(width: Self.bandWidth)
        .frame(maxHeight: .infinity)
        .background(Theme.panelActive.opacity(0.55))
    }

    private func row(_ week: Week) -> some View {
        let isThisWeek = week.days.contains { Calendar.current.isDateInToday($0.start) }
        return HStack(spacing: 0) {
            Text("\(week.number)")
                .font(Theme.mono(.small, .bold))
                .foregroundStyle(isThisWeek ? Theme.bg : Theme.textDim)
                .padding(.top, 6)
                .frame(width: Self.weekWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(isThisWeek ? Theme.highlight : Theme.panelActive.opacity(0.9))
            ForEach(0..<7, id: \.self) { index in
                cell(week.cells[index])
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.border).frame(width: 1) }
            }
            if model.calendarMode == .week {
                weekTotal(week.days)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.border).frame(width: 1) }
            }
        }
        .frame(height: rowHeight(week))
        .background(isThisWeek ? Theme.highlight.opacity(0.06) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    /// Empty weeks stay short; a week with work grows to fit its chips.
    private func rowHeight(_ week: Week) -> CGFloat {
        let most = week.days.map { min(chips($0).count, Self.maxChips + 1) }.max() ?? 0
        return most == 0 ? 46 : 30 + CGFloat(most) * 36
    }

    @ViewBuilder
    private func cell(_ bucket: EconomicsCalendar.Bucket?) -> some View {
        if let bucket {
            let calendar = Calendar.current
            let isToday = calendar.isDateInToday(bucket.start)
            let future = bucket.start > .now
            let day = calendar.component(.day, from: bucket.start)
            let chips = chips(bucket)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 0) {
                    Text(day == 1 ? bucket.start.formatted(.dateTime.day().month(.abbreviated)) : "\(day)")
                        .font(Theme.mono(.small, .bold))
                        .foregroundStyle(isToday ? Theme.bg : (future ? Theme.textFaint : Theme.text))
                        .padding(.horizontal, isToday ? 4 : 0)
                        .background(isToday ? Theme.highlight : .clear, in: RoundedRectangle(cornerRadius: 3))
                    Spacer(minLength: 0)
                }
                ForEach(chips.prefix(Self.maxChips), id: \.id) { chip in
                    chipView(chip)
                }
                if chips.count > Self.maxChips {
                    Text(String(localized: "+\(chips.count - Self.maxChips) more"))
                        .font(Theme.mono(.micro, .medium))
                        .foregroundStyle(Theme.textFaint)
                }
                Spacer(minLength: 0)
            }
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(future ? Theme.bg.opacity(0.25) : .clear)
            .overlay {
                if isToday {
                    Rectangle().strokeBorder(Theme.highlight, lineWidth: 1.5)
                }
            }
            .help(dayHelp(bucket))
            .accessibilityElement(children: .combine)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bg.opacity(0.4))
        }
    }

    // MARK: Chips

    private struct Chip {
        var id: String
        var title: String
        var detail: String?
        var trailing: String?
        var color: Color
        var outlined = false
    }

    private func chips(_ bucket: EconomicsCalendar.Bucket) -> [Chip] {
        var result: [Chip] = []
        if bucket.received > 0 {
            result.append(Chip(id: "received", title: String(localized: "Payment"), detail: nil,
                               trailing: "+\(model.moneyCompact(bucket.received))", color: Theme.ok, outlined: true))
        }
        if bucket.invoiced > 0 {
            result.append(Chip(id: "invoiced", title: String(localized: "Invoice"), detail: nil,
                               trailing: model.moneyCompact(bucket.invoiced), color: Theme.textDim, outlined: true))
        }
        let projects = bucket.projects.sorted { $0.value.workTime > $1.value.workTime }
        for (id, scope) in projects {
            let project = projectStore.projects.first { $0.id == id }
            result.append(Chip(
                id: id.uuidString,
                title: project?.name ?? String(localized: "Other"),
                detail: scope.workValue > 0 ? model.moneyCompact(scope.workValue) : nil,
                trailing: EconomicsFormat.duration(scope.workTime),
                color: Self.color(for: project, id: id)
            ))
        }
        return result
    }

    private func chipView(_ chip: Chip) -> some View {
        let detail = [chip.trailing, chip.detail].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 0) {
            Text(chip.title)
                .font(Theme.mono(.micro, .bold))
                .foregroundStyle(chip.outlined ? chip.color : Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            if !detail.isEmpty {
                Text(detail)
                    .font(Theme.mono(.micro))
                    .foregroundStyle(chip.outlined ? chip.color : Theme.text.opacity(0.75))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            chip.outlined
                ? AnyShapeStyle(chip.color.opacity(0.08))
                : AnyShapeStyle(LinearGradient(colors: [chip.color.opacity(0.45), chip.color.opacity(0.18)],
                                               startPoint: .leading, endPoint: .trailing))
        )
        .overlay(alignment: .leading) { Rectangle().fill(chip.color).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: Self.chipRadius))
        .overlay {
            if chip.outlined {
                RoundedRectangle(cornerRadius: Self.chipRadius).strokeBorder(chip.color.opacity(0.5), lineWidth: 1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A project's own colour; one from a fixed palette, by id, when it has none.
    static func color(for project: Project?, id: UUID) -> Color {
        if let project, project.colorHex != nil { return project.accentColor }
        let palette: [Color] = [
            Theme.highlight, Color(hex: 0x3FB6A8), Color(hex: 0xD9A441), Color(hex: 0xC2577A),
            Color(hex: 0x4F7BD9), Color(hex: 0x8A63D2), Color(hex: 0x5AA25A),
        ]
        let seed = id.uuidString.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[seed % palette.count]
    }

    private func dayHelp(_ bucket: EconomicsCalendar.Bucket) -> String {
        var lines = [bucket.start.formatted(date: .complete, time: .omitted)]
        if bucket.human > 0 { lines.append(String(localized: "You \(EconomicsFormat.duration(bucket.human))")) }
        if bucket.agents > 0 { lines.append(String(localized: "Agents \(EconomicsFormat.duration(bucket.agents)) in \(bucket.sessions) sessions")) }
        if bucket.scope.workValue > 0 { lines.append(String(localized: "Work value \(model.moneyCompact(bucket.scope.workValue))")) }
        if bucket.scope.spent > 0 { lines.append(String(localized: "Spent \(model.moneyCompact(bucket.scope.spent))")) }
        return lines.joined(separator: "\n")
    }

    private func weekTotal(_ days: [EconomicsCalendar.Bucket]) -> some View {
        let work = days.reduce(0) { $0 + $1.scope.workTime }
        let value = days.reduce(Decimal(0)) { $0 + $1.scope.workValue }
        var limitValues: [AgentProvider: Double] = [:]
        for day in days { limitValues.merge(day.limits) { max($0, $1) } }
        return VStack(alignment: .trailing, spacing: 3) {
            Text(work > 0 ? EconomicsFormat.duration(work) : "—")
                .font(Theme.mono(.body, .bold))
                .foregroundStyle(work > 0 ? Theme.text : Theme.textFaint)
            if value > 0 {
                Text(model.moneyCompact(value))
                    .font(Theme.mono(.micro, .semibold))
                    .foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 0)
            if !limitValues.isEmpty { limits(limitValues) }
        }
        .monospacedDigit()
        .padding(8)
        .frame(width: Self.totalWidth, alignment: .trailing)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func limits(_ values: [AgentProvider: Double]) -> some View {
        HStack(spacing: 6) {
            ForEach(values.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { provider in
                HStack(spacing: 3) {
                    ProviderMark(provider: provider, size: 10)
                    Text(percent(values[provider] ?? 0))
                }
                .help(String(localized: "Of \(provider.displayName)'s weekly limit"))
            }
        }
        .font(Theme.mono(.micro))
        .foregroundStyle(Theme.textDim)
        .monospacedDigit()
    }

    // MARK: Year

    private func year(_ buckets: [EconomicsCalendar.Bucket]) -> some View {
        let top = buckets.map { $0.scope.workTime }.max() ?? 0
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(buckets) { bucket in
                let isNow = Calendar.current.isDate(bucket.start, equalTo: .now, toGranularity: .month)
                let projects = bucket.projects.sorted { $0.value.workTime > $1.value.workTime }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(bucket.start.formatted(.dateTime.month(.wide)).uppercased())
                            .font(Theme.mono(.micro, .bold))
                            .foregroundStyle(isNow ? Theme.highlight : (bucket.start > .now ? Theme.textFaint : Theme.textDim))
                        Spacer()
                        if bucket.scope.workTime > 0 {
                            Text(EconomicsFormat.duration(bucket.scope.workTime))
                                .font(Theme.mono(.micro, .semibold))
                                .foregroundStyle(Theme.textDim)
                        }
                    }
                    Text(bucket.scope.workValue > 0 ? model.moneyCompact(bucket.scope.workValue) : "—")
                        .font(Theme.mono(.large, .bold))
                        .foregroundStyle(bucket.scope.workValue > 0 ? Theme.text : Theme.textFaint)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    // One bar per month, split by project colour.
                    GeometryReader { proxy in
                        HStack(spacing: 1) {
                            ForEach(projects, id: \.key) { id, scope in
                                Rectangle()
                                    .fill(Self.color(for: projectStore.projects.first { $0.id == id }, id: id))
                                    .frame(width: max(2, proxy.size.width * (top > 0 ? scope.workTime / top : 0)))
                            }
                        }
                    }
                    .frame(height: 6)
                    .background(Theme.panelActive, in: Capsule())
                    .clipShape(Capsule())
                    HStack {
                        if bucket.received > 0 {
                            Text("+\(model.moneyCompact(bucket.received))")
                                .foregroundStyle(Theme.ok)
                        }
                        Spacer()
                        if !bucket.limits.isEmpty { limits(bucket.limits) }
                    }
                    .font(Theme.mono(.micro, .semibold))
                }
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
                .background(Theme.bg.opacity(0.35), in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.panel)
                        .strokeBorder(isNow ? Theme.highlight.opacity(0.7) : Theme.border, lineWidth: 1)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Totals

    private func totals(_ buckets: [EconomicsCalendar.Bucket]) -> some View {
        let work = buckets.reduce(0) { $0 + $1.scope.workTime }
        let agents = buckets.reduce(0) { $0 + $1.agents }
        let value = buckets.reduce(Decimal(0)) { $0 + $1.scope.workValue }
        let spent = buckets.reduce(Decimal(0)) { $0 + $1.scope.spent }
        let received = buckets.reduce(Decimal(0)) { $0 + $1.received }
        return HStack(spacing: 22) {
            total(String(localized: "Work"), duration(work))
            total(String(localized: "Agents"), duration(agents))
            total(String(localized: "Work value"), money(value))
            total(String(localized: "Spent"), money(spent))
            total(String(localized: "Received"), money(received), tint: Theme.ok)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func total(_ title: String, _ value: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title.uppercased())
                .font(Theme.mono(.micro, .semibold))
                .foregroundStyle(Theme.textFaint)
            Text(value)
                .font(Theme.mono(.body, .semibold))
                .foregroundStyle(value == "—" ? Theme.textFaint : (tint ?? Theme.text))
                .monospacedDigit()
        }
    }

    private func duration(_ value: TimeInterval) -> String { value > 0 ? EconomicsFormat.duration(value) : "—" }
    private func money(_ value: Decimal) -> String { value > 0 ? model.moneyCompact(value) : "—" }
    private func percent(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0))) + "%" }
}
