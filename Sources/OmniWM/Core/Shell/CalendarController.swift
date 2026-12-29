// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import EventKit

@MainActor
final class CalendarController {
    private static let notifications: [Notification.Name] = [
        .EKEventStoreChanged,
        .NSCalendarDayChanged,
        .NSSystemClockDidChange,
        .NSSystemTimeZoneDidChange,
        NSLocale.currentLocaleDidChangeNotification
    ]

    private let reader: CalendarReader
    private var listening = false
    private var remindersListening = false
    private var remindersVersion = 0
    private var remindersTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var remindersActionError: String?
    private var hiddenCalendars: Set<String> = []
    private var monthOffset = 0
    private var version = 0
    private var observers: [NSObjectProtocol] = []
    private var links: [String: URL] = [:]
    private(set) var calendar: ShellCalendar?
    var onChange: (@MainActor (ShellCalendar?) -> Void)?
    private(set) var reminders: ShellReminders?
    private(set) var selectedDay: String?
    var onRemindersChange: (@MainActor (ShellReminders?) -> Void)?

    init(reader: CalendarReader = CalendarReader()) {
        self.reader = reader
    }

    isolated deinit {
        refreshTask?.cancel()
        refreshTask = nil
        remindersTask?.cancel()
        remindersTask = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    func setListening(_ listening: Bool) {
        guard self.listening != listening else { return }
        self.listening = listening
        if !listening {
            version += 1
            refreshTask?.cancel()
            refreshTask = nil
            monthOffset = 0
            links = [:]
            publish(nil)
        }
        updateListening()
        if listening { refresh() }
    }

    func setRemindersListening(_ listening: Bool) {
        guard remindersListening != listening else { return }
        remindersListening = listening
        if !listening {
            remindersVersion += 1
            remindersTask?.cancel()
            publishReminders(nil)
        }
        updateListening()
        if listening { refreshReminders() }
    }

    func perform(_ command: ShellRemindersCommand) {
        let selectedDay = selectedDay
        Task { [reader] in
            let result: ShellReminderResult
            switch command {
            case .authorize:
                result = await reader.requestReminderAccess()
            case let .complete(id):
                result = await reader.completeReminder(id)
            case let .add(text):
                result = await reader.addReminder(text, selectedDay: selectedDay, now: Date())
            case .settings:
                openPrivacySettings("Privacy_Reminders")
                return
            }
            remindersActionError = result.error
            if let error = result.error { Log.shell.error("Reminders action failed: \(error)") }
            if var snapshot = reminders {
                snapshot.error = result.error
                publishReminders(snapshot)
            }
            refreshReminders()
            refresh()
        }
    }

    private func updateListening() {
        guard listening || remindersListening else {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            return
        }
        guard observers.isEmpty else { return }
        observers = Self.notifications.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                    self?.refreshReminders()
                }
            }
        }
    }

    private func refreshReminders() {
        guard remindersListening else { return }
        remindersVersion += 1
        startRemindersRead()
    }

    private func startRemindersRead() {
        guard remindersListening, remindersTask == nil else { return }
        let version = remindersVersion
        remindersTask = Task { [reader] in
            var snapshot = await reader.readReminders()
            let cancelled = Task.isCancelled
            remindersTask = nil
            guard remindersListening else { return }
            if cancelled || version != remindersVersion {
                startRemindersRead()
                return
            }
            if snapshot.error == nil { snapshot.error = remindersActionError }
            publishReminders(snapshot)
        }
    }

    private func publishReminders(_ reminders: ShellReminders?) {
        guard reminders != self.reminders else { return }
        self.reminders = reminders
        onRemindersChange?(reminders)
    }

    func setHiddenCalendars(_ ids: Set<String>) {
        guard ids != hiddenCalendars else { return }
        hiddenCalendars = ids
        refresh()
    }

    func calendarChoices() async -> CalendarChoices {
        await reader.calendarChoices()
    }

    func requestCalendarAccess() async {
        await reader.requestAccess()
        refresh()
    }

    private func openPrivacySettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func perform(_ command: ShellCalendarCommand) {
        switch command {
        case .authorize:
            Task { await requestCalendarAccess() }
        case .settings:
            openPrivacySettings("Privacy_Calendars")
        case let .open(event):
            if let event, let url = links[event] {
                NSWorkspace.shared.open(url)
            } else if let calendar = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
                NSWorkspace.shared.openApplication(at: calendar, configuration: NSWorkspace.OpenConfiguration())
            }
        case let .month(delta):
            monthOffset = delta == 0 ? 0 : monthOffset + delta
            if delta == 0 { selectedDay = nil }
            refresh()
        case let .day(day):
            guard ShellCalendarDay(day) != nil else { return }
            selectedDay = day
            monthOffset = 0
            refresh()
        }
    }

    private func refresh() {
        guard listening else { return }
        version += 1
        refreshTask?.cancel()
        let version = version
        let offset = monthOffset
        let selectedDay = selectedDay
        refreshTask = Task { [reader, hiddenCalendars] in
            var reading = await reader.read(
                monthOffset: offset, now: Date(), selectedDay: selectedDay, hiddenCalendars: hiddenCalendars
            )
            guard !Task.isCancelled, version == self.version, self.listening else { return }
            self.refreshTask = nil
            if reading.calendar.reminders?.error == nil { reading.calendar.reminders?.error = remindersActionError }
            self.links = reading.links
            self.publish(reading.calendar)
        }
    }

    private func publish(_ calendar: ShellCalendar?) {
        guard calendar != self.calendar else { return }
        self.calendar = calendar
        onChange?(calendar)
    }
}
