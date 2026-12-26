//
//  CalendarChoices.swift
//  boringNotch
//
//  刘海里显示哪些日历和提醒事项列表。平时收成一行，点开再勾。
//

import SwiftUI

struct CalendarChoices: View {
    @ObservedObject private var manager = CalendarManager.shared
    @State var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(manager.eventCalendars + manager.reminderLists, id: \.id) { calendar in
                Toggle(isOn: Binding(
                    get: { manager.getCalendarSelected(calendar) },
                    set: { isOn in Task { await manager.setCalendarSelected(calendar, isSelected: isOn) } }
                )) {
                    HStack(spacing: 8) {
                        Circle().fill(Color(nsColor: calendar.color)).frame(width: 9, height: 9).accessibilityHidden(true)
                        Text(verbatim: calendar.title)
                        // 有同名的才写是哪个账户的，好分清。
                        if Self.repeatedTitles(in: manager.allCalendars).contains(calendar.title) {
                            Text(verbatim: calendar.account).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } label: {
            Text(verbatim: "显示哪些日历和列表")
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation { isExpanded.toggle() } }
        }
        .task { await manager.reloadCalendarAndReminderLists() }
    }

    static func repeatedTitles(in calendars: [CalendarModel]) -> Set<String> {
        Set(Dictionary(grouping: calendars, by: \.title).filter { $0.value.count > 1 }.keys)
    }
}
