import Foundation

// The watch's usage report and attention snapshot, mapped into what its
// complications may show. Compiled into the watch app and the Mac's unit
// suite (not the widget extension, which only reads the result).
//
// Privacy, on top of what the Mac already redacts and filters: accounts hidden
// on the watch never reach the App Group; with "Hide names in widgets" an
// account is named by its provider only and its plan is not written; and only
// counts of what waits — never a session or project title — are written.

enum CompanionWidgetSnapshotBuilder {
    static func build(
        usage: CompanionUsageReport?,
        status: CompanionStatus?,
        layout: CompanionWatchHomeLayout,
        hideNames: Bool,
        macReachable: Bool,
        now: Date
    ) -> CompanionWidgetSnapshot {
        let accounts = layout.visibleAccounts(usage?.accounts ?? []).map { account in
            let window = account.unavailable == nil ? account.tightestWindow : nil
            return CompanionWidgetSnapshot.Ring(
                id: account.id,
                label: hideNames ? account.providerName : account.displayName,
                provider: account.provider,
                providerName: account.providerName,
                remainingPercent: window.map { Int($0.remainingPercent.rounded()) },
                resetsAt: window?.resetsAt,
                limitReached: account.limitReached,
                stale: account.stale
            )
        }
        var counts = CompanionWidgetSnapshot.Counts()
        if let status {
            let done = Set(status.doneSessionIDs ?? [])
            counts.permission = status.attention.filter { $0.kind == .permission }.count
            counts.input = status.attention.filter { $0.kind == .input && !done.contains($0.sessionID) }.count
            counts.done = done.count
        }
        return CompanionWidgetSnapshot(generatedAt: now, macReachable: macReachable, accounts: accounts, attention: counts)
    }
}
