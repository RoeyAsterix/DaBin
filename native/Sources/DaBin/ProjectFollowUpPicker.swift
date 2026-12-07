import SwiftUI

@MainActor struct ProjectFollowUpPicker: View {
    let state: AppState
    let task: Capture
    let project: String
    @Binding var selection: UUID?
    @State private var choosing = false
    @State private var query = ""
    var body: some View {
        Button {
            query = ""
            choosing = true
        } label: {
            Label(selection.flatMap { state.resumeItem($0, project: project)?.title } ??
                  (selection == nil ? "Link a follow-up task" : "Linked follow-up unavailable"), systemImage: "arrow.turn.down.right")
        }.buttonStyle(DaBinActionButtonStyle(compact: true)).accessibilityLabel("Choose follow-up task")
            .daBinPopover(isPresented: $choosing) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Follow-up task").font(.headline)
                    TextField("Find a task in this project", text: $query)
                    Button("No linked follow-up") { selection = nil; choosing = false }
                    let choices = state.activeCaptures.filter {
                        $0.id != task.id && $0.isTask && !$0.isCompleted && $0.projectName == project
                            && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
                    }
                    if choices.isEmpty { Text("No matching open tasks").foregroundStyle(.secondary) }
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(choices, id: \.id) { item in
                                Button(item.title) { selection = item.id; choosing = false }
                                    .buttonStyle(.plain).padding(.vertical, 3)
                            }
                        }
                    }.frame(maxHeight: 180)
                }.padding(14).frame(width: 280)
            }
    }
}
