import Foundation
import Observation
import WidgetKit

enum SectionTab: String, CaseIterable, Identifiable {
    case schedule = "课表", study = "学业", account = "我的"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .schedule: "calendar"
        case .study: "graduationcap.fill"
        case .account: "person.crop.circle.fill"
        }
    }
}

struct MissingCalendar: Equatable {
    let name: String
    let semester: Int?
    let select: Bool
    var followingSchool = false
}

enum ScheduleMode: String, CaseIterable { case day = "日", week = "周" }

enum Modal: Identifiable, Hashable {
    case meeting(Meeting), course(Course?), assignment(Assignment?), exam(Exam?), search, dates, semester
    case backup, examsOn(Date)
    case changes, connect, exams, tasks, reminders, shareWeek, grades, notices, selection, program, widgets(WidgetPanel)
    var id: Self { self }
}

@Observable @MainActor
final class AppModel {
    private(set) var notebook: Notebook?
    private(set) var agenda: Agenda?
    private(set) var web: ServiceClient?
    private(set) var school: SchoolClient?
    private(set) var loading = false
    private(set) var restored = false
    private(set) var restoreError: String?
    var selectedDay = Campus.day(.now)
    var mode: ScheduleMode = .day
    var tab: SectionTab = .schedule
    var modal: Modal?
    var alert: String?
    var syncMessage: String?
    var connections = ConnectionHistory()
    var missingCalendar: MissingCalendar?
    var requiresLogin = false
    var widgetWarning = false
    private(set) var scheduledAlerts: [ReminderPlan]? = []
    var reminderError: String?
    var reminderOverflow = 0
    var announcementError: String?
    var backgroundIssue: String?

