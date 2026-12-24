import SwiftUI
import UIKit
import UserNotifications
import SilentHelpCore

struct DashboardView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    /// nil until read; refreshed on every foreground.
    @State private var notifStatus: UNAuthorizationStatus?
    private var store: AppStore { AppStore.shared }

    private struct Tile: Identifiable {
        let id: String; let icon: String; let route: Route
    }
    private let tiles = [
        Tile(id: "Voice agent", icon: "waveform", route: .voice),
        Tile(id: "Help a Friend", icon: "person.2.fill", route: .helper),
        Tile(id: "Check text", icon: "text.bubble.fill", route: .check),
        Tile(id: "Find care", icon: "cross.case.fill", route: .care),
        Tile(id: "Weekly care", icon: "calendar", route: .weekly),
        Tile(id: "Wearables", icon: "applewatch", route: .wearables),
    ]

    var body: some View {
        let now = Date()
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        let week = store.events.filter { $0.date >= weekAgo }
        let checkIns = week.filter { $0.source != .friend }.count
        let friendAlerts = MomentEvent.friendAlerts(store.events, now: now)
        let missed = IncomingItem.missed(Array(store.pendingIncoming.values))
        let alertsOff = notifStatus.map { $0 != .authorized && $0 != .provisional && $0 != .ephemeral } ?? false
        let days = Set(week.map { Calendar.current.startOfDay(for: $0.date) }).count
        let battery = Battery.compute(events: store.events, weeklyRatio: store.weekly.completionRatio, sleepAvgHours: averageSleep(store.wearables.filter { $0.date >= now.addingTimeInterval(-8 * 86400) }), now: now)
        let lastRun = store.settings.lastIntentRun
        let stale = lastRun == nil || now.timeIntervalSince(lastRun!) > 7 * 86400

        ZStack {
            Backdrop()
            VStack(spacing: 0) {
                TopBar(title: "SilentHelp", onMenu: { router.path.append(.settings) })
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(greeting)
                            .font(Theme.font(28, weight: .bold)).foregroundStyle(.white)
                            .fadeUp(index: 0)
                        if let err = store.loadError {
                            Text(err)
                                .font(Theme.font(13)).foregroundStyle(Theme.urgent)
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous), tint: Theme.urgent)
                                .fadeUp(index: 1)
                        }
                        if alertsOff {
                            Button {
                                if let u = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(u) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "bell.slash.fill").foregroundStyle(Theme.urgent)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Alerts are off — SilentHelp can't tell you when a friend needs help")
                                            .font(Theme.font(13, weight: .medium)).foregroundStyle(.white)
                                        Text("Turn on in Settings").font(Theme.font(12)).foregroundStyle(Theme.blueText)
                                    }
                                    .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                }
                                .padding(12)
                                .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous), tint: Theme.urgent)
                            }
                            .buttonStyle(.plain).fadeUp(index: 1)
                        }
                        if !missed.isEmpty {
                            GlassCard(selected: missed.contains { $0.alert == .urgent }) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Friends who may need you").kickerStyle()
                                    ForEach(missed, id: \.id) { item in
                                        Button { router.path.append(.incoming(item.id)) } label: { missedRow(item, now: now) }
                                            .buttonStyle(.plain)
                                    }
                                }
                            }
                            .fadeUp(index: 1)
                        }
                        if stale {
                            Button { router.path.append(.setup) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "bolt.horizontal.circle").foregroundStyle(Theme.blueText)
                                    Text(lastRun == nil ? "Finish setting up automatic checks" : "Automatic checks haven't run in over a week. Check your setup.")
                                        .font(Theme.font(13)).foregroundStyle(.white)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                }
                                .padding(12)
                                .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .buttonStyle(.plain).fadeUp(index: 1)
                        }
                        GlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Mental battery · 7 days").kickerStyle()
                                Text("\(battery.value)%")
                                    .font(Theme.font(44, weight: .bold)).foregroundStyle(.white)
                                ProgressView(value: Double(battery.value), total: 100).tint(Theme.blue)
                                if !battery.sources.isEmpty {
                                    HStack(spacing: 6) { ForEach(battery.sources, id: \.self) { GlassPill(text: $0) } }
                                }
                                Text("A rough estimate from this week, not a diagnosis.")
                                    .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                            }
                        }
                        .fadeUp(index: 2)
                        GlassCard {
                            VStack(alignment: .leading, spacing: 12) {
                            Text("This week").kickerStyle()
                            HStack(alignment: .top, spacing: 8) {
                                metric("\(checkIns)", "Checks")
                                metric("\(friendAlerts)", "Friend alerts")
                                metric("\(days)", "Days this week")
                            }
                            }
                        }
                        .fadeUp(index: 3)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(tiles) { t in
                                Button { router.path.append(t.route) } label: {
                                    VStack(alignment: .leading, spacing: 14) {
                                        Image(systemName: t.icon)
                                            .font(.system(size: 22, weight: .medium)).foregroundStyle(Theme.blueText)
                                        Text(t.id).font(Theme.font(16, weight: .medium)).foregroundStyle(.white)
                                    }
                                    .padding(18)
                                    .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
                                    .glassSurface(RoundedRectangle(cornerRadius: 24, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .fadeUp(index: 4)
                    }
                    .padding(.horizontal, Theme.sidePadding)
                    .padding(.bottom, 40)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            notifStatus = await Notifier.authorizationStatus()
        }
    }

    /// Never shows the message text: name (or "A friend"), level pill, time.
    private func missedRow(_ item: IncomingItem, now: Date) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(NotificationCopy.name(item.sender))
                    .font(Theme.font(15, weight: .medium)).foregroundStyle(.white)
                HStack(spacing: 8) {
                    switch item.alert {
                    case .urgent: GlassPill(text: "SERIOUS · URGENT", tint: Theme.urgent)
                    case .gentle: GlassPill(text: "Might be struggling")
                    case .checkIn, .none: GlassPill(text: "Worth a check-in")
                    }
                    Text(item.created.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                        .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.secondary)
        }
        .contentShape(Rectangle())
    }

    private var greeting: String {
        let n = store.settings.userName?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? "Hi there" : "Hi, \(n)"
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(Theme.font(26, weight: .bold)).foregroundStyle(.white)
            Text(label).font(Theme.font(11)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
