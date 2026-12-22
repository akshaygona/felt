import PokerKit
import SwiftUI

/// Adds a session by hand, or changes one.
struct SessionForm: View {
    /// Nil while it is a new one.
    @State private var session: Session?
    private let original: SessionDraft
    @State private var draft: SessionDraft
    @State private var isAddingRebuy = false
    @State private var rebuy = ""
    @State private var isDeleting = false
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    init(session: Session) { self.init(session, SessionDraft(session)) }
    /// A new session that starts out like the last one.
    init(after last: Session?) { self.init(nil, SessionDraft(after: last)) }

    private init(_ session: Session?, _ draft: SessionDraft) {
        _session = State(initialValue: session)
        original = draft
        _draft = State(initialValue: draft)
    }

    var body: some View {
        let isRunning = session?.isRunning == true
        NavigationStack {
            Form {
                Group {
                    Section("What you put in") {
                        DollarRow(title: "Money in", text: $draft.moneyIn)
                        Button("Add a rebuy", systemImage: "plus") { rebuy = ""; isAddingRebuy = true }
                    }
                    if isRunning {
                        Text("This game is still running. End it in the Play tab to enter the money out.").foregroundStyle(Color.dim)
                    } else {
                        Section {
                            DollarRow(title: "Money out", text: $draft.moneyOut)
                        } header: {
                            Text("What you left with")
                        } footer: {
                            if let net = draft.net {
                                Text("Result \(net.signedMoney)").figure(.headline).foregroundStyle(net.tone).accessibilityLabel("You \(net.spokenResult)")
                            } else if draft.moneyOut.isEmpty {
                                Text("Type 0 if nothing was left.").foregroundStyle(Color.dim)
                            }
                        }
                    }
                    Section("When") {
                        DatePicker("Started", selection: $draft.start, in: ...Date.now)
                        if !isRunning {
                            DatePicker(Calendar.current.isDate(ended.wrappedValue, inSameDayAs: draft.start) ? "Ended" : "Ended, next day",
                                       selection: ended, displayedComponents: .hourAndMinute)
                            Stepper(value: $draft.length, in: 0...86_400, step: 900) {
                                LabeledContent("Length", value: draft.length < 60 ? "Not set"
                                    : Duration.seconds(draft.length).formatted(.units(allowed: [.hours, .minutes], width: .narrow)))
                            }
                        }
                    }
                    Section("Where") {
                        LabeledContent("Place") {
                            TextField("Place", text: $draft.title, prompt: Text("Kitchen table")).labelsHidden().multilineTextAlignment(.trailing)
                        }
                        if !isRunning {
                            DollarRow(title: "Small blind", text: $draft.smallBlind)
                            DollarRow(title: "Big blind", text: $draft.bigBlind)
                        }
                    }
                    Section("Notes") {
                        TextField("Notes", text: $draft.notes, prompt: Text("What you want to remember"), axis: .vertical).labelsHidden().lineLimit(3...10)
                    }
                    if session != nil {
                        Button("Delete session", role: .destructive) { isDeleting = true }.foregroundStyle(Color.bad)
                    }
                }
                .listRowBackground(Color.panel)
                .textCase(nil)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Color.page)
            .foregroundStyle(Color.ink)
            .navigationTitle(session == nil ? "Add a session" : "Edit session")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(draft.applied(to: session) == nil) }
            }
            .interactiveDismissDisabled(draft != original)
            .reportsProblems(of: store)
            .alert("Add a rebuy", isPresented: $isAddingRebuy) {
                TextField("Amount", text: $rebuy).decimalPad()
                Button("Cancel", role: .cancel) {}
                Button("Add") { draft.add(rebuy: rebuy) }
            } message: {
                Text("It is added to the money in.")
            }
            .confirmationDialog("Delete this session?", isPresented: $isDeleting, titleVisibility: .visible) {
                Button("Delete session", role: .destructive) {
                    if let session { store.delete(session) }
                    dismiss()
                }
            } message: {
                Text(session.map { $0.hands.isEmpty ? "Its result" : "Its result and \($0.hands.count.counted("recorded hand"))" }.map { "\($0) will be gone for good." } ?? "")
            }
        }
    }

    private var ended: Binding<Date> {
        Binding { draft.start + draft.length } set: { draft.length = end(after: draft.start, at: $0).timeIntervalSince(draft.start) }
    }

    private func save() {
        // The stored session can be newer than the one this form was opened with.
        guard let saved = draft.applied(to: store.sessions.first { $0.id == session?.id }) else { return }
        store.save(saved)
        session = saved
        // When the file could not be written the form stays, with everything that was typed.
        if store.problem == nil { dismiss() }
    }
}
