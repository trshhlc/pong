//
//  TimerModel.swift
//  Pong
//
//  Таймер и помодоро. Хранит не «сколько секунд осталось», а момент окончания:
//  так время не сбивается, если Mac уснул или приложение было занято.
//

import Foundation

@MainActor
final class TimerModel: ObservableObject {
    enum Mode { case timer, pomodoro }
    enum Phase { case work, rest }
    enum State { case idle, running, paused }

    /// Что случилось: подача или фаза дошла до нуля. По нему играет звук и приходит уведомление
    enum Event {
        /// Ракетка ударила по мячу перед стартом. Только звук, без уведомления
        case serve
        case countdownBeat(Int)
        case timerFinished
        case workFinished(cycle: Int, of: Int?, restSeconds: Int)
        case restFinished(nextCycle: Int, of: Int?, workSeconds: Int)
        case pomodoroFinished(cycles: Int)
    }

    nonisolated static let durationRange = 1...7_200

    @Published private(set) var state: State = .idle {
        didSet { updateActivity() }
    }
    @Published private(set) var mode: Mode = .timer
    @Published private(set) var phase: Phase = .work
    /// Текущий цикл помодоро, с единицы
    @Published private(set) var cycle = 1
    /// Сколько секунд осталось в текущей фазе
    @Published private(set) var remaining = 0
    /// Идёт подача: мяч улетает с ракетки. Время уже идёт, но трей ещё показывает ракетку
    /// и раскроется в капсулу, когда подача закончится
    @Published private(set) var isServing = false {
        didSet { updateActivity() }
    }
    /// Растёт на каждой подаче. По нему мяч в трее улетает с ракетки
    @Published private(set) var serveCount = 0

    @Published private(set) var selectedDuration: Int {
        didSet { UserDefaults.standard.set(selectedDuration, forKey: Self.durationKey) }
    }

    let pomodoro = PomodoroSettings()
    let history: FocusHistory
    var onEvent: ((Event) -> Void)?
    @Published private(set) var isFlow = false {
        didSet { updateActivity() }
    }
    private(set) var cycleLimit: Int?
    private var restStarted: Date?
    private var restPaused: Date?
    private var savedPhaseID: UUID?
    private var workReference = 0
    /// +5 минут есть в любой фазе помодоро, кроме самого flow: там нет срока окончания
    var canExtend: Bool { isActive && mode == .pomodoro && !isFlow }
    /// Работу помодоро можно закончить раньше и уйти на перерыв, в flow и без
    var canFinishWork: Bool { isActive && mode == .pomodoro && phase == .work }

    private var workClock: WorkClock?
    private var focusRun: (id: UUID, startedAt: Date)?

    /// Когда закончится текущая фаза. nil, пока таймер стоит или на паузе
    private(set) var endDate: Date?
    private var ticker: Timer?
    private var serveTask: Task<Void, Never>?
    private static let durationKey = "timer.durationSeconds"
    /// Сколько трей показывает подачу: мяч в ServeIcon улетает вдаль за 0.28 с,
    /// и сразу за этим квадрат растягивается в капсулу
    private static let serveDuration: Duration = .milliseconds(300)

    private let clock: () -> Date

    init(history: FocusHistory? = nil, clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        self.history = history ?? FocusHistory()
        let defaults = UserDefaults.standard
        let saved = defaults.integer(forKey: Self.durationKey)
        if Self.durationRange.contains(saved) {
            selectedDuration = saved
        } else if defaults.string(forKey: "timer.unit") == "seconds" {
            let seconds = defaults.integer(forKey: "timer.seconds")
            selectedDuration = (1...120).contains(seconds) ? seconds : 30
        } else {
            let minutes = defaults.integer(forKey: "timer.minutes")
            selectedDuration = ((1...120).contains(minutes) ? minutes : 25) * 60
        }
        defaults.set(selectedDuration, forKey: Self.durationKey)
    }