    @ObservationIgnored private let vault = LocalStore()
    @ObservationIgnored let reminders = ReminderService()
    let planner = SystemPlanner()
    var allowsSystemWrites: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestContainer") { return false }
        #endif
        return !preview
    }
    var allowsLiveActivity: Bool {
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        if Bundle.main.bundleIdentifier == "wiki.nufe.kebiao.qa", ProcessInfo.processInfo.arguments.contains("-LiveFixture")
        {
            return true
        }
        #endif
        return allowsSystemWrites
    }
    @ObservationIgnored private var planUpdate: Task<Void, Never>?
    @ObservationIgnored private var reminderRetry: Task<Void, Never>?
    @ObservationIgnored private var pendingLink: URL?
    @ObservationIgnored private let reads = AcademicReads()
    @ObservationIgnored private var recordTickets: [AcademicRequest: UUID] = [:]
    @ObservationIgnored private var operation = UUID()
    @ObservationIgnored private var lastPlan = Date.distantPast
    @ObservationIgnored private var lastAttempt = Date.distantPast
    @ObservationIgnored private var preview = false

    init() {
        reminders.onOpen = { [weak self] url in self?.open(url) }
        reminders.onComplete = { [weak self] id, due in
            await self?.completeTask(id, matching: due)
        }
    }

    // 通知和桌面快捷操作共用同一份加密课表，重复点击不反向切换状态。
    @discardableResult
    func completeTask(_ id: UUID, matching due: Date? = nil, fromWidget: Bool = false) async -> Bool {
        restore()
        guard let owner = notebook?.id else { return false }
        await planner.refresh(self)
        guard let book = notebook, book.id == owner,
            !fromWidget || (book.preferences.widget && book.preferences.widgetTasks),
            let task = book.assignments.first(where: { $0.id == id })
        else { return false }
        if task.done { return true }
        if let due, task.alarm != due { return false }
        guard
            change({ current in
                if let i = current.assignments.firstIndex(where: { $0.id == id }) { current.assignments[i].done = true }
            })
        else { return false }
        await planner.refresh(self)
        await planUpdate?.value
        return true
    }

    var prefs: Preferences { notebook?.preferences ?? Preferences() }
    var kind: SourceKind? { notebook?.kind }
    var canSync: Bool { kind?.syncs == true }
    var canRefreshSchedule: Bool { canSync || notebook?.hasSystemSync == true }
    var demo: Bool { kind == .demo }
    var hasGroup: Bool { WidgetFile.location != nil }

    func restore() {
        guard !restored else { return }
        restoreError = nil
        do {
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-UITestContainer") && args.contains("-ResetUITestContainer") { try vault.erase() }
            if args.contains("-OfflinePreview") || args.contains("-WelcomePreview") {
                preview = true
                if args.contains("-OfflinePreview") {
                    var book = Sample.notebook()
                    book.preferences.weekFirst = args.contains("-Week")
                    if args.contains("-Dark") { book.preferences.appearance = "深色" }
                    try install(book)
                    #if os(iOS) && targetEnvironment(simulator)
                    if args.contains("-SelectionOfflineFixture"), Bundle.main.bundleIdentifier == "wiki.nufe.kebiao.qa" {
                        let origin = try ServiceAddress("http://127.0.0.1:8765")
                        book.connection = .web(ServiceCredentials(address: origin, cookies: [], csrf: ""))
                        let turn: JSON = [
                            "id": 41, "student_id": 5, "name": "体育课只读示例",
                            "start_at": .number(Date.now.addingTimeInterval(600).timeIntervalSince1970),
                            "end_at": .number(Date.now.addingTimeInterval(3600).timeIntervalSince1970),
                        ]
                        book.keepSelectionPreview(.turns, result: ["turns": [turn]])
                        book.keepSelectionPreview(
                            .catalog(5, 41, ""),
                            result: [
                                "turn": turn,
                                "lessons": [["id": 99, "name": "体育专项", "limit_count": 20, "selected_count": 4]],
                            ])
                        try install(book)
                        modal = .selection
                    }
                    if args.contains("-PublishedFixture"), let source = book.current.term.waiting.first {
                        let local = source.draft(in: book.current.term, on: .now)
                        book.current.additions = [local]
                        book.current.notes[local.identity] = "带实验记录"
                        book.assignments.append(
                            Assignment(
                                title: "整理实践记录", due: .now,
                                course: TaskCourse(local, term: book.selectedID)))
                        var official = local
                        official.id = UUID()
                        official.waitingSource = nil
                        official.custom = false
                        official.lessonID = source.lessonID
                        official.room = "实践中心 301"
                        book.current.term.courses.append(official)
                        book.current.term.unscheduled = nil
                        try install(book)
                        modal = .semester
                    }
                    if args.contains("-LiveFixture"), allowsLiveActivity {
                        let now = Date.now, minute = Campus.minute(now)
                        book.current.additions = [
                            Course(
                                name: "实时活动演示课", room: "演示教室", weekday: Campus.weekday(now),
                                weeks: [book.current.term.week(now)], startUnit: 1, endUnit: 2,
                                startMinute: max(0, minute - 5),
                                endMinute: min(1440, minute + 40), custom: true)
                        ]
                        try install(book)
                        modal = agenda?.on(now).first(where: { $0.course.custom }).map(Modal.meeting)
                    }
                    #endif
                    if args.contains("-ShareWeek") { modal = .shareWeek }
                    if args.contains("-Study") { tab = .study }
                    if args.contains("-Account") { tab = .account }
                    if args.contains("-Course") { modal = agenda?.on(selectedDay).first.map(Modal.meeting) }
                }
                restored = true
                return
            }
            #endif
            if let book = try vault.restore() {
                try install(book, saving: false)
            } else if allowsSystemWrites {
                // 中断退出后再次启动时也要撤下上个账号的桌面预览和通知。
                alert = removePublishedData()
            }
            restored = true
            if let url = pendingLink { pendingLink = nil; open(url) }
        } catch { restoreError = error.localizedDescription }
    }

    func install(
        _ book: Notebook, saving: Bool = true, client: ServiceClient? = nil,
        schoolClient: SchoolClient? = nil
    ) throws {
        if saving && !preview { try vault.save(book) }
        planner.reset()
        lastAttempt = .distantPast
        reads.cancel()
        recordTickets.removeAll()
        connections = ConnectionHistory()
        operation = UUID()
        loading = false
        web = nil
        school = nil
        switch book.connection {
        case .web(let credentials): web = client ?? ServiceClient(credentials: credentials)
        case .school(let credentials): school = schoolClient ?? SchoolClient(credentials)
        default: break
        }
        syncMessage = nil
        missingCalendar = nil
        requiresLogin = ["needs_rebind", "captcha", "expired"].contains(book.status)
        selectedDay = book.current.term.closestDay(to: .now)
        tab = .schedule
        mode = book.preferences.weekFirst ? .week : .day
        modal = nil
        apply(book)
    }

    func useDemo() {
        do {
            #if DEBUG && os(iOS) && targetEnvironment(simulator)
            // 仅一次性测试机在点入示例时创建短时提醒。后台唤醒或再次启动时从原存档读取。
            if Bundle.main.bundleIdentifier == "wiki.nufe.kebiao.qa",
                ProcessInfo.processInfo.arguments.contains("-NotificationDeliveryFixture"),
                ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("NufeIntegrations-") == true
            {
                var demo = Sample.notebook()
                let start = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
                demo.assignments = [
                    Assignment(title: "复核实验数据", due: start.addingTimeInterval(50), note: "保存记录", remind: true),
                    Assignment(title: "请带教材", due: start.addingTimeInterval(85), note: "线性代数", remind: true),
                ]
                try install(demo)
                return
            }
            #endif
            try install(Sample.notebook())
        } catch { alert = error.localizedDescription }
    }

    func open(_ url: URL) {
        guard url.scheme == "nufetimetable", let host = url.host else { return }
        if !restored { pendingLink = url; return }
        guard let book = notebook else { return }
        if let panel = WidgetPanel(link: url) {
            modal = .widgets(panel)
            return
        }
        guard
            ["day", "week", "lesson", "tasks", "exams", "changes", "study", "grades", "notices", "program", "selection"]
                .contains(
                    host)
        else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let requested = query?.first { $0.name == "semester" }?.value.flatMap(Int.init)
        let targetID =
            host == "changes" ? (requested.flatMap { book.books[$0]?.term.id } ?? book.primaryID) : book.primaryID
        if book.selectedID != targetID { selectCached(targetID) }
        let date = query?.first { $0.name == "date" }?.value.flatMap(Campus.date)
        let now = Date()
        let upcoming = book.primary.agenda.next(after: now)
        let target = date ?? (host == "week" ? upcoming?.day : nil) ?? now
        selectedDay = (book.books[targetID] ?? book.primary).term.closestDay(to: target)
        mode = host == "week" ? .week : .day
        tab = ["study", "grades", "notices", "program", "selection"].contains(host) ? .study : .schedule
        switch host {
        case "grades" where book.supports(.grades(book.primaryID)): modal = .grades
        case "notices" where book.supports(.notices): modal = .notices
        case "program" where book.supports(.program): modal = .program
        case "selection" where book.supports(.turns): modal = .selection
        case "lesson": modal = book.primary.agenda.lesson(from: url).map(Modal.meeting)
        case "exams": modal = date.map(Modal.examsOn) ?? .exams
        case "tasks":
            if let id = Assignment.linkID(url), let task = book.assignments.first(where: { $0.id == id }) {
                modal = .assignment(task)
            } else if query?.contains(where: { $0.name == "new" && $0.value == "1" }) == true {
                modal = .assignment(nil)
            } else {
                modal = .tasks
            }
        case "changes": modal = .changes
        default: modal = nil
        }
    }

    @discardableResult
    func change(_ body: (inout Notebook) -> Void, schedule: Bool = true) -> Bool {
        do {
            guard var book = notebook else { return false }
            body(&book)
            try commit(book, schedule: schedule)
            return true
        } catch {
            alert = error.localizedDescription
            return false
        }
    }

    private func commit(_ book: Notebook, schedule: Bool = true) throws {
        if !preview { try vault.save(book) }
        apply(book, schedule: schedule)
    }

    private func apply(_ book: Notebook, schedule: Bool = true) {
        let previous = notebook
        notebook = book
        agenda = book.current.agenda
        guard !preview, schedule else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestContainer") { return }
        #endif
        if book.preferences.reminders.privateText && previous?.preferences.reminders.privateText == false {
            reminders.hideDelivered()
        }
        #if os(iOS)
        if previous?.preferences.background != book.preferences.background || previous?.hasSystemSync != book.hasSystemSync
            || previous?.kind != book.kind || previous?.status != book.status
        {
            BackgroundRefresh.schedule(self)
        }
        #endif
        planner.localChange(self, previous: previous)
        publishWidgets()
        updateReminders(book)
    }

    func publishWidgets() {
        guard hasGroup, allowsSystemWrites, let book = notebook else { return }
        do {
            let snapshot = book.preferences.widget ? book.widgetSnapshot(expired: requiresLogin) : nil
            try WidgetFile.write(snapshot)
            widgetWarning = false
        } catch {
            // 隐私开关已收紧时，写入失败也不能继续沿用可能含有旧字段的快照。
            try? WidgetFile.write(nil)
            widgetWarning = true
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func updateReminders(_ book: Notebook, continuing followUp: ReminderQueue.FollowUp? = nil) {
        reminderRetry?.cancel()
        reminderRetry = nil
        lastPlan = .now
        scheduledAlerts = nil
        reminderError = nil
        let previous = planUpdate
        previous?.cancel()
        planUpdate = Task { [self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            await LiveLessons.clear(unlessIn: book.primary.agenda)
            guard !Task.isCancelled else { return }
            do {
                let all = book.allReminders(at: .now)
                let next = Array(all.prefix(ReminderPlan.capacity))
                reminderOverflow = all.count - next.count
                let receipt = try await reminders.schedule(
                    next, needsPermission: book.needsNotifications, continuing: followUp)
                try Task.checkCancellation()
                scheduledAlerts = receipt.scheduled
                reminderError = receipt.message
                if let next = receipt.followUp {
                    // 延后核对不阻塞后台刷新结束和通知按钮的回执。唤醒时重新计算到期、隐私和待办状态。
                    let owner = book.id
                    reminderRetry = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(next.seconds)) } catch { return }
                        guard !Task.isCancelled, let self, let current = self.notebook, current.id == owner,
                            self.allowsSystemWrites
                        else { return }
                        self.reminderRetry = nil
                        self.updateReminders(current, continuing: next)
                    }
                }
            } catch is CancellationError { return } catch {
                guard !Task.isCancelled else { return }
                scheduledAlerts = []
                reminderError = (error as? CampusError)?.localizedDescription ?? "有提醒未能排入系统，请打开提醒明细重新排期。"
            }
        }
    }

    private func announce(title: String, body: String, target: String, semester: Int? = nil) async {
        guard allowsSystemWrites, let book = notebook else { return }
        do {
            try await reminders.announce(
                title: title, body: body, target: target, semester: semester,
                privateText: book.preferences.reminders.privateText)
            if notebook?.id == book.id { announcementError = nil }
        } catch {
            if notebook?.id == book.id { announcementError = "上次变动通知发送失败，请检查系统通知设置。" }
        }
    }

    func refreshAlerts() async {
        guard allowsSystemWrites, let book = notebook else { return }
        updateReminders(book)
        // 前台恢复、隐私开关和系统清单变动都可能触发新排期。只展示最近一轮的队列。
        while !Task.isCancelled, notebook?.id == book.id {
            let update = planUpdate
            await update?.value
            if update == planUpdate { return }
        }
    }

    func finishBackgroundUpdate() async {
        await planner.waitForPendingWrites()
        while let update = planUpdate, !Task.isCancelled {
            await update.value
            if update == planUpdate { break }
        }
    }

    func selectCached(_ id: Int) {
        guard let book = notebook?.books[id] else { return }
        if change({ $0.selectedID = id }, schedule: false) {
            selectedDay = book.term.closestDay(to: .now)
        }
    }

    private func removePublishedData() -> String? {
        guard allowsSystemWrites else { return nil }
        reminders.clear()
        Task { await LiveLessons.clear() }
        guard hasGroup else { return nil }
        defer { WidgetCenter.shared.reloadAllTimelines() }
        do {
            try WidgetFile.write(nil)
            return nil
        } catch {
            return "未能清除小组件快照。请先移除桌面小组件，再解锁设备重新打开应用重试。"
        }
    }

    func erase() {
        do {
            let keyIssue = preview ? nil : try vault.erase()
            planner.reset()
            reads.cancel()
            recordTickets.removeAll()
            connections = ConnectionHistory()
            operation = UUID()
            loading = false
            reminderRetry?.cancel()
            reminderRetry = nil
            planUpdate?.cancel()
            let issues = [keyIssue, removePublishedData()].compactMap { $0 }
            widgetWarning = false
            pendingLink = nil
            alert = issues.isEmpty ? nil : issues.joined(separator: "\n")
            web = nil
            school = nil
            modal = nil
            tab = .schedule
            notebook = nil
            agenda = nil
            syncMessage = nil
            missingCalendar = nil
            requiresLogin = false
            restored = true
            restoreError = nil
            scheduledAlerts = []
            reminderError = nil
            reminderOverflow = 0
            announcementError = nil
            backgroundIssue = nil
            #if os(iOS)
            if allowsSystemWrites { BackgroundRefresh.schedule(self) }
            #endif
            lastAttempt = .distantPast
        } catch { alert = error.localizedDescription }
    }
}

