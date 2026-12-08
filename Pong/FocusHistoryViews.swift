import SwiftUI

private let historyChartHeight: CGFloat = 52

extension WorkCategory {
    var color: Color { Color(red: red, green: green, blue: blue) }

    var ink: Color {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance >= 0.179 ? .black : .white
    }
}

private extension FocusColor {
    var color: Color { Color(red: red, green: green, blue: blue) }
}

struct FocusCycleDot: View {
    let segments: [FocusPhase.Segment]
    let categories: [WorkCategory]
    var current = false
    var compact = false

    var body: some View {
        Circle()
            .fill(segments.isEmpty ? AnyShapeStyle(Color.primary.opacity(0.15)) : AnyShapeStyle(gradient))
            .frame(width: compact ? 6 : 9, height: compact ? 6 : 9)
            .frame(width: compact ? 8 : 18, height: compact ? 8 : 18)
            .overlay {
                if current {
                    Circle().strokeBorder(.primary.opacity(0.58))
                        .frame(width: compact ? 8 : 15, height: compact ? 8 : 15)
                }
            }
            .contentShape(Rectangle())
    }

    private var gradient: LinearGradient {
        segmentGradient(segments, categories: categories, start: .leading, end: .trailing)
    }
}

private func segmentGradient(_ segments: [FocusPhase.Segment], categories: [WorkCategory],
                             start: UnitPoint, end: UnitPoint) -> LinearGradient {
    let total = Double(max(1, segments.reduce(0) { $0 + $1.seconds }))
    var offset = 0.0
    let stops = segments.enumerated().flatMap { index, segment -> [Gradient.Stop] in
        let start = offset
        let share = Double(segment.seconds) / total
        offset += share
        let blend = min(0.075, share * 0.28)
        let color = segment.historicalColor?.color
            ?? categories.first { $0.id == segment.categoryID }?.color ?? WorkCategory.work.color
        return [
            .init(color: color, location: index == 0 ? 0 : start + blend),
            .init(color: color, location: index == segments.count - 1 ? 1 : offset - blend),
        ]
    }
    return LinearGradient(stops: stops, startPoint: start, endPoint: end)
}

struct FocusPhaseButton: View {
    @ObservedObject var history: FocusHistory
    let phase: FocusPhase
    var barHeight: CGFloat? = nil
    @State private var editing = false

    private var detail: String {
        (phase.flowReference == nil ? "" : "flow · \(TimeFormat.duration(seconds: phase.seconds)) · ") + phase.segments.map { segment in
            "\(history.category(segment.categoryID).name) · \(TimeFormat.duration(seconds: segment.seconds))"
        }.joined(separator: ", ")
    }

    var body: some View {
        Button { editing = true } label: {
            if let barHeight {
                RoundedRectangle(cornerRadius: 3)
                    .fill(segmentGradient(phase.segments, categories: history.allCategories, start: .bottom, end: .top))
                    .frame(width: 13, height: max(1, barHeight))
                    .overlay { if phase.flowReference != nil { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary, lineWidth: 1.5) } }
                    .frame(width: 21, height: historyChartHeight, alignment: .bottom)
                    .contentShape(Rectangle())
            } else {
                FocusCycleDot(segments: phase.segments, categories: history.allCategories)
            }
        }
        .buttonStyle(.plain)
        .help(detail)
        .accessibilityLabel(Text(verbatim: detail))
        .popover(isPresented: $editing, arrowEdge: .bottom) {
            FocusPhaseEditor(history: history, phaseID: phase.id) { editing = false }
        }
    }
}

struct FocusPhaseEditor: View {
    @ObservedObject var history: FocusHistory
    let phaseID: UUID
    let close: () -> Void

