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
        case workFinished(cycle: Int, of: Int, restSeconds: Int)
        case restFinished(nextCycle: Int, of: Int, workSeconds: Int)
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
    var onEvent: ((Event) -> Void)?

    /// Когда закончится текущая фаза. nil, пока таймер стоит или на паузе
    private(set) var endDate: Date?
    private var ticker: Timer?
    private var serveTask: Task<Void, Never>?
    private static let durationKey = "timer.durationSeconds"
    /// Сколько трей показывает подачу: мяч в ServeIcon улетает вдаль за 0.28 с,
    /// и сразу за этим квадрат растягивается в капсулу
    private static let serveDuration: Duration = .milliseconds(300)

    init() {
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

    var editableDuration: Int { isActive ? remaining : selectedDuration }

    // MARK: - Управление

    func startTimer() {
        serve(.timer)
    }

    func startPomodoro() {
        serve(.pomodoro)
    }

    /// Подача: ракетка в трее бьёт по мячу со звуком, и время идёт сразу, с этого удара.
    /// Капсула раскрывается чуть позже, когда мяч улетел. Остаток округляется вверх,
    /// поэтому в первую секунду она всё равно показывает полное время, например 25:00
    private func serve(_ mode: Mode) {
        cancel()
        serveCount += 1
        // Подача поднимается раньше старта, чтобы трей ни на кадр не начал раскрываться
        isServing = true
        onEvent?(.serve)

        // Время идёт сразу, с удара
        self.mode = mode
        phase = .work
        cycle = 1
        let seconds = mode == .timer ? selectedDuration : pomodoro.workSeconds
        begin(seconds: seconds)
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
        guard state == .running, let end = endDate else { return }
        stopTicking()
        remaining = max(1, Int(end.timeIntervalSinceNow.rounded(.up)))
        endDate = nil
        state = .paused
    }

    func resume() {
        guard state == .paused else { return }
        begin(seconds: remaining)
    }

    func cancel() {
        serveTask?.cancel()
        serveTask = nil
        isServing = false
        stopTicking()
        endDate = nil
        remaining = 0
        state = .idle
        mode = .timer
        phase = .work
        cycle = 1
    }

    /// Значение с линейки: до старта это длина таймера, во время работы — новый остаток фазы
    func setDuration(_ value: Int) {
        let value = value.clamped(to: Self.durationRange)
        switch state {
        case .idle:
            selectedDuration = value
        case .running:
            begin(seconds: value)
        case .paused:
            remaining = value
        }
    }

    /// Пересчитать остаток прямо сейчас. Нужно после сна Mac
    func refresh() {
        if state == .running { scheduleTick() }
    }

    // MARK: - Ход времени

    private func begin(seconds: Int) {
        endDate = Date().addingTimeInterval(TimeInterval(seconds))
        remaining = seconds
        state = .running
        scheduleTick()
    }

    /// Обновляет остаток и ставит следующий тик ровно на момент, когда сменится целая секунда.
    /// Таймер в режиме .common, чтобы время шло и пока открыто меню или тянется линейка
    private func scheduleTick() {
        ticker?.invalidate()
        guard state == .running, let end = endDate else { return }

        let left = end.timeIntervalSinceNow
        if left <= 0 {
            remaining = 0
            onEvent?(.countdownBeat(0))
            phaseFinished()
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
        let needed = state == .running || isServing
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

    /// Фаза дошла до нуля: решаем, что дальше. В помодоро после последней работы отдыха нет
    private func phaseFinished() {
        stopTicking()
        endDate = nil

        switch (mode, phase) {
        case (.timer, _):
            cancel()
            onEvent?(.timerFinished)

        case (.pomodoro, .work):
            let total = pomodoro.cycles
            if cycle >= total {
                cancel()
                onEvent?(.pomodoroFinished(cycles: total))
            } else {
                phase = .rest
                begin(seconds: pomodoro.restSeconds)
                onEvent?(.workFinished(cycle: cycle, of: total, restSeconds: pomodoro.restSeconds))
            }

        case (.pomodoro, .rest):
            cycle += 1
            phase = .work
            begin(seconds: pomodoro.workSeconds)
            onEvent?(.restFinished(nextCycle: cycle, of: pomodoro.cycles, workSeconds: pomodoro.workSeconds))
        }
    }
}

/// Три настройки помодоро. Хранятся в UserDefaults и переживают перезапуск.
/// Меняются на лету: новая длина действует со следующей фазы
@MainActor
final class PomodoroSettings: ObservableObject {
    static let cyclesRange = 1...12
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
        cycles = Self.load(Keys.cycles, default: 4, range: Self.cyclesRange)
        workSeconds = Self.loadDuration(Keys.work, legacy: "pomodoro.work", minutes: 25, range: Self.workRange)
        restSeconds = Self.loadDuration(Keys.rest, legacy: "pomodoro.rest", minutes: 5, range: Self.restRange)
    }

    /// Весь подход целиком: работа × циклы и отдых между ними
    var totalSeconds: Int {
        cycles * workSeconds + (cycles - 1) * restSeconds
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