extension AppModel {
    func refreshIfNeeded(background: Bool = false) async {
        guard let book = notebook, !preview else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestContainer") { return }
        #endif
        let now = Date.now
        if book.books.values.contains(where: { $0.hasExpiredChanges(at: now) }) {
            change { book in
                for id in Array(book.books.keys) { book.books[id]?.expireChanges(at: now) }
            }
        }
        if book.removedTasks?.contains(where: { $0.date <= Campus.adding(-30, to: .now) }) == true {
            change({ $0.keepRemoved([], now: .now) }, schedule: false)
        }
        if let latest = notebook,
            Date().timeIntervalSince(lastPlan) > 300 || latest.needsNotifications && Date().timeIntervalSince(lastPlan) > 1
        {
            updateReminders(latest)
        }
        await planner.refresh(self)
        guard notebook?.id == book.id, !Task.isCancelled else { return }
        guard canSync, !requiresLogin, prefs.background, !loading,
            Date().timeIntervalSince(lastAttempt) > 5 * 60
        else { return }
        if Date().timeIntervalSince(book.lastCheck) > 30 * 60 {
            await refresh(manual: false)
        }
        if !Task.isCancelled && !requiresLogin {
            await updateSummaries(background: background)
        }
    }

    func completeCalendar(_ request: MissingCalendar, monday: Date) async {
        guard missingCalendar == request else { return }
        await refresh(
            manual: false, semester: request.semester, primaryOnly: request.semester == nil, monday: Campus.monday(monday),
            correction: request, followingSchool: request.followingSchool)
    }