    var body: some View {
        if let phase = history.phase(phaseID) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    if phase.flowReference != nil { Text("∞ flow") }
                    Text(phase.startedAt.formatted(date: .omitted, time: .shortened).lowercased())
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text(TimeFormat.duration(seconds: phase.seconds)).foregroundStyle(.secondary)
                }
                Divider()
                ForEach(Array(phase.segments.enumerated()), id: \.offset) { index, segment in
                    let option = history.category(segment.categoryID)
                    HStack(spacing: 7) {
                        Circle().fill(segment.historicalColor?.color ?? option.color).frame(width: 7, height: 7)
                        categoryMenu(option.name, segment: index)
                        Spacer()
                        Text(TimeFormat.duration(seconds: segment.seconds))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Divider()
                categoryMenu("change all segments", segment: nil)
                Button(role: .destructive) {
                    history.delete(phaseID)
                    close()
                } label: {
                    Label {
                        Text(verbatim: "delete pomodoro")
                    } icon: {
                        Image(systemName: "trash")
                    }
                    .foregroundStyle(Color.red)
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .frame(width: 242)
        }
    }

    private func categoryMenu(_ title: String, segment: Int?) -> some View {
        Menu {
            ForEach(history.categories) { category in
                Button {
                    history.recolor(phaseID, segment: segment, categoryID: category.id)
                } label: {
                    Text(category.name)
                }
            }
        } label: {
            Text(title)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

struct FocusHistoryList: View {
    @ObservedObject var history: FocusHistory
    var showsTitle = true

    var body: some View {
        let calendar = Calendar.current
        let rows = history.runs.flatMap { run in
            Dictionary(grouping: run.phases) { calendar.startOfDay(for: $0.startedAt) }.values.compactMap { phases -> FocusRun? in
                guard let first = phases.first else { return nil }
                return FocusRun(id: run.id, startedAt: first.startedAt, phases: phases)
            }
        }
        let grouped = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.startedAt) }
        let phases = history.runs.flatMap(\.phases)
        let maximum = max(1, phases.filter { $0.flowReference == nil }.map(\.seconds).max()
                          ?? phases.compactMap(\.flowReference).max() ?? 1)
        VStack(alignment: .leading, spacing: 16) {
            if showsTitle {
                Text(verbatim: "history").font(.system(size: 24, weight: .semibold, design: .rounded))
            }
            if grouped.isEmpty {
                Text(verbatim: "no completed pomodoros yet").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(grouped.keys.sorted(by: >), id: \.self) { day in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(title(for: day, calendar: calendar))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                ForEach((grouped[day] ?? []).sorted { $0.startedAt > $1.startedAt }) { run in
                                    runRow(run, maximum: maximum)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func runRow(_ run: FocusRun, maximum: Int) -> some View {
        HStack {
            Text(run.startedAt.formatted(date: .omitted, time: .shortened).lowercased())
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
            Spacer(minLength: 12)
            ScrollView(.horizontal) {
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(run.phases) { phase in
                        FocusPhaseButton(history: history, phase: phase,
                                         barHeight: historyChartHeight * CGFloat(min(phase.seconds, maximum)) / CGFloat(maximum))
                    }
                }
                .background(alignment: .bottom) {
                    Rectangle().fill(.primary.opacity(0.12)).frame(height: 1)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .defaultScrollAnchor(.trailing)
            .scrollIndicators(.hidden)
            .frame(height: historyChartHeight)
        }
        .padding(.horizontal, 12)
        .frame(height: 68)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    private func title(for day: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(day) { return "today" }
        if calendar.isDateInYesterday(day) { return "yesterday" }
        return day.formatted(.dateTime.month(.abbreviated).day().year().locale(Locale(identifier: "en")))
            .lowercased()
    }
}

struct WorkCategoryEditor: View {
    private enum Field: Hashable { case name, hex }

    private static let neutral = "969CA6"
    private static let swatches: [(name: String, hex: String)] = [
        ("slate", neutral), ("rose", "E36373"), ("apricot", "F0A65E"),
        ("sage", "87B880"), ("teal", "5EBAB8"), ("blue", "7AA3EB"), ("lavender", "AB8CE0"),
    ]

    @ObservedObject var history: FocusHistory
    let select: (String) -> Void
    let archive: (String) -> Void
    let didEdit: () -> Void
    @State private var name = ""
    @State private var hex = Self.neutral
    @State private var editingID: String?
    @FocusState private var focusedField: Field?

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var archived: WorkCategory? { editingID == nil ? history.archivedCategory(named: trimmed) : nil }
    private var nameTaken: Bool {
        guard let editingID else { return false }
        return !history.canRenameCategory(editingID, to: trimmed)
    }
    private var saveTitle: String {
        if editingID != nil { return "save" }
        return archived == nil ? "add" : "restore"
    }
    private var normalizedHex: String {
        let value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value.hasPrefix("#") ? String(value.dropFirst()) : value).uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(history.categories) { category in
                        HStack(spacing: 8) {
                            Circle().fill(category.color).frame(width: 8, height: 8)
                            Text(category.name).lineLimit(1)
                            if category.id == WorkCategory.work.id {
                                Text(verbatim: "default")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .help(Text(verbatim: "built-in category"))
                            }
                            Spacer()
                            if category.id == history.selection {
                                Image(systemName: "checkmark").foregroundStyle(.secondary)
                            }
                            if category.id != WorkCategory.work.id {
                                Button { edit(category) } label: {
                                    Image(systemName: "pencil")
                                        .foregroundStyle(editingID == category.id ? Color.accentColor : Color.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(Text(verbatim: "edit category"))
                                .accessibilityLabel(Text(verbatim: "edit \(category.name)"))
                                Button {
                                    if editingID == category.id { resetDraft() }
                                    archive(category.id)
                                } label: {
                                    Image(systemName: "archivebox").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(Text(verbatim: "archive category"))
                            }
                        }
                        .frame(height: 16)
                    }
                }
            }
            .frame(height: CGFloat(min(3, history.categories.count) * 20 - 4))
            Divider()
            TextField(text: $name, prompt: Text(verbatim: "category name")) {
                Text(verbatim: "category name")
            }
            .labelsHidden()
            .focused($focusedField, equals: .name)
            .textFieldStyle(.plain)
            .modifier(CategoryFieldAppearance(focused: focusedField == .name))
            .onSubmit(save)
            .onChange(of: archived?.id) { previous, _ in
                guard editingID == nil else { return }
                if let archived { hex = Self.hex(for: archived) }
                else if previous != nil { hex = Self.neutral }
            }
            HStack(spacing: 8) {
                ForEach(Self.swatches.indices, id: \.self) { index in
                    let swatch = Self.swatches[index]
                    Button { hex = swatch.hex } label: {
                        Circle()
                            .fill(Self.color(for: swatch.hex))
                            .frame(width: 17, height: 17)
                            .frame(width: 22, height: 22)
                            .overlay {
                                if normalizedHex == swatch.hex { Circle().strokeBorder(Color.primary.opacity(0.72)) }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(Text(verbatim: swatch.name))
                    .accessibilityLabel(Text(verbatim: swatch.name))
                }
            }
            HStack {
                RoundedRectangle(cornerRadius: Metrics.trayCorner)
                    .fill(Self.color(for: normalizedHex))
                    .frame(width: 21, height: 18)
                    .accessibilityHidden(true)
                TextField(text: $hex, prompt: Text(verbatim: "rrggbb")) { Text(verbatim: "custom color hex") }
                    .labelsHidden()
                    .focused($focusedField, equals: .hex)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .modifier(CategoryFieldAppearance(focused: focusedField == .hex))
                    .frame(width: 92)
                    .onSubmit(save)
                Spacer()
                if editingID != nil {
                    Button("cancel", action: resetDraft)
                }
                Button(action: save) { Text(verbatim: saveTitle) }
                    .disabled(trimmed.isEmpty || nameTaken || Self.rgb(normalizedHex) == nil)
            }
            if nameTaken {
                Text(verbatim: "this category name is already in use.")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 11))
            } else if archived != nil {
                Text(verbatim: "previous color suggested. you can change it.")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 11))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save() {
        guard !trimmed.isEmpty, var rgb = Self.rgb(normalizedHex) else { return }
        if let editingID {
            let original = history.category(editingID)
            if normalizedHex == Self.hex(for: original) {
                rgb = (original.red, original.green, original.blue)
            }
        }
        let category = WorkCategory(id: editingID ?? UUID().uuidString, name: trimmed,
                                    red: rgb.red, green: rgb.green, blue: rgb.blue)
        if editingID != nil {
            guard history.editCategory(category) else { return }
            didEdit()
        } else {
            select(history.add(category).id)
        }
        resetDraft()
    }

    private func edit(_ category: WorkCategory) {
        editingID = category.id
        name = category.name
        hex = Self.hex(for: category)
    }

    private func resetDraft() {
        name = ""
        hex = Self.neutral
        editingID = nil
    }

    private static func rgb(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit), let value = Int(hex, radix: 16) else { return nil }
        return (Double((value >> 16) & 255) / 255,
                Double((value >> 8) & 255) / 255,
                Double(value & 255) / 255)
    }

    private static func color(for hex: String) -> Color {
        guard let rgb = rgb(hex) else { return Color.primary.opacity(0.1) }
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    private static func hex(for category: WorkCategory) -> String {
        let values = [category.red, category.green, category.blue].map { Int(($0 * 255).rounded()) }
        return String(format: "%02X%02X%02X", values[0], values[1], values[2])
    }
}

private struct CategoryFieldAppearance: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 7)
            .frame(height: 23)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
            .pongFocusOutline(focused)
            .focusEffectDisabled()
    }
}

struct WorkCategoryMenu: View {
    @ObservedObject var history: FocusHistory
    let select: (String) -> Void
    let manage: () -> Void

    var body: some View {
        let current = history.category(history.selection)
        Menu {
            ForEach(history.categories) { category in
                Button { select(category.id) } label: {
                    if current.id == category.id {
                        Label { Text(category.name) } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(category.name)
                    }
                }
            }
            Divider()
            Button(action: manage) { Text(verbatim: "categories…") }
        } label: {
            Text(current.name).lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .font(.system(size: 11, weight: .medium, design: .rounded))
        .frame(maxWidth: 92)
        .fixedSize()
        .padding(.leading, 15)
        .padding(.trailing, 5)
        .padding(.vertical, 2)
        .background(current.color.opacity(0.13),
                    in: RoundedRectangle(cornerRadius: Metrics.trayCorner, style: .continuous))
        .overlay(alignment: .leading) {
            Circle().fill(current.color).frame(width: 6, height: 6)
                .padding(.leading, 6)
                .allowsHitTesting(false)
        }
    }
}

struct FocusPage<Content: View>: View {
    let title: String
    let back: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Button(action: back) {
                    Label("back", systemImage: "chevron.left")
                }
                Spacer()
                Text(verbatim: title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
            }
            .buttonStyle(PongButtonStyle())

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(Metrics.popupPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
