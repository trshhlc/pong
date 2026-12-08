import Combine
import Foundation

struct WorkCategory: Identifiable, Codable {
    let id: String
    let name: String
    let red: Double
    let green: Double
    let blue: Double

    static let work = Self(id: "work", name: "work", red: 1, green: 40.0 / 255, blue: 45.0 / 255)
    static let study = Self(id: "study", name: "Учёба", red: 0.48, green: 0.66, blue: 0.98)
    static let projects = Self(id: "projects", name: "Пет-проекты", red: 1, green: 0.68, blue: 0.35)
    static let defaults = [work, study, projects]
}

struct FocusColor: Codable, Equatable {
    let red: Double
    let green: Double
    let blue: Double

    init(_ category: WorkCategory) {
        red = category.red
        green = category.green
        blue = category.blue
    }
}

struct FocusPhase: Identifiable, Codable {
    struct Segment: Codable {
        var categoryID: String
        var seconds: Int
        var historicalColor: FocusColor? = nil
    }

    var id = UUID()
    let startedAt: Date
    var segments: [Segment]
    var cycle: Int? = nil
    var flowReference: Int? = nil
    var seconds: Int { segments.reduce(0) { $0 + $1.seconds } }
}

struct FocusRun: Identifiable, Codable {
    var id = UUID()
    let startedAt: Date
    var phases: [FocusPhase]
}

/// Отработанное время отделено от оставшегося времени на экране.
struct WorkClock {
    private struct Piece {
        let categoryID: String
        let duration: TimeInterval
        let color: FocusColor?
    }

    let startedAt: Date
    private(set) var deadline: Date
    private var categoryID: String
    private var color: FocusColor?
    private var segmentStartedAt: Date
    private var pausedAt: Date?
    private var earlier: [Piece] = []

    init(now: Date, categoryID: String, elapsed: Int = 0, color: FocusColor? = nil) {
        startedAt = now.addingTimeInterval(-Double(elapsed))
        deadline = startedAt.addingTimeInterval(25 * 60)
        segmentStartedAt = startedAt
        self.categoryID = categoryID
        self.color = color
    }

    mutating func setDeadline(_ date: Date) { deadline = date }

    func remaining(at now: Date) -> Int {
        max(0, Int(deadline.timeIntervalSince(pausedAt ?? now).rounded(.up)))
    }

    mutating func setRemaining(_ seconds: Int, at now: Date) {
        deadline = (pausedAt ?? now).addingTimeInterval(Double(seconds))
    }

    mutating func select(_ id: String, at now: Date, color: FocusColor? = nil) {
        guard id != categoryID || color != self.color else { return }
        let end = min(pausedAt ?? now, deadline)
        let elapsed = end.timeIntervalSince(segmentStartedAt)
        if elapsed > 0 { earlier.append(.init(categoryID: categoryID, duration: elapsed, color: self.color)) }
        segmentStartedAt = end
        categoryID = id
        self.color = color
    }

    mutating func setPaused(_ paused: Bool, at now: Date) {
        if paused {
            if pausedAt == nil { pausedAt = now }
        } else if let pausedAt {
            let pause = now.timeIntervalSince(pausedAt)
            deadline = deadline.addingTimeInterval(pause)
            segmentStartedAt = segmentStartedAt.addingTimeInterval(pause)
            self.pausedAt = nil
        }
    }

    func phase(at now: Date) -> FocusPhase {
        let end = min(pausedAt ?? now, deadline)
        let current = Piece(categoryID: categoryID, duration: max(0, end.timeIntervalSince(segmentStartedAt)), color: color)
        var accumulated: TimeInterval = 0
        var wholeSeconds = 0
        var segments: [FocusPhase.Segment] = []
        for piece in earlier + [current] {
            accumulated += piece.duration
            let next = Int(accumulated.rounded(.down))
            let seconds = next - wholeSeconds
            wholeSeconds = next
            guard seconds > 0 else { continue }
            if segments.last?.categoryID == piece.categoryID, segments.last?.historicalColor == piece.color {
                segments[segments.count - 1].seconds += seconds
            } else {
                segments.append(.init(categoryID: piece.categoryID, seconds: seconds, historicalColor: piece.color))
            }
        }
        return FocusPhase(startedAt: startedAt, segments: segments)
    }
}