    func refresh(
        manual: Bool = true, semester: Int? = nil, primaryOnly: Bool = false, monday: Date? = nil,
        correction: MissingCalendar? = nil, followingSchool: Bool = false, onWait: ((Date?) -> Void)? = nil
    ) async {
        if manual, semester == nil { await planner.refresh(self) }
        guard let original = notebook, canSync, !loading else { return }
        let ticket = operation
        if followingSchool && !original.canPinSemester { return }
        let selected =
            followingSchool
            ? original.primaryID : semester ?? (manual && !primaryOnly ? original.selectedID : original.primaryID)
        let isPrimary = selected == original.primaryID
        let id = original.requestedSemester(selected, followingSchool: followingSchool)
        let previous = original.books[selected]?.term
        loading = true
        lastAttempt = .now
        defer { if operation == ticket { loading = false } }
        do {
            var imported: ImportedTerm
            var status = "ok"
            var feed: FeedImport?
            let connection: Connection
            if let web {
                let me = try await web.call("/api/me")
                guard me["student_id"].text == original.student.code else { throw CampusError.expired }
                let requestedRefresh = manual && semester == nil
                do {
                    imported = try await web.loadTerm(id: id, refresh: requestedRefresh, monday: monday, previous: previous)
                } catch let delay as SemesterCooldown {
                    guard let id, semester == id, let onWait, !requestedRefresh else { throw delay }
                    onWait(Date().addingTimeInterval(Double(delay.seconds)))
                    do {
                        defer { onWait(nil) }
                        try await Task.sleep(for: .seconds(delay.seconds))
                    }
                    guard operation == ticket, notebook?.id == original.id else { return }
                    try Task.checkCancellation()
                    imported = try await web.loadTerm(id: id, monday: monday, previous: previous)
                }
                imported.semesters = TimetableImport.semesterList(me["semesters"])
                status = requestedRefresh ? "ok" : me["status"].text
                connection = .web(await web.credentials)
            } else if let school {
                imported = try await school.loadTerm(id: id, previous: previous, monday: monday)
                connection = .school(await school.credentials)
            } else if case .feed(let url) = original.connection {
                let result = try await ServiceClient.feed(url, refresh: manual)
                feed = result
                imported = ImportedTerm(term: result.term, student: Student(), semesters: [result.term.semester])
                status = result.status
                connection = original.connection
            } else {
                return
            }
            try Task.checkCancellation()
            guard var book = notebook, ticket == operation else { return }
            if let id, imported.term.id != id {
                throw CampusError.invalid("服务器返回了其他学期的课表，已保留本机课表。")
            }
            if let correction, correction.name != imported.term.name {
                throw CampusError.invalid("站点当前学期已经改变，请刷新并重新核对校历。")
            }
            let changes: [ScheduleChange]
            if let feed, case .feed(let url) = connection {
                changes = try book.updateFeed(feed, url: url)
            } else {
                guard original.primaryID == book.primaryID, original.fixedSemester == book.fixedSemester else { return }
                changes = try book.merge(imported, primary: isPrimary, now: .now, followingSchool: followingSchool)
                if correction?.select ?? (semester != nil) { book.selectedID = imported.term.id }
                book.connection = connection
                book.status = status
            }
            requiresLogin = ["needs_rebind", "captcha", "expired"].contains(status)
            try commit(book)
            connections.add(
                .timetable, requiresLogin ? .session : (status == "error" || feed?.pending == true ? .stale : .success))
            if book.selectedID != original.selectedID || !book.current.termBounds.contains(selectedDay) {
                selectedDay = book.current.term.closestDay(to: .now)
            }
            if correction != nil || missingCalendar?.semester == id { missingCalendar = nil }
            syncMessage =
                status == "error" ? "学校同步暂时失败，正在显示最近一次课表。" : (feed?.pending == true ? "站点正在同步教务，当前显示最近的订阅内容，请稍后再刷新。" : nil)
            if !changes.isEmpty && book.preferences.reminders.changes {
                await announce(
                    title: "课表有变化", body: "有 \(changes.count) 项安排发生变化，点按查看。", target: "changes", semester: imported.term.id)
            }
        } catch is CancellationError { return } catch {
            guard ticket == operation else { return }
            connections.add(.timetable, .failure(error))
            if case CampusError.missingCalendar(let name) = error {
                missingCalendar = MissingCalendar(
                    name: name, semester: id, select: semester != nil, followingSchool: followingSchool)
                syncMessage = nil
                return
            }
            syncMessage = error.localizedDescription
            if error is SemesterCooldown { return }
            if (error as? CampusError)?.requiresLogin == true {
                markExpired()
            } else if isPrimary && !requiresLogin && notebook?.status != "error" {
                change { $0.status = "error" }
            }
        }
    }

