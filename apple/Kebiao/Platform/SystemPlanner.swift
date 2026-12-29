import Foundation
import Observation

struct PlannerProblem {
    let message: String
    let missingDestination: Bool

    init(_ error: any Error) {
        message = error.localizedDescription
        missingDestination = error is MissingPlannerDestination
    }
}

/// 串行处理 EventKit 变动和本机保存。跨 await 再次核对课表与清单，并从最新的本机待办合并。
@MainActor @Observable
final class SystemPlanner {
    private(set) var problems: [SystemArea: PlannerProblem] = [:]
    private(set) var checked: [SystemArea: Date] = [:]
    private(set) var connecting: SystemArea?
    private(set) var refreshing = false

    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var store: PlannerStore?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var requested = Set<SystemArea>()
    @ObservationIgnored private var saving = false
    @ObservationIgnored private var removingEvents = false

    var busy: Bool { connecting != nil || refreshing }

    func reset() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        running?.cancel()
        running = nil
        store = nil
        requested.removeAll()
        removingEvents = false
        refreshing = false
        connecting = nil
        checked.removeAll()
        problems.removeAll()
    }

    func availableTaskLists(_ model: AppModel) async -> [ExistingTaskList]? {
        guard !busy, model.allowsSystemWrites, let owner = model.notebook?.id else { return nil }
        let token = generation
        connecting = .reminders
        defer {
            if token == generation { connecting = nil; request(model) }
        }
        do {
            let service = activeStore()
            try await service.authorize(.reminders)
            guard token == generation, owner == model.notebook?.id else { return nil }
            let choices = try service.existingTaskLists()
            problems[.reminders] = nil
            return choices
        } catch {
            if token == generation { problems[.reminders] = PlannerProblem(error) }
            return nil
        }
    }

    func connect(
        _ area: SystemArea, model: AppModel, recreate: Bool = false, lessons: Bool = true, exams: Bool = true,
        reuse: ExistingTaskList? = nil
    ) async {
        guard !busy, let book = model.notebook, model.allowsSystemWrites else { return }
        let token = generation
        connecting = area
        defer {
            if generation == token {
                connecting = nil
                request(model)
            }
        }
        let service = activeStore()
        do {
            try await service.authorize(area)
            try Task.checkCancellation()
            guard token == generation, book.id == model.notebook?.id else { return }
            let old = area == .reminders ? book.taskList?.list : book.courseCalendar?.list
            var target: PlannerDestination
            if area == .reminders, let reuse {
                guard let choice = try service.existingTaskLists().first(where: { $0.id == reuse.id }) else {
                    throw SystemArea.reminders.unavailable
                }
                target = choice.destination
            } else if var old, !recreate {
                _ = try service.destination(old, area: area)
                old.enabled = true
                target = old
            } else {
                target = try service.create(area)
            }
            guard
                model.change({ current in
                    switch area {
                    case .reminders:
                        if current.taskList == nil || recreate || reuse != nil {
                            current.taskList = ReminderConnection(list: target, recovering: reuse != nil ? true : nil)
                        } else {
                            current.taskList?.list = target
                        }
                    case .calendar:
                        if current.courseCalendar == nil || recreate {
                            current.courseCalendar = CalendarConnection(
                                list: target, lessons: current.courseCalendar?.lessons ?? lessons,
                                exams: current.courseCalendar?.exams ?? exams)
                        } else {
                            current.courseCalendar?.list = target
                        }
                    }
                })
            else { throw CampusError.invalid("未能保存系统关联，请检查本机空间。") }
            problems[area] = nil
        } catch is CancellationError {} catch {
            if token == generation { problems[area] = PlannerProblem(error) }
        }
    }

    func removeFutureEvents(_ model: AppModel) {
        guard !busy, model.allowsSystemWrites, model.notebook?.courseCalendar != nil else { return }
        removingEvents = true
        request(model, areas: [.calendar])
    }

    func pause(_ area: SystemArea, model: AppModel) {
        guard
            model.change({ current in
                switch area {
                case .reminders: current.taskList?.list.enabled = false
                case .calendar: current.courseCalendar?.list.enabled = false
                }
            })
        else { return }
        problems[area] = nil
    }

    func localChange(_ model: AppModel, previous: Notebook?) {
        guard !saving, let book = model.notebook, book.hasSystemSync else { return }
        var areas = Set<SystemArea>()
        if book.taskList?.list.enabled == true
            && (book.taskList != previous?.taskList || book.assignments != previous?.assignments)
        {
            areas.insert(.reminders)
        }
        if book.courseCalendar?.list.enabled == true
            && (book.courseCalendar != previous?.courseCalendar
                || book.exams != previous?.exams || book.primary.term != previous?.primary.term
                || book.primary.additions != previous?.primary.additions)
        {
            areas.insert(.calendar)
        }
        if !areas.isEmpty { request(model, areas: areas) }
    }

    func systemChanged(_ model: AppModel) {
        guard model.notebook?.hasSystemSync == true, model.allowsSystemWrites else { return }
        pending?.cancel()
        pending = Task { [weak self, weak model] in
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            if let model { self?.request(model) }
        }
    }

    func waitForPendingWrites() async { await running?.value }

    func refreshTasks(_ model: AppModel) async {
        guard model.notebook?.taskList?.list.enabled == true else { return }
        request(model, areas: [.reminders])
        await waitForPendingWrites()
    }

    func refresh(_ model: AppModel) async {
        request(model)
        await running?.value
    }

    private func activeStore() -> PlannerStore {
        if let store { return store }
        let new = PlannerStore()
        store = new
        return new
    }

    private func request(_ model: AppModel, areas: Set<SystemArea> = Set(SystemArea.allCases)) {
        guard model.notebook?.hasSystemSync == true || removingEvents, model.allowsSystemWrites, connecting == nil else {
            return
        }
        requested.formUnion(areas)
        guard running == nil else { return }
        let token = generation
        refreshing = true
        running = Task {
            guard generation == token, !Task.isCancelled else { return }
            defer {
                if generation == token { refreshing = false; running = nil }
            }
            while !requested.isEmpty, generation == token, !Task.isCancelled {
                let work = requested
                requested.removeAll()
                let service = activeStore()
                if work.contains(.reminders), let link = model.notebook?.taskList, link.list.enabled {
                    do {
                        let rows = try await service.fetch(link.list)
                        guard token == generation, let book = model.notebook else { return }
                        guard book.taskList == link else { requested.formUnion(work); continue }
                        try updateReminders(book, link: link, rows: rows, model: model, service: service)
                        checked[.reminders] = .now
                        problems[.reminders] = nil
                    } catch is CancellationError { return } catch {
                        guard generation == token else { return }
                        service.reset()
                        problems[.reminders] = PlannerProblem(error)
                    }
                }
                if work.contains(.calendar), let book = model.notebook, let link = book.courseCalendar,
                    link.list.enabled || removingEvents
                {
                    let remove = removingEvents
                    removingEvents = false
                    var input = link
                    if remove { input.lessons = false; input.exams = false }
                    do {
                        var result = try await service.calendarWriter.writeCalendar(book, connection: input, now: .now)
                        guard token == generation, model.notebook?.courseCalendar == link else { continue }
                        if remove {
                            result.lessons = link.lessons
                            result.exams = link.exams
                            result.list.enabled = false
                        }
                        if result != link { try save(model) { $0.courseCalendar = result } }
                        checked[.calendar] = .now
                        problems[.calendar] = nil
                    } catch is CancellationError { return } catch {
                        guard token == generation else { return }
                        problems[.calendar] = PlannerProblem(error)
                    }
                }
            }
        }
    }

    private func updateReminders(
        _ book: Notebook, link: ReminderConnection, rows: [SystemReminder],
        model: AppModel, service: PlannerStore
    ) throws {
        let now = Date()
        var plan = try ReminderMerge(
            local: book.assignments, remote: rows, previous: link.links, now: now, recovering: link.recovering == true)
        var result = link
        let target = try service.destination(link.list, area: .reminders)
        result.list.title = target.title
        result.list.skipped = plan.skipped
        try service.apply(&plan, to: link.list, original: rows)
        result.links = plan.links
        result.recovering = nil
        if result != link || result.list.lastChange == nil || plan.tasks != book.assignments || !plan.removed.isEmpty {
            result.list.lastChange = now
            try save(model) {
                $0.taskList = result
                $0.assignments = plan.tasks
                $0.keepRemoved(plan.removed, now: now)
            }
        }
    }

    private func save(_ model: AppModel, _ body: (inout Notebook) -> Void) throws {
        saving = true
        defer { saving = false }
        guard model.change(body) else { throw CampusError.invalid("系统已更新，本机未能保存，请重试同步。") }
    }
}
