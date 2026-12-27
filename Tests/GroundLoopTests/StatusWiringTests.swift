import Foundation
import Testing
@testable import GroundLoop

@Test func connectingMarksTheContactPairedWithoutDuplicating() throws {
    var book = FriendBook()
    let id = UUID()
    book.contacts = [.init(id: id, alias: "Alex", reply: nil)]
    try book.connect(.init(id: id, alias: "Other name", reply: nil))
    #expect(book.contacts.map(\.alias) == ["Other name"] || book.contacts.map(\.alias) == ["Alex"])
    #expect(book.contacts.map(\.paired) == [true])
}

@Test func fastRefreshOnlyWhenEnabledChosenAndSlowerThanFiveMinutes() {
    let account = UUID()
    var snapshot = StatusSnapshot()
    var peer = PeerSyncState()
    peer.selection = ShareSelection(accounts: [.claude: AccountShare(accountID: account, windows: [.weekly])],
                                    fiveMinuteRefresh: true)
    snapshot.peers[UUID()] = peer
    for interval in [900, 1800, 3600] {
        #expect(RefreshPolicy.fastAccounts(enabled: true, configured: interval, snapshot: snapshot) == [account])
        #expect(RefreshPolicy.fastAccounts(enabled: false, configured: interval, snapshot: snapshot).isEmpty)
    }
    #expect(RefreshPolicy.fastAccounts(enabled: true, configured: 300, snapshot: snapshot).isEmpty)
    #expect(RefreshPolicy.fastAccounts(enabled: true, configured: 900, snapshot: StatusSnapshot()).isEmpty)
}