    private func markExpired() {
        guard !requiresLogin else { return }
        requiresLogin = true
        change { $0.status = "expired" }
    }

    func updateSummaries(background: Bool = false, force: Bool = false) async {
        guard let original = notebook else { return }
        var requests: [AcademicRequest] = [
            .exams, .grades(force ? original.selectedID : original.primaryID), .notices, .program,
        ]
        if original.preferences.reminders.watchSelection,
            force || Date.now.timeIntervalSince(original.selectionCheck?.checked ?? .distantPast) >= 1800
        {
            requests.append(.turns)
        }
        var failures: [String] = []
        for request in requests where original.supports(request) && original.kind.syncs {
            guard !Task.isCancelled, notebook?.id == original.id, !requiresLogin else { return }
            if request == .turns && !prefs.reminders.watchSelection { continue }
            if background && !original.preferences.reminders.academics && request != .exams && request != .turns {
                continue
            }
            let age: TimeInterval = request == .program ? 86_400 : 3_600
            if !force, let key = request.cacheKey, let cached = notebook?.cache[key],
                cached.canReuse(interval: age)
            {
                continue
            }
            // 课表本身可能仍是最新的。学业请求也要计入前台刷新间隔，避免失败后每次切回都重发。
            lastAttempt = .now
            do { _ = try await academic(request, force: force) } catch {
                if Task.isCancelled || notebook?.id != original.id { return }
                failures.append(request.schoolTitle + " · " + error.localizedDescription)
                if (error as? CampusError)?.requiresLogin == true { break }
                if case CampusError.server(429, _) = error { break }
                if case CampusError.responseCode(429) = error { break }
            }
        }
        if force, !failures.isEmpty, !Task.isCancelled, notebook?.id == original.id {
            alert = (["部分学业记录未能更新。"] + failures).joined(separator: "\n")
        }
    }