    var isActive: Bool { state != .idle }
    var isOnBreak: Bool { isActive && mode == .pomodoro && phase == .rest }
    var completedPhases: [FocusPhase] {
        guard let focusRun else { return [] }
        return history.runs.first { $0.id == focusRun.id }?.phases ?? []
    }
    var currentSegments: [FocusPhase.Segment] { workClock?.phase(at: clock()).segments ?? [] }

    func selectCategory(_ id: String) {
        history.select(id)
        refreshCategoryColor()
    }

    func archiveCategory(_ id: String) {
        history.archiveCategory(id)
        refreshCategoryColor()
    }

    func refreshCategoryColor() {
        let category = history.selectedCategory
        workClock?.select(category.id, at: clock(), color: FocusColor(category))
    }

    var editableDuration: Int { isActive ? remaining : selectedDuration }

    // MARK: - Управление

    func startTimer() {
        serve(.timer)
    }

    func startPomodoro() {
        serve(.pomodoro, limit: pomodoro.cycles == 0 ? nil : pomodoro.cycles)
    }

    /// Подача: ракетка в трее бьёт по мячу со звуком, и время идёт сразу, с этого удара.
    /// Капсула раскрывается чуть позже, когда мяч улетел. Остаток округляется вверх,
    /// поэтому в первую секунду она всё равно показывает полное время, например 25:00
    private func serve(_ mode: Mode, limit: Int? = nil) {
        cancel()
        serveCount += 1
        // Подача поднимается раньше старта, чтобы трей ни на кадр не начал раскрываться
        isServing = true
        onEvent?(.serve)

        // Время идёт сразу, с удара
        cycleLimit = limit
        self.mode = mode
        phase = .work
        cycle = 1
        let now = clock()
        // В историю попадает только помодоро. Простой таймер ничего не записывает
        if mode == .pomodoro {
            focusRun = (UUID(), now)
            workClock = WorkClock(now: now, categoryID: history.selection, color: FocusColor(history.selectedCategory))
        }
        let seconds = mode == .timer ? selectedDuration : pomodoro.workSeconds
        workReference = seconds
        begin(seconds: seconds, at: now)
        if seconds <= 3 { onEvent?(.countdownBeat(seconds)) }

        serveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.serveDuration)
            guard !Task.isCancelled else { return }
            self?.endServe()
        }
    }

    private func endServe() {
        isServing = false
        serveTask = nil
    }

    func pause() {
        guard state == .running else { return }
        let now = clock()
        if isFlow {
            workClock?.setPaused(true, at: now)
            state = .paused
            return
        }
        guard let end = endDate else { return }
        guard now < end else { scheduleTick(); return }
        if isOnBreak { restPaused = now }
        stopTicking()
        workClock?.setPaused(true, at: now)
        remaining = max(1, Int(end.timeIntervalSince(now).rounded(.up)))
        endDate = nil
        state = .paused
    }

    func resume() {
        guard state == .paused else { return }
        let now = clock()
        workClock?.setPaused(false, at: now)
        if isFlow { state = .running; return }
        if let restPaused {
            restStarted = restStarted?.addingTimeInterval(now.timeIntervalSince(restPaused))
            self.restPaused = nil
        }
        begin(seconds: remaining, at: now)
    }

    func cancel() {
        saveWorkPhase(at: clock())
        serveTask?.cancel()
        serveTask = nil
        isServing = false
        stopTicking()
        savedPhaseID = nil
        isFlow = false
        restPaused = nil
        restStarted = nil
        focusRun = nil
        endDate = nil
        remaining = 0
        state = .idle
        mode = .timer
        phase = .work
        cycle = 1
    }

    /// Значение с линейки: до старта это длина таймера, во время работы — новый остаток фазы
    func setDuration(_ value: Int) {
        guard !isFlow else { return }
        let value = value.clamped(to: Self.durationRange)
        switch state {
        case .idle:
            selectedDuration = value
        case .running:
            begin(seconds: value, at: clock())
        case .paused:
            remaining = value
        }
    }

    /// Пересчитать остаток прямо сейчас. Нужно после сна Mac
    func refresh() {
        if state == .running { scheduleTick() }
    }

    // MARK: - Ход времени

    private func begin(seconds: Int, at now: Date) {
        endDate = now.addingTimeInterval(TimeInterval(seconds))
        workClock?.setRemaining(seconds, at: now)
        remaining = seconds
        state = .running
        scheduleTick()
    }

    /// Обновляет остаток и ставит следующий тик ровно на момент, когда сменится целая секунда.
    /// Таймер в режиме .common, чтобы время шло и пока открыто меню или тянется линейка
    private func scheduleTick() {
        ticker?.invalidate()
        guard state == .running, let end = endDate else { return }

        let left = end.timeIntervalSince(clock())
        if left <= 0 {
            remaining = 0
            onEvent?(.countdownBeat(0))
            phaseFinished(at: end)
            return
        }

        let seconds = Int(left.rounded(.up))
        if seconds != remaining {
            let countsDown = seconds < remaining
            remaining = seconds
            if countsDown && seconds <= 3 { onEvent?(.countdownBeat(seconds)) }
        }

        // Будим сразу после ближайшей смены целой секунды. В последнюю секунду
        // это и есть момент окончания, поэтому звук звучит ровно в ноль.
        // Раньше при остатке меньше 5 мс здесь ждали лишнюю целую секунду
        let wait = left - left.rounded(.down) + 0.005
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleTick() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    /// Пока время идёт, не даём macOS «усыплять» приложение (App Nap).
    /// Под App Nap таймеры будят приложение с опозданием, и конец фазы со звуком запаздывает.
    /// Сон самого Mac не запрещаем: после него остаток пересчитается по endDate
    private var activity: NSObjectProtocol?

    private func updateActivity() {
        let needed = (state == .running && !isFlow) || isServing
        if needed, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Pong timer is running"
            )
        } else if !needed, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }

    private func saveWorkPhase(at end: Date) {
        guard let workClock, let focusRun else { return }
        self.workClock = nil
        var recorded = workClock.phase(at: end)
        if isFlow { recorded.flowReference = workReference }
        if let savedPhaseID, history.phase(savedPhaseID) != nil {
            history.extend(savedPhaseID, with: recorded)
            return
        }
        guard recorded.seconds > 0 else { return }
        savedPhaseID = recorded.id
        recorded.cycle = cycle
        history.append(recorded, to: focusRun.id, startedAt: focusRun.startedAt)
    }

    func enterFlow() {
        refresh()
        guard canExtend, phase == .work else { return }
        stopTicking()
        isFlow = true
        endDate = nil
        workClock?.setDeadline(.distantFuture)
        remaining = 0
    }

    /// Закончить работу сейчас: перерыв, а на последнем цикле — конец помодоро
    func finishWork() {
        let requestedCycle = cycle
        refresh()
        guard cycle == requestedCycle, canFinishWork else { return }
        phaseFinished(at: clock())
    }

    private func extendDeadline() {
        if let endDate {
            let extended = endDate.addingTimeInterval(300)
            self.endDate = extended
            workClock?.setDeadline(extended)
            scheduleTick()
        } else {
            remaining += 300
        }
    }

    func extendFiveMinutes() {
        let requestedCycle = cycle
        refresh()
        guard cycle == requestedCycle, canExtend else { return }
        let now = clock()
        if phase == .work {
            extendDeadline()
            return
        }
        // Работа до перерыва не попала в историю: просто продлеваем перерыв
        guard let restStarted, let id = savedPhaseID, let previous = history.phase(id),
              var segment = previous.segments.last else { extendDeadline(); return }
        let elapsed = max(0, (restPaused ?? now).timeIntervalSince(restStarted))
        segment.seconds = min(300, Int(elapsed))
        if segment.seconds > 0 {
            history.extend(id, with: FocusPhase(startedAt: restStarted, segments: [segment]))
        }
        if elapsed >= 300 {
            self.restStarted = restStarted.addingTimeInterval(300)
            extendDeadline()
        } else {
            let paused = state == .paused
            self.restStarted = nil
            restPaused = nil
            phase = .work
            workClock = WorkClock(now: now, categoryID: history.selection, color: FocusColor(history.selectedCategory))
            let left = 300 - segment.seconds
            if paused {
                remaining = left
                workClock?.setPaused(true, at: now)
            } else {
                begin(seconds: left, at: now)
            }
        }
    }

    /// Фаза дошла до нуля: решаем, что дальше. В помодоро после последней работы отдыха нет
    private func phaseFinished(at end: Date) {
        stopTicking()
        endDate = nil
        saveWorkPhase(at: end)

        switch (mode, phase) {
        case (.timer, _):
            cancel()
            onEvent?(.timerFinished)

        case (.pomodoro, .work):
            if let total = cycleLimit, cycle >= total {
                cancel()
                onEvent?(.pomodoroFinished(cycles: total))
            } else {
                isFlow = false
                phase = .rest
                let now = clock()
                restStarted = now
                begin(seconds: pomodoro.restSeconds, at: now)
                onEvent?(.workFinished(cycle: cycle, of: cycleLimit, restSeconds: pomodoro.restSeconds))
            }

        case (.pomodoro, .rest):
            savedPhaseID = nil
            workReference = pomodoro.workSeconds
            cycle += 1
            phase = .work
            let now = clock()
            workClock = WorkClock(now: now, categoryID: history.selection, color: FocusColor(history.selectedCategory))
            begin(seconds: pomodoro.workSeconds, at: now)
            onEvent?(.restFinished(nextCycle: cycle, of: cycleLimit, workSeconds: pomodoro.workSeconds))
        }
    }
}

