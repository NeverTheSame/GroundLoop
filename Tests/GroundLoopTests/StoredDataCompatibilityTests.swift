import Foundation
import Testing
@testable import GroundLoop

// Captured from f993d48, before FriendBook and UsageMetric changed. Synthetic values only.
private let storedBook = #"{"identity":"A3BEAD38-124E-4F3E-ABFC-2C0AE1231A8A","accepted":[],"pending":[],"contacts":[{"id":"B1B7F52F-05A9-40E7-A7CB-175B93CE8DA9","alias":"Alex"},{"id":"1C9F567D-540B-4FD9-88B9-B03450308866","alias":"Sam","paired":true}],"joining":{"reply":"OupRDcY9iZfsprN77hGoXC1ThlVs0RmgUn6lVtbGLYiV0cjV\/+ZIdxAWckFwDeCCwAi252Df1cRd1YKqkmpmM4jUi\/hrJicjcO8J3S8cKlp6Ew627FQ=","claim":"a8d06df0c231c049cd5084b380823eab7c88a83632acfa9099914b1bfd5f133b","ticket":{"key":"jLgSoLNhgk9GI9MkDwUcrPeRUjoF\/9VFAZwrKgCQyMo="}},"remote":[{"owner":"1a11fd353ef249e1e31562fd1016622e173ced80930f5a105c9c92c600018198","invite":"dmYrBfIaQNpbfFI7lUwk4yRGk9pscsGOmCQqdI3UATBg\/fK7Lii5wbOGrjiqPPI1zCfklZ8mk9kBOcjzAu9i580FdN5QvEwBWfa+6K94yDK0AlU6zd0=","ticket":{"key":"4famx1H2EllgWx98Q4AZCOuRqYmFpkgF97c14mqmkAM="},"expires":820079200}]}"#

@Test func storedFriendBookStillLoads() throws {
    let book = try JSONDecoder().decode(FriendBook.self, from: Data(storedBook.utf8))
    #expect(book.contacts.map(\.alias) == ["Alex", "Sam"])
    #expect(book.contacts.map(\.paired) == [nil, true])
    #expect(book.invitations.count == 1)
    #expect(book.joining != nil)
    let again = try JSONDecoder().decode(FriendBook.self, from: JSONEncoder().encode(book))
    #expect(again.contacts.map(\.id) == book.contacts.map(\.id))
}

@Test func storedUsageMetricsStillDecodeWithoutAWindow() throws {
    let text = #"[{"usedPercent":43,"label":"Weekly","period":{"resetsAt":819992800,"label":"7 days","durationMs":604800000},"format":{"percent":{}}},{"usedPercent":33.8,"label":"Monthly spend","format":{"dollars":{"limit":250,"used":84.49}}}]"#
    let metrics = try JSONDecoder().decode([UsageMetric].self, from: Data(text.utf8))
    #expect(metrics.map(\.label) == ["Weekly", "Monthly spend"])
    #expect(metrics.allSatisfy { $0.window == nil })
}
