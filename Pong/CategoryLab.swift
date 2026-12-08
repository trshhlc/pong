#if DEBUG
import AppKit
import SwiftUI

struct CategoryLab: View {
    @StateObject private var history: FocusHistory
    @State private var isBreak = false
    @State private var selectingCategory = false
    @State private var addingCategory = false
    @State private var newName = ""
    @State private var newColor = Color.mint
    @State private var clock: WorkClock
    @State private var editingRemaining = false
    @State private var remainingInput = ""

    init() {
        let history = FocusHistory(demo: true)
        _history = StateObject(wrappedValue: history)
        _clock = State(initialValue: WorkClock(now: .now, categoryID: history.selection, elapsed: 50))
    }

    private var category: WorkCategory { history.category(history.selection) }
    private var archivedCategory: WorkCategory? { history.archivedCategory(named: newName) }
    private var accent: Color { isBreak ? Color.primary.opacity(0.54) : category.color }
    private var completedPhases: [FocusPhase] {
        let phases = history.activePhases
        return phases.count == 4 && !isBreak ? [] : phases
    }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            timer
                .frame(width: 320)
            Divider()
                .frame(height: 348)
            historyView
                .frame(width: 275)
        }
        .padding(24)
        .fontDesign(.rounded)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var timer: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = clock.remaining(at: context.date)
            timerContent(remaining: remaining)
                .onChange(of: remaining) { _, seconds in
                    if seconds == 0, !isBreak { finishPhase(at: clock.deadline) }
                }
        }
    }

    private func timerContent(remaining: Int) -> some View {
        let time = isBreak ? "3:18" : TimeFormat.clock(remaining)
        return VStack(alignment: .leading, spacing: 17) {
            Picker(selection: $isBreak) {
                Text(verbatim: "Работа").tag(false)
                Text(verbatim: "Перерыв").tag(true)
            } label: {
                Text(verbatim: "Фаза")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 12) {
                ruler(remaining: isBreak ? 198 : remaining)

                HStack {
                    Text(verbatim: isBreak ? "перерыв" : "работа")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !isBreak { categoryButton }
                }
                .font(.system(size: 13, weight: .medium))

                Spacer(minLength: 0)

                HStack(alignment: .lastTextBaseline) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 1) {
                            ForEach(0..<4) { index in
                                if index < completedPhases.count {
                                    FocusPhaseButton(history: history, phase: completedPhases[index])
                                } else if index == completedPhases.count, !isBreak {
                                    FocusCycleDot(segments: clock.phase(at: .now).segments, categories: history.allCategories,
                                                current: true)
                                } else {
                                    FocusCycleDot(segments: [], categories: history.categories)
                                }
                            }
                        }
                        Text(verbatim: isBreak ? "перерыв" : "до \(clock.deadline.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        if isBreak {
                            Text(verbatim: "отдых").font(.system(size: 14, weight: .medium))
                        } else {
                            Button { finishPhase(at: .now) } label: {
                                Text(verbatim: "завершить").font(.system(size: 14, weight: .medium))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer()
                    if isBreak {
                        timeReadout(time)
                    } else {
                        Button {
                            remainingInput = time
                            editingRemaining = true
                        } label: {
                            timeReadout(time)
                        }
                        .buttonStyle(.plain)
                        .help(Text(verbatim: "Изменить оставшееся время"))
                        .popover(isPresented: $editingRemaining, arrowEdge: .bottom) { remainingEditor }
                    }
                }
            }
            .padding(16)
            .frame(height: 216)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(.primary.opacity(0.08))
                    .allowsHitTesting(false)
            }

            HStack(spacing: 18) {
                miniPreview("В строке меню") {
                    Text(verbatim: time)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isBreak ? Color.primary : Theme.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 18)
                        .background(isBreak ? Color.primary.opacity(0.09) : accent,
                                    in: RoundedRectangle(cornerRadius: Metrics.trayCorner, style: .continuous))
                }
                miniPreview("Финальный отсчёт") {
                    Text(verbatim: "0:03")
                        .font(.system(size: 25, weight: .light))
                        .foregroundStyle(isBreak ? Color.primary : accent)
                        .frame(width: 78, height: 42)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .animation(Motion.snappy, value: isBreak)
        .animation(Motion.snappy, value: history.selection)
        .onChange(of: isBreak) { _, resting in clock.setPaused(resting, at: .now) }
    }

    private func timeReadout(_ time: String) -> some View {
        Text(time)
            .font(.system(size: 54, weight: .light))
            .monospacedDigit()
    }

    private var remainingEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "Осталось").font(.subheadline.weight(.semibold))
            TextField(text: $remainingInput, prompt: Text(verbatim: "М:СС")) {
                Text(verbatim: "Осталось")
            }
            .labelsHidden()
            .onSubmit(applyRemaining)
            Button(action: applyRemaining) { Text(verbatim: "Применить") }
                .disabled(parsedRemaining == nil)
            Divider()
            Button {
                let now = Date()
                clock = WorkClock(now: now, categoryID: history.selection, elapsed: 50)
                clock.setRemaining(10, at: now)
                editingRemaining = false
            } label: {
                Text(verbatim: "Пример: 24:10 → 0:10")
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 205)
    }

    private var parsedRemaining: Int? {
        let fields = remainingInput.split(separator: ":", omittingEmptySubsequences: false)
        let values = fields.compactMap { Int($0) }
        guard (1...3).contains(fields.count), values.count == fields.count,
              values.allSatisfy({ (0...7_200).contains($0) }),
              values.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        let seconds = values.reduce(0) { $0 * 60 + $1 }
        return (1...7_200).contains(seconds) ? seconds : nil
    }

    private func applyRemaining() {
        guard let parsedRemaining else { return }
        clock.setRemaining(parsedRemaining, at: .now)
        editingRemaining = false
    }

    private var categoryButton: some View {
        Button {
            addingCategory = false
            selectingCategory.toggle()
        } label: {
            HStack(spacing: 6) {
                Circle().fill(category.color).frame(width: 7, height: 7)
                Text(category.name).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(category.color.opacity(0.13),
                        in: RoundedRectangle(cornerRadius: Metrics.trayCorner, style: .continuous))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $selectingCategory) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(history.categories) { option in
                    HStack {
                        categoryChoices([option]) { selected in
                            choose(selected)
                            selectingCategory = false
                        }
                        if option.id != WorkCategory.work.id {
                            Button { archive(option.id) } label: {
                                Image(systemName: "archivebox").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(Text(verbatim: "Архивировать категорию"))
                        }
                    }
                }

                Divider()

                if addingCategory {
                    TextField(text: $newName, prompt: Text(verbatim: "Название категории")) {
                        Text(verbatim: "Название категории")
                    }
                    .labelsHidden()
                    .onChange(of: archivedCategory?.id) { _, _ in
                        if let archivedCategory { newColor = archivedCategory.color }
                    }
                    ColorPicker(selection: $newColor, supportsOpacity: false) {
                        Text(verbatim: "Цвет")
                    }
                    Button(action: addCategory) {
                        Text(verbatim: archivedCategory == nil ? "Добавить" : "Восстановить")
                    }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button { addingCategory = true } label: {
                        Label {
                            Text(verbatim: "Новая категория")
                        } icon: {
                            Image(systemName: "plus")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
            .frame(width: 205)
        }
    }

    private func addCategory() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let rgb = NSColor(newColor).usingColorSpace(.sRGB) else { return }
        let option = WorkCategory(id: UUID().uuidString, name: name,
                                 red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
        choose(history.add(option))
        newName = ""
        selectingCategory = false
    }

    private func choose(_ option: WorkCategory) {
        guard history.selection != option.id else { return }
        clock.select(option.id, at: .now)
        history.select(option.id)
    }

    private func archive(_ id: String) {
        history.archiveCategory(id)
        clock.select(history.selection, at: .now)
    }

    private func finishPhase(at end: Date) {
        let phase = clock.phase(at: end)
        if phase.seconds > 0 { history.append(phase) }
        let now = Date()
        clock = WorkClock(now: now, categoryID: history.selection)
        clock.setPaused(true, at: now)
        isBreak = true
    }

    private func ruler(remaining: Int) -> some View {
        Canvas { context, size in
            let fine = remaining < 60
            let center = CGFloat(remaining) / (fine ? 1 : 60)
            let spacing: CGFloat = fine ? 6 : 9
            let radius = size.width / 2 / spacing
            let first = max(0, Int((center - radius).rounded(.down)))
            let last = Int((center + radius).rounded(.up))
            for tick in first...last {
                let x = size.width / 2 + (CGFloat(tick) - center) * spacing
                let major = tick % 5 == 0
                let rect = CGRect(x: x, y: 2, width: major ? 2 : 1, height: major ? 16 : 8)
                context.fill(Path(roundedRect: rect, cornerRadius: 0.5),
                             with: .color(.primary.opacity(major ? 0.58 : 0.27)))
                if major {
                    context.draw(Text(String(tick)).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.secondary), at: CGPoint(x: x, y: 31))
                }
            }
        }
        .frame(height: 39)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16),
                                   .init(color: .black, location: 0.84), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .overlay(alignment: .top) {
            Capsule().fill(accent).frame(width: 4, height: 24)
        }
    }

    private func miniPreview<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            content().frame(height: 42, alignment: .leading)
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    private var historyView: some View {
        FocusHistoryList(history: history)
            .frame(height: 348, alignment: .topLeading)
    }
}

private func categoryChoices(_ categories: [WorkCategory], select: @escaping (WorkCategory) -> Void) -> some View {
    ForEach(categories) { category in
        Button { select(category) } label: {
            HStack(spacing: 8) {
                Circle().fill(category.color).frame(width: 8, height: 8)
                Text(category.name)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#endif