@MainActor
final class FocusHistory: ObservableObject {
    private struct Archive: Codable {
        var categories = [WorkCategory.work]
        var archivedIDs: Set<String>? = nil
        var selection = WorkCategory.work.id
        var runs: [FocusRun]
        var activeRunID: UUID?
    }

    private let storageKey: String
    private let defaults: UserDefaults
    @Published private var archive: Archive {
        didSet {
            if let data = try? JSONEncoder().encode(archive) {
                defaults.set(data, forKey: storageKey)
            }
        }
    }

    init(defaults: UserDefaults = .standard, demo: Bool = false) {
        self.defaults = defaults
        storageKey = demo ? "categoryLab.history.v1" : "focus.history.v1"
        if let data = defaults.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode(Archive.self, from: data) {
            archive = saved
        } else {
            let initial = demo ? Self.samples() : Archive(runs: [])
            archive = initial
            if let data = try? JSONEncoder().encode(initial) { defaults.set(data, forKey: storageKey) }
        }
    }

    var allCategories: [WorkCategory] {
        archive.categories.map { $0.id == WorkCategory.work.id ? .work : $0 }
    }
    var categories: [WorkCategory] { allCategories.filter { !isArchived($0.id) } }
    var selection: String { archive.selection }
    var selectedCategory: WorkCategory { category(selection) }
    var runs: [FocusRun] { archive.runs }
    var activePhases: [FocusPhase] { runs.first { $0.id == archive.activeRunID }?.phases ?? [] }

    func category(_ id: String) -> WorkCategory {
        allCategories.first { $0.id == id } ?? .work
    }

    func isArchived(_ id: String) -> Bool { archive.archivedIDs?.contains(id) == true }

    func archivedCategory(named name: String) -> WorkCategory? {
        allCategories.first { isArchived($0.id) && sameName($0.name, name) }
    }

    func select(_ id: String) {
        if id != archive.selection, categories.contains(where: { $0.id == id }) {
            archive.selection = id
        }
    }

    @discardableResult
    func add(_ category: WorkCategory) -> WorkCategory {
        guard let index = allCategories.firstIndex(where: {
            sameName($0.name, category.name) || ($0.id == WorkCategory.work.id && sameName("Работа", category.name))
        }) else {
            archive.categories.append(category)
            return category
        }
        let existing = allCategories[index]
        guard isArchived(existing.id) else { return existing }
        let restored = WorkCategory(id: existing.id, name: category.name, red: category.red,
                                    green: category.green, blue: category.blue)
        var next = archive
        preserveColor(of: existing, in: &next)
        next.categories[index] = restored
        next.archivedIDs?.remove(existing.id)
        archive = next
        return restored
    }

    func canRenameCategory(_ id: String, to name: String) -> Bool {
        !sameName(name, "Работа") && !allCategories.contains { $0.id != id && sameName($0.name, name) }
    }

    @discardableResult
    func editCategory(_ category: WorkCategory) -> Bool {
        guard category.id != WorkCategory.work.id, !isArchived(category.id),
              let index = archive.categories.firstIndex(where: { $0.id == category.id }),
              !category.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              canRenameCategory(category.id, to: category.name) else { return false }
        var next = archive
        preserveColor(of: archive.categories[index], in: &next)
        next.categories[index] = category
        archive = next
        return true
    }

    private func preserveColor(of category: WorkCategory, in next: inout Archive) {
        for run in next.runs.indices {
            for phase in next.runs[run].phases.indices {
                for segment in next.runs[run].phases[phase].segments.indices
                where next.runs[run].phases[phase].segments[segment].categoryID == category.id
                    && next.runs[run].phases[phase].segments[segment].historicalColor == nil {
                    next.runs[run].phases[phase].segments[segment].historicalColor = FocusColor(category)
                }
            }
        }
    }

    func archiveCategory(_ id: String) {
        guard id != WorkCategory.work.id, categories.contains(where: { $0.id == id }) else { return }
        var next = archive
        next.archivedIDs = (next.archivedIDs ?? []).union([id])
        if next.selection == id { next.selection = WorkCategory.work.id }
        archive = next
    }

    private func sameName(_ left: String, _ right: String) -> Bool {
        let spaces = CharacterSet.whitespacesAndNewlines
        return left.trimmingCharacters(in: spaces).caseInsensitiveCompare(right.trimmingCharacters(in: spaces)) == .orderedSame
    }

