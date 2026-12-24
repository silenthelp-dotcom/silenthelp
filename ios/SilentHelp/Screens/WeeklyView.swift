import SwiftUI
import MessageUI

/// Weekly care: up to 3 goals, a Mon–Sun grid (tap cycles a day's mark), summary, note, share.
struct WeeklyView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var store = AppStore.shared
    @State private var newGoal = ""
    @State private var editing: String?
    @State private var editText = ""
    @State private var renameError = false
    @State private var showShareChoice = false
    @State private var composing = false
    @State private var sharing = false
    @FocusState private var focused: Bool

    private static let dayInitials = ["M", "T", "W", "T", "F", "S", "S"]
    private static let dayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    private var plan: WeeklyPlan { store.weekly }

    var body: some View {
        let today = plan.todayIndex()
        ScreenScaffold(title: "Weekly care") {
            Text("This week").kickerStyle().fadeUp(index: 0)
            Text("Small steps.\nOne day at a time.")
                .font(Theme.font(26, weight: .bold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .fadeUp(index: 1)

            goalsCard.fadeUp(index: 2)

            if !plan.goals.isEmpty {
                gridCard(today: today).fadeUp(index: 3)
                GlassCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Summary").kickerStyle()
                        Text(plan.summary()).lineLimit(1).minimumScaleFactor(0.7)
                            .font(Theme.font(16, weight: .medium)).foregroundStyle(.white)
                    }
                }
                .accessibilityElement(children: .combine)
                .fadeUp(index: 4)
            }

            Text("Note").kickerStyle().fadeUp(index: 5)
            GlassInput(text: Binding(get: { store.weekly.note },
                                     set: { store.weekly.note = $0; store.save() }),
                       placeholder: "How did the week feel?")
                .fadeUp(index: 5)

            PrimaryButton(title: "Share") { showShareChoice = true }
                .disabled(plan.goals.isEmpty)
                .opacity(plan.goals.isEmpty ? 0.5 : 1)
                .fadeUp(index: 6)
            Text("You choose who sees this. Nothing is shared until you tap send.")
                .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity).multilineTextAlignment(.center)
        }
        .onAppear { rollOver() }
        .onChange(of: scenePhase) { _, p in if p == .active { rollOver() } }
        .confirmationDialog("Share this week", isPresented: $showShareChoice, titleVisibility: .visible) {
            Button("Messages draft") {
                if MFMessageComposeViewController.canSendText() {
                    composing = true
                } else if let url = DraftCopy.smsURL(to: nil, body: plan.shareBody()) {
                    openURL(url)
                }
            }
            Button("Share sheet") { sharing = true }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $composing) {
            MessageComposeView(recipients: [], body: plan.shareBody()) { composing = false }
                .ignoresSafeArea()
        }
        .sheet(isPresented: $sharing) {
            ShareSheet(text: plan.shareBody()).presentationDetents([.medium, .large])
        }
    }

    private func rollOver() {
        let next = store.weekly.rolledOver()
        if next.weekStart != store.weekly.weekStart {
            store.weekly = next
            store.save()
        }
    }

    // MARK: Goals

    private var goalsCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Goals (up to 3)").kickerStyle()
                ForEach(plan.goals, id: \.self) { g in
                  VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 10) {
                        if editing == g {
                            TextField("", text: $editText)
                                .font(Theme.font(16)).foregroundStyle(.white)
                                .focused($focused)
                                .submitLabel(.done)
                                .onSubmit { commitRename(g) }
                            Button("Save") { commitRename(g) }
                                .font(Theme.font(14, weight: .medium)).foregroundStyle(Theme.blueText)
                        } else {
                            Text(g).font(Theme.font(16)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                editing = g; editText = g; renameError = false
                                DispatchQueue.main.async { focused = true }
                            } label: {
                                Image(systemName: "pencil").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Rename \(g)")
                            Button { store.weekly.removeGoal(g); store.save() } label: {
                                Image(systemName: "trash").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Delete \(g)")
                        }
                    }
                    .foregroundStyle(Theme.secondary)
                    .frame(minHeight: 44)
                    if editing == g && renameError {
                        Text("That name is empty or already used.")
                            .font(Theme.font(13)).foregroundStyle(Theme.urgent)
                    }
                  }
                }
                HStack(spacing: 10) {
                    TextField("", text: $newGoal,
                              prompt: Text(plan.canAddGoal ? "Add a goal" : "3 goals is plenty").foregroundStyle(Theme.secondary))
                        .font(Theme.font(16)).foregroundStyle(.white)
                        .submitLabel(.done)
                        .disabled(!plan.canAddGoal)
                        .onSubmit(addGoal)
                        .onChange(of: newGoal) { _, v in if v.count > 60 { newGoal = String(v.prefix(60)) } }
                    Button(action: addGoal) {
                        Image(systemName: "plus.circle.fill").font(.system(size: 24)).frame(width: 44, height: 44)
                    }
                    .foregroundStyle(Theme.blueText)
                    .disabled(!plan.canAddGoal || newGoal.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Add goal")
                }
                .frame(minHeight: 44)
            }
        }
    }

    private func addGoal() {
        guard store.weekly.addGoal(newGoal) else { return }
        newGoal = ""
        store.save()
    }

    private func commitRename(_ old: String) {
        guard store.weekly.renameGoal(old, to: editText) else { renameError = true; return }
        renameError = false
        editing = nil
        focused = false
        store.save()
    }

    // MARK: Grid

    private func gridCard(today: Int?) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    ForEach(0..<7, id: \.self) { d in
                        Text(Self.dayInitials[d])
                            .font(Theme.font(12, weight: .medium))
                            .foregroundStyle(d == today ? .white : Theme.kicker)
                            .frame(maxWidth: .infinity)
                    }
                }
                .accessibilityHidden(true)
                ForEach(plan.goals, id: \.self) { g in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(g).font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.secondary).lineLimit(1)
                        HStack(spacing: 6) {
                            ForEach(0..<7, id: \.self) { d in
                                cell(goal: g, day: d, isToday: d == today)
                            }
                        }
                    }
                }
            }
        }
    }

    private func cell(goal: String, day: Int, isToday: Bool) -> some View {
        let mark = plan.marksFor(goal)[day]
        return Button {
            store.weekly.cycle(goal: goal, day: day)
            store.save()
        } label: {
            MarkIcon(mark: mark)
                .frame(maxWidth: .infinity, minHeight: 44)
                .glassSurface(RoundedRectangle(cornerRadius: 12, style: .continuous), selected: isToday)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(goal), \(Self.dayNames[day]): \(mark.spoken)")
        .accessibilityHint("Double tap to change")
        .accessibilityAddTraits(isToday ? .isSelected : [])
    }
}

struct MarkIcon: View {
    let mark: DayMark

    var body: some View {
        switch mark {
        case .done:
            Image(systemName: "checkmark").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.blue)
        case .partial:
            Image(systemName: "circle.lefthalf.filled").font(.system(size: 16, weight: .medium)).foregroundStyle(.white)
        case .missed:
            Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.urgent)
        case .unknown:
            Text("?").font(Theme.font(16, weight: .medium)).foregroundStyle(Theme.secondary)
        }
    }
}

/// System share sheet via ShareLink: the user picks the destination.
struct ShareSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 16) {
                Text(text)
                    .font(Theme.font(14)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .glassSurface(RoundedRectangle(cornerRadius: 20, style: .continuous))
                ShareLink(item: text) {
                    Text("Share…").font(Theme.font(16, weight: .medium)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Theme.blue, in: Capsule())
                }
                Button("Close") { dismiss() }.foregroundStyle(Theme.secondary)
            }
            .padding(24)
        }
        .preferredColorScheme(.dark)
    }
}