    /// 一次只对发起操作时的服务会话提交。切换账号后忽略迟到的回执。
    func accountCall(_ client: ServiceClient, path: String, body: JSON? = nil) async throws -> JSON {
        guard client === web else { throw CancellationError() }
        let owner = operation
        do {
            let value = try await client.call(path, body: body)
            guard owner == operation, client === web else { throw CancellationError() }
            connections.add(.account, .success)
            return value
        } catch {
            if owner == operation { connections.add(.account, .failure(error)) }
            if owner == operation, (error as? CampusError)?.requiresLogin == true { markExpired() }
            throw error
        }
    }

    func accountProfile() async throws -> JSON {
        guard let web, let book = notebook else { throw CampusError.expired }
        let ticket = operation
        do {
            let response = try await web.call("/api/me")
            let credentials = await web.credentials
            try Task.checkCancellation()
            guard ticket == operation else { throw CancellationError() }
            guard response["student_id"].text == book.student.code else { throw CampusError.expired }
            if case .web(let prior) = book.connection,
                prior.csrf != credentials.csrf || prior.cookies != credentials.cookies
            {
                change({ $0.connection = .web(credentials) }, schedule: false)
            }
            var data = response.fields
            data.removeValue(forKey: "csrf")
            connections.add(.profile, .success)
            return .object(data)
        } catch {
            if ticket == operation { connections.add(.profile, .failure(error)) }
            if ticket == operation && (error as? CampusError)?.requiresLogin == true { markExpired() }
            throw error
        }
    }

