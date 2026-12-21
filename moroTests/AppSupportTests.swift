import Foundation
import Testing
@testable import moro

@Suite(.serialized) @MainActor
struct AppSupportTests {
    @Test func feedbackCreatesIndependentEditableDraftsWithoutPersonalDiagnostics() {
        let first = MoroFeedbackDraft.make(accountID: "account-a", sessionID: "session-a")
        #expect(first.sessionID == "session-a")
        let second = MoroFeedbackDraft.make(accountID: "account-a")
        #expect(first.id != second.id)
        #expect(first.category == .manual && first.payload.visibility == .public)
        #expect(MoroFeedbackDraft.author == "@\(MoroBrand.officialMastodonAcct)")
        #expect(first.payload.content == "@moro@m.somincola.org #Moro\n\n")
        #expect(!first.payload.content.contains("account-a"))
        #expect(first.payload.mediaAttachments.isEmpty && !first.payload.isSchedulingEnabled)
    }
}
