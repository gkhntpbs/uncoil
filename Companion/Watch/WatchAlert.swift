import SwiftUI
import WatchKit

/// The full-screen card an event comes up as while Uncoil is on screen.
///
/// The newest event is shown, with how many more are waiting under it; each
/// Dismiss brings up the next. What can be done about the event is on the card
/// itself: Allow… and Deny for a permission request this watch may answer
/// (Allow asks once more, as everywhere), the Mac's preset replies for a
/// session waiting for input, and Open for the events page. In Always On the
/// card stays, dimmed, and its buttons are hidden until the wrist comes up.
struct WatchAlertCard: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var dimmed
    let event: CompanionEvent
    /// The request Allow was tapped on, held from the tap.
    @State private var confirming: CompanionPermissionTarget?

    private var tint: Color { WatchTheme.color(for: event.kind) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                header
                Text(event.kind.headline)
                    .font(.headline)
                    .foregroundStyle(dimmed ? WatchTheme.textDim : WatchTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch.alert.headline")
                Text(event.detailLine)
                    .font(.footnote)
                    .foregroundStyle(dimmed ? WatchTheme.textDim : WatchTheme.text.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                if let summary = target?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption2)
                        .foregroundStyle(WatchTheme.textDim)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !dimmed {
                    actions
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
        }
        .scrollIndicators(.hidden)
        .background(
            LinearGradient(colors: [tint.opacity(dimmed ? 0.08 : 0.28), WatchTheme.background],
                           startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
        )
        .confirmationDialog(
            "Allow this request?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            Button("Allow") {
                if let held = confirming { Task { await answer(held, .allow) } }
                confirming = nil
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: {
            Text(confirming?.confirmation(session: event.detailLine) ?? "The agent goes ahead once.")
        }
        .accessibilityIdentifier("watch.alert")
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: event.kind.symbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint.opacity(dimmed ? 0.6 : 1))
            TimelineView(.everyMinute) { context in
                Text(WatchTime.ago(event.ts, now: context.date))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(WatchTheme.textDim)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            if model.alerts.moreCount > 0 {
                Text("+\(model.alerts.moreCount) more")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(dimmed ? WatchTheme.textDim : WatchTheme.highlight)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel("\(model.alerts.moreCount) more waiting")
            }
        }
    }

    /// The request this card answers: bound when the event arrived.
    private var target: CompanionPermissionTarget? {
        guard event.kind == .permission, model.offers(CompanionWire.capabilityPermissions) else { return nil }
        return model.alertTargets[event.id]
    }

    /// The session's attention item, while it is still waiting.
    private var pendingItem: CompanionAttentionItem? {
        event.sessionID.flatMap(model.pending)
    }

    private var presets: [CompanionQuickReplyPreset] {
        guard event.kind == .input, pendingItem?.canReply == true,
              model.offers(CompanionWire.capabilityQuickReplies) else { return [] }
        return model.status?.quickReplies ?? []
    }

    private var feedback: CompanionActionFeedback? {
        event.sessionID.flatMap { model.feedback[$0] }
    }

    private var busy: Bool { feedback == .working }

    @ViewBuilder
    private var actions: some View {
        VStack(spacing: 5) {
            if let feedback {
                WatchFeedbackLine(feedback: feedback)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let target, pendingItem?.requestID == target.requestID {
                HStack(spacing: 5) {
                    Button(role: .destructive) {
                        Task { await answer(target, .deny) }
                    } label: {
                        Text("Deny").frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("watch.alert.deny")
                    Button {
                        confirming = target
                    } label: {
                        Text("Allow…").frame(maxWidth: .infinity)
                    }
                    .tint(WatchTheme.ok)
                    .accessibilityIdentifier("watch.alert.allow")
                }
                .buttonStyle(.bordered)
                .disabled(busy)
            } else if event.kind == .permission, target == nil, pendingItem != nil {
                Label("Answer on the Mac", systemImage: "desktopcomputer")
                    .font(.caption2)
                    .foregroundStyle(WatchTheme.textDim)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(presets) { preset in
                Button {
                    Task { await reply(preset) }
                } label: {
                    Text(preset.text)
                        .font(.footnote)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(busy)
            }
            HStack(spacing: 5) {
                Button {
                    model.openFromAlert()
                } label: {
                    Text("Open").frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("watch.alert.open")
                Button {
                    model.dismissAlert()
                } label: {
                    Text(model.alerts.moreCount > 0 ? "Next" : "Dismiss").frame(maxWidth: .infinity)
                }
                .tint(WatchTheme.highlight)
                .accessibilityIdentifier("watch.alert.dismiss")
            }
            .buttonStyle(.bordered)
            if model.alerts.moreCount > 0 {
                Button("Dismiss All") { model.dismissAllAlerts() }
                    .font(.footnote)
                    .buttonStyle(.plain)
                    .foregroundStyle(WatchTheme.textDim)
                    .padding(.top, 2)
                    .accessibilityIdentifier("watch.alert.dismissAll")
            }
        }
    }

    private func answer(_ target: CompanionPermissionTarget, _ decision: CompanionPermissionDecision) async {
        await model.answer(target, decision: decision)
        await closeIfDone()
    }

    private func reply(_ preset: CompanionQuickReplyPreset) async {
        guard let sessionID = event.sessionID else { return }
        await model.reply(sessionID: sessionID, preset: preset)
        await closeIfDone()
    }

    /// A sent answer leaves the card a moment later, so the result is read.
    private func closeIfDone() async {
        guard case .done = feedback else { return }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if model.alerts.current?.id == event.id { model.dismissAlert() }
    }
}