    func cached(_ request: AcademicRequest) -> AcademicCache? {
        request.cacheKey.flatMap { notebook?.cache[$0] }
    }

    func academic(_ request: AcademicRequest, force: Bool = false) async throws -> JSON {
        guard let original = notebook else { throw CampusError.expired }
        if let cached = cached(request), demo || (!force && cached.canReuse()) {
            return cached.value
        }
        let ticket = operation
        let refresh = force && web != nil && request.supportsRemoteRefresh
        return try await reads.load(request, refresh: refresh) { [self] in
            guard operation == ticket else { throw CancellationError() }
            return try await loadAcademic(request, original: original, ticket: ticket, refresh: refresh)
        }
    }

    private func loadAcademic(_ request: AcademicRequest, original: Notebook, ticket: UUID, refresh: Bool) async throws
        -> JSON
    {
        let revision = UUID()
        recordTickets[request] = revision
        defer { if recordTickets[request] == revision { recordTickets[request] = nil } }
        do {
            let value: JSON
            let connection: Connection
            if let web {
                value = try await web.academic(request, refresh: refresh)
                connection = .web(await web.credentials)
            } else if let school {
                var term = original.current.term
                term.courses.append(contentsOf: original.current.additions)
                value = try await school.academic(request, term: term, student: original.student.code)
                connection = .school(await school.credentials)
            } else {
                throw CampusError.invalid("该功能需要登录。")
            }
            try Task.checkCancellation()
            guard var book = notebook, ticket == operation else { throw CancellationError() }
            try request.validate(value)
            guard recordTickets[request] == revision else { return cached(request)?.value ?? value }
            if request.cacheKey != nil {
                let before = cached(request)?.value
                try book.store(value, for: request)
                book.connection = connection
                try commit(book, schedule: request == .exams)
                let notify: Bool
                if case .grades(let semester) = request { notify = semester == book.primaryID } else { notify = true }
                if notify, !value["stale"].yes, let before, book.preferences.reminders.academics,
                    let text = AcademicUpdate.message(for: request, before: before, after: value)
                {
                    let page: String =
                        switch request {
                        case .exams: "exams"
                        case .notices: "notices"
                        case .grades: "grades"
                        default: "study"
                        }
                    await announce(title: "学业动态", body: text, target: page)
                }
            } else if request.isSelectionList && !value["stale"].yes {
                book.keepSelectionPreview(request, result: value)
                var changed = false
                if request == .turns, book.preferences.reminders.watchSelection,
                    let check = SelectionCheck(value, at: .now)
                {
                    changed = check.changed(from: book.selectionCheck, at: value["server_time"].date ?? .now)
                    book.selectionCheck = check
                }
                book.connection = connection
                try commit(book, schedule: false)
                if changed {
                    await announce(title: "选课批次变化", body: "批次或开放时间有变化，请打开选课批次核对。", target: "selection")
                }
            } else if book.connection.sessionChanged(connection) {
                book.connection = connection
                try commit(book, schedule: false)
            }
            if ticket == operation {
                connections.add(.read(request), value["stale"].yes ? .stale : value["cached"].yes ? .cached : .success)
            }
            return value
        } catch {
            if ticket == operation && recordTickets[request] == revision {
                connections.add(.read(request), .failure(error))
            }
            if ticket == operation && recordTickets[request] == revision && !Task.isCancelled
                && (error as? CampusError)?.requiresLogin == true
            {
                markExpired()
            }
            throw error
        }
    }

