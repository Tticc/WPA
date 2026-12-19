import Foundation
#if canImport(AlarmKit)
import AlarmKit
import SwiftUI

@available(iOS 26.0, *)
private struct AgentAlarmKitMetadata: AlarmMetadata {
    var label: String
}
#endif

/// 系统 AlarmKit 驱动（严守单 App ID 红线：不使用 Widget Extension / Live Activity 倒计时模式）。
final class SystemAgentAlarmBackend: AgentAlarmBackend, @unchecked Sendable {
    static let shared = SystemAgentAlarmBackend()

    private let metadataStore: AgentAlarmMetadataStore

    init(metadataStore: AgentAlarmMetadataStore = AgentAlarmMetadataStore()) {
        self.metadataStore = metadataStore
    }

    func listAlarms() async throws -> [AgentAlarmRecord] {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            try await ensureAuthorized()
            let activeAlarms: [Alarm]
            do {
                activeAlarms = try AlarmManager.shared.alarms
            } catch {
                throw AgentAlarmError.systemFailure(error.localizedDescription)
            }
            let activeIDs = Set(activeAlarms.map(\.id))
            metadataStore.prune(keeping: activeIDs)
            return activeAlarms.map { makeRecord(from: $0) }
        }
        #endif
        throw AgentAlarmError.unsupportedOS
    }

    func scheduleAlarm(_ request: AgentAlarmCreateRequest, now: Date) async throws -> AgentAlarmRecord {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            try await ensureAuthorized()
            let alert: AlarmPresentation.Alert
            if #available(iOS 26.1, *) {
                alert = AlarmPresentation.Alert(
                    title: LocalizedStringResource(stringLiteral: request.label)
                )
            } else {
                alert = AlarmPresentation.Alert(
                    title: LocalizedStringResource(stringLiteral: request.label),
                    stopButton: AlarmButton(
                        text: "停止",
                        textColor: .white,
                        systemImageName: "stop.fill"
                    )
                )
            }
            let presentation = AlarmPresentation(alert: alert)
            let attributes = AlarmAttributes<AgentAlarmKitMetadata>(
                presentation: presentation,
                metadata: AgentAlarmKitMetadata(label: request.label),
                tintColor: .accentColor
            )
            let schedule = Self.makeAlarmSchedule(from: request.schedule)
            let configuration = AlarmManager.AlarmConfiguration<AgentAlarmKitMetadata>.alarm(
                schedule: schedule,
                attributes: attributes
            )
            let id = UUID()
            let scheduled: Alarm
            do {
                scheduled = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
            } catch {
                throw AgentAlarmError.systemFailure(error.localizedDescription)
            }
            metadataStore.save(id: scheduled.id, label: request.label, createdAt: now)
            return AgentAlarmRecord(
                id: scheduled.id,
                label: request.label,
                schedule: Self.convertSchedule(scheduled.schedule) ?? request.schedule,
                stateText: Self.stateText(for: scheduled.state),
                createdAt: now
            )
        }
        #endif
        throw AgentAlarmError.unsupportedOS
    }

    func cancelAlarm(id: UUID) async throws -> AgentAlarmRecord? {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            try await ensureAuthorized()
            let activeAlarms: [Alarm]
            do {
                activeAlarms = try AlarmManager.shared.alarms
            } catch {
                throw AgentAlarmError.systemFailure(error.localizedDescription)
            }
            guard let matched = activeAlarms.first(where: { $0.id == id }) else {
                metadataStore.remove(id: id)
                throw AgentAlarmError.alarmNotFound(id)
            }
            let record = makeRecord(from: matched)
            do {
                try AlarmManager.shared.cancel(id: id)
            } catch {
                if matched.state == .alerting {
                    do {
                        try AlarmManager.shared.stop(id: id)
                    } catch let stopError {
                        throw AgentAlarmError.systemFailure(stopError.localizedDescription)
                    }
                } else {
                    throw AgentAlarmError.systemFailure(error.localizedDescription)
                }
            }
            metadataStore.remove(id: id)
            return record
        }
        #endif
        throw AgentAlarmError.unsupportedOS
    }

    #if canImport(AlarmKit)
    @available(iOS 26.0, *)
    private func ensureAuthorized() async throws {
        let manager = AlarmManager.shared
        switch manager.authorizationState {
        case .authorized:
            return
        case .notDetermined:
            let state: AlarmManager.AuthorizationState
            do {
                state = try await manager.requestAuthorization()
            } catch {
                throw AgentAlarmError.systemFailure(error.localizedDescription)
            }
            guard state == .authorized else {
                throw AgentAlarmError.permissionDenied
            }
        case .denied:
            throw AgentAlarmError.permissionDenied
        @unknown default:
            throw AgentAlarmError.permissionDenied
        }
    }

    @available(iOS 26.0, *)
    private func makeRecord(from alarm: Alarm) -> AgentAlarmRecord {
        let meta = metadataStore.entry(for: alarm.id)
        return AgentAlarmRecord(
            id: alarm.id,
            label: meta?.label ?? AgentAlarmRequestParser.defaultLabel,
            schedule: Self.convertSchedule(alarm.schedule),
            stateText: Self.stateText(for: alarm.state),
            createdAt: meta?.createdAt
        )
    }

    @available(iOS 26.0, *)
    private static func makeAlarmSchedule(from spec: AgentAlarmScheduleSpec) -> Alarm.Schedule {
        switch spec {
        case .fixed(let date):
            return .fixed(date)
        case .relative(let hour, let minute, let weekdays):
            let time = Alarm.Schedule.Relative.Time(hour: hour, minute: minute)
            let recurrence: Alarm.Schedule.Relative.Recurrence = weekdays.isEmpty
                ? .never
                : .weekly(weekdays.map(Self.toLocaleWeekday))
            return .relative(Alarm.Schedule.Relative(time: time, repeats: recurrence))
        }
    }

    @available(iOS 26.0, *)
    private static func convertSchedule(_ schedule: Alarm.Schedule?) -> AgentAlarmScheduleSpec? {
        guard let schedule else { return nil }
        switch schedule {
        case .fixed(let date):
            return .fixed(date)
        case .relative(let rel):
            let weekdays: [AgentAlarmWeekday]
            switch rel.repeats {
            case .never:
                weekdays = []
            case .weekly(let days):
                weekdays = days.compactMap(Self.fromLocaleWeekday).sorted { $0.sortOrder < $1.sortOrder }
            @unknown default:
                weekdays = []
            }
            return .relative(hour: rel.time.hour, minute: rel.time.minute, weekdays: weekdays)
        @unknown default:
            return nil
        }
    }

    @available(iOS 26.0, *)
    private static func stateText(for state: Alarm.State) -> String {
        switch state {
        case .scheduled:
            return "已调度"
        case .countdown:
            return "倒计时中"
        case .paused:
            return "已暂停"
        case .alerting:
            return "响铃中"
        @unknown default:
            return "未知状态"
        }
    }

    private static func toLocaleWeekday(_ day: AgentAlarmWeekday) -> Locale.Weekday {
        switch day {
        case .monday: return .monday
        case .tuesday: return .tuesday
        case .wednesday: return .wednesday
        case .thursday: return .thursday
        case .friday: return .friday
        case .saturday: return .saturday
        case .sunday: return .sunday
        }
    }

    private static func fromLocaleWeekday(_ day: Locale.Weekday) -> AgentAlarmWeekday? {
        switch day {
        case .monday: return .monday
        case .tuesday: return .tuesday
        case .wednesday: return .wednesday
        case .thursday: return .thursday
        case .friday: return .friday
        case .saturday: return .saturday
        case .sunday: return .sunday
        @unknown default: return nil
        }
    }
    #endif
}
