import SwiftUI

/// Who to chase, answer or meet, soonest first.
struct ToDoView: View {
    @EnvironmentObject private var store: Store
    @State private var selection: String?

    var body: some View {
        let waiting = store.people.filter { $0.nextStep != nil }
            .sorted { ($0.nextStep?.due ?? .distantFuture) < ($1.nextStep?.due ?? .distantFuture) }
        let now = Date()
        VStack(spacing: 0) {
            if waiting.isEmpty {
                Text("Nothing to do. Next steps appear here once you capture invitations, connections or conversations.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    section("Due now", waiting.filter { ($0.nextStep?.due ?? now) <= now }, showDate: false)
                    section("Coming up", waiting.filter { ($0.nextStep?.due ?? now) > now }, showDate: true)
                }
            }
            if let person = store.people.first(where: { $0.id == selection }) {
                Divider()
                PersonDetail(person: person).id(person.id).frame(height: 290)
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ people: [Person], showDate: Bool) -> some View {
        if !people.isEmpty {
            Section("\(title) (\(people.count))") {
                ForEach(people) { person in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(person.name).fontWeight(.medium)
                            Text([person.title, person.industry].filter { !$0.isEmpty }.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(person.nextStep?.text ?? "")
                        if showDate, let due = person.nextStep?.due {
                            Text(due.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                    .tag(person.id)
                }
            }
        }
    }
}