    func markNoticeRead(_ row: JSON) async throws {
        guard let book = notebook, row["kind"].text == "notice", !row["force_confirm"].yes,
            let id = row["id"].int, id > 0, !book.isRead(row),
            cached(.notices)?.value["notices"].list.contains(where: {
                Notebook.noticeKey($0) == Notebook.noticeKey(row) && !$0["force_confirm"].yes
            }) == true
        else { throw CampusError.invalid("通知状态已变化，请刷新后核对。") }
        let ticket = operation
        do {
            let connection: Connection
            if let web {
                let result = try await web.call("/api/notices/\(id)/read", body: [:])
                guard result["ok"].yes else { throw CampusError.invalid("未能确认已读状态，请刷新列表。") }
                connection = .web(await web.credentials)
            } else if let school {
                try await school.markNoticeRead(id)
                connection = .school(await school.credentials)
            } else {
                throw CampusError.unavailable
            }
            guard var current = notebook, operation == ticket else { throw CancellationError() }
            reads.cancel(.notices)
            recordTickets[.notices] = nil
            current.connection = connection
            current.markNotice(row, onServer: true)
            try commit(current, schedule: false)
            connections.add(.markRead, .success)
        } catch {
            if operation == ticket { connections.add(.markRead, .failure(error)) }
            if operation == ticket && (error as? CampusError)?.requiresLogin == true { markExpired() }
            throw error
        }
    }

    /// 重登同一用户保留本机备注、任务和提醒。不同账号需要先明确退出。
    func finishLogin(
        _ imported: ImportedTerm, connection: Connection, client: ServiceClient? = nil,
        schoolClient: SchoolClient? = nil, status: String = "ok"
    ) throws {
        var result = Notebook(imported, connection: connection)
        if var old = notebook, !demo {
            guard !old.student.code.isEmpty, old.student.code == imported.student.code else {
                throw CampusError.invalid("为避免覆盖现有安排，请先退出当前课表再切换账号。")
            }
            _ = try old.merge(imported, primary: true, now: .now)
            old.connection = connection
            old.selectionPreview = nil
            old.selectionCheck = nil
            old.selectedID = old.semesterPinned ? old.primaryID : imported.term.id
            old.id = UUID()
            result = old
        }
        result.status = status
        try install(result, client: client, schoolClient: schoolClient)
        Task { await updateSummaries() }
    }
}