/// Три настройки помодоро. Хранятся в UserDefaults и переживают перезапуск.
/// Меняются на лету: новая длина действует со следующей фазы
@MainActor
final class PomodoroSettings: ObservableObject {
    static let cyclesRange = 0...12
    static let workRange = 1...7_200
    static let restRange = 1...3_600

    @Published var cycles: Int { didSet { save(cycles, Keys.cycles) } }
    @Published var workSeconds: Int { didSet { save(workSeconds, Keys.work) } }
    @Published var restSeconds: Int { didSet { save(restSeconds, Keys.rest) } }

    private enum Keys {
        static let cycles = "pomodoro.cycles"
        static let work = "pomodoro.workSeconds"
        static let rest = "pomodoro.restSeconds"
    }

    init() {
        cycles = Self.load(Keys.cycles, default: 0, range: Self.cyclesRange)
        workSeconds = Self.loadDuration(Keys.work, legacy: "pomodoro.work", minutes: 25, range: Self.workRange)
        restSeconds = Self.loadDuration(Keys.rest, legacy: "pomodoro.rest", minutes: 5, range: Self.restRange)
    }

    /// Весь подход целиком: работа × циклы и отдых между ними
    var totalSeconds: Int {
        cycles * workSeconds + max(0, cycles - 1) * restSeconds
    }

    private func save(_ value: Int, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    private static func load(_ key: String, default value: Int, range: ClosedRange<Int>) -> Int {
        let saved = UserDefaults.standard.integer(forKey: key)
        return range.contains(saved) ? saved : value
    }

    private static func loadDuration(_ key: String, legacy: String, minutes: Int, range: ClosedRange<Int>) -> Int {
        let legacyRange = 1...(range.upperBound / 60)
        let migrated = load(legacy, default: minutes, range: legacyRange) * 60
        let seconds = load(key, default: migrated, range: range)
        UserDefaults.standard.set(seconds, forKey: key)
        return seconds
    }
}

/// Как показывать время и длительности
enum TimeFormat {
    /// 25:00, 9:59, 1:05:00
    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let h = s / 3600, m = s % 3600 / 60, sec = s % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, sec)
            : String(format: "%d:%02d", m, sec)
    }

    /// «1 h 55 min», «40 min 30 s»
    static func duration(seconds: Int) -> String {
        let parts = [(seconds / 3_600, "h"), (seconds / 60 % 60, "min"), (seconds % 60, "s")]
        return parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
