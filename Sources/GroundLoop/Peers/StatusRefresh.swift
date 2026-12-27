import Foundation

extension RefreshPolicy {
    /// Accounts that need the extra five-minute refresh. Empty whenever the feature is off
    /// or the normal interval is already that short, so the usual timer stays in charge.
    public static func fastAccounts(enabled: Bool, configured: Int, snapshot: StatusSnapshot) -> Set<UUID> {
        guard enabled, configured > fast else { return [] }
        let chosen = snapshot.peers.values.compactMap(\.selection).filter(\.fiveMinuteRefresh)
        return Set(chosen.flatMap { $0.accounts.values.filter { !$0.windows.isEmpty }.map(\.accountID) })
    }
}