    func append(_ phase: FocusPhase) {
        let phase = storingColors(phase)
        var next = archive
        if let index = next.runs.firstIndex(where: { $0.id == next.activeRunID }),
           next.runs[index].phases.count < 4,
           Calendar.current.isDate(next.runs[index].startedAt, inSameDayAs: phase.startedAt) {
            next.runs[index].phases.append(phase)
        } else {
            let run = FocusRun(startedAt: phase.startedAt, phases: [phase])
            next.activeRunID = run.id
            next.runs.insert(run, at: 0)
        }
        archive = next
    }

    func append(_ phase: FocusPhase, to runID: UUID, startedAt: Date) {
        let phase = storingColors(phase)
        if let index = runs.firstIndex(where: { $0.id == runID }) {
            archive.runs[index].phases.append(phase)
        } else {
            archive.runs.insert(FocusRun(id: runID, startedAt: startedAt, phases: [phase]), at: 0)
        }
    }

    private func storingColors(_ phase: FocusPhase) -> FocusPhase {
        var phase = phase
        for index in phase.segments.indices where phase.segments[index].historicalColor == nil {
            phase.segments[index].historicalColor = FocusColor(category(phase.segments[index].categoryID))
        }
        return phase
    }

    func extend(_ id: UUID, with addition: FocusPhase) {
        guard let (run, index) = location(of: id) else { return }
        var phase = archive.runs[run].phases[index]
        for segment in addition.segments {
            if let last = phase.segments.last, last.categoryID == segment.categoryID,
               last.historicalColor == segment.historicalColor {
                phase.segments[phase.segments.count - 1].seconds += segment.seconds
            } else {
                phase.segments.append(segment)
            }
        }
        if let reference = addition.flowReference { phase.flowReference = reference }
        archive.runs[run].phases[index] = phase
    }

    func phase(_ id: UUID) -> FocusPhase? {
        runs.lazy.flatMap(\.phases).first { $0.id == id }
    }

    func recolor(_ id: UUID, segment: Int?, categoryID: String) {
        guard let (runIndex, phaseIndex) = location(of: id) else { return }
        var phase = archive.runs[runIndex].phases[phaseIndex]
        if let segment {
            guard phase.segments.indices.contains(segment) else { return }
            phase.segments[segment].categoryID = categoryID
            phase.segments[segment].historicalColor = FocusColor(category(categoryID))
        } else {
            phase.segments = [.init(categoryID: categoryID, seconds: phase.seconds,
                                    historicalColor: FocusColor(category(categoryID)))]
        }
        archive.runs[runIndex].phases[phaseIndex] = phase
    }

    func delete(_ id: UUID) {
        guard let (runIndex, phaseIndex) = location(of: id) else { return }
        var next = archive
        next.runs[runIndex].phases.remove(at: phaseIndex)
        if next.runs[runIndex].phases.isEmpty {
            if next.activeRunID == next.runs[runIndex].id { next.activeRunID = nil }
            next.runs.remove(at: runIndex)
        }
        archive = next
    }

    private func location(of id: UUID) -> (Int, Int)? {
        for (index, run) in runs.enumerated() {
            if let phase = run.phases.firstIndex(where: { $0.id == id }) { return (index, phase) }
        }
        return nil
    }

    private static func samples() -> Archive {
        let calendar = Calendar.current
        let now = Date()
        let start = now.addingTimeInterval(-58 * 60)
        let previous = calendar.date(byAdding: .day, value: -1, to: start) ?? start
        let work = WorkCategory.work.id, study = WorkCategory.study.id, projects = WorkCategory.projects.id
        let currentRun = FocusRun(startedAt: start, phases: [
            FocusPhase(startedAt: start, segments: [.init(categoryID: study, seconds: 900),
                                                .init(categoryID: projects, seconds: 600)]),
            FocusPhase(startedAt: start.addingTimeInterval(30 * 60),
                     segments: [.init(categoryID: work, seconds: 480)]),
        ])
        let previousRun = FocusRun(startedAt: previous, phases: [
            FocusPhase(startedAt: previous, segments: [.init(categoryID: work, seconds: 1_500)]),
            FocusPhase(startedAt: previous.addingTimeInterval(30 * 60),
                     segments: [.init(categoryID: study, seconds: 420), .init(categoryID: work, seconds: 300)]),
        ])
        return Archive(categories: WorkCategory.defaults, runs: [currentRun, previousRun], activeRunID: currentRun.id)
    }
}
