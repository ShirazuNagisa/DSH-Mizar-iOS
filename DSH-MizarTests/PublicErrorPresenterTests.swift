import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
struct PublicErrorPresenterTests {
    @Test("technical error text falls back to localised copy and is omitted from the public line")
    func technicalTextFallsBack() throws {
        let fallback = "The preview could not be loaded. Try again."
        let result = PublicErrorPresenter.message(
            from: "Error Domain=NSURLErrorDomain UserInfo={token=mz_secret}",
            fallback: fallback,
            context: .preview,
        )
        #expect(result == fallback)
        #expect(ActivityLog.shared.records.contains {
            $0.message.contains("context=preview")
                && $0.message.contains("unstructured text omitted")
        })
    }

    @Test("a short product sentence is preserved")
    func productSentenceIsPreserved() {
        let result = PublicErrorPresenter.message(
            from: "That workspace name is already in use.",
            fallback: "The workspace could not be created.",
            context: .workspace,
        )
        #expect(result == "That workspace name is already in use.")
    }

    @Test("structured error identity reaches the activity log without its description")
    func structuredIdentityIsLogged() throws {
        let error = MizarError(
            code: "FILE_TEST",
            message: "private response body token=mz_secretvalue",
        )
        let preferred = "The file could not be read."
        let result = PublicErrorPresenter.message(
            for: error,
            preferred: preferred,
            fallback: "The preview could not be loaded.",
            context: .preview,
        )
        #expect(result == preferred)
        let record = try #require(ActivityLog.shared.records.last {
            $0.message.contains("mizarCode=FILE_TEST")
        })
        #expect(!record.message.contains("private response body"))
        #expect(!record.message.contains("mz_secretvalue"))
    }

    @Test("owned public surfaces route errors through the common presenter")
    func ownedSurfacesUsePresenter() throws {
        for path in [
            "DSH-Mizar/App/PreviewCenter.swift",
            "DSH-Mizar/App/SubscriptionController.swift",
            "DSH-Mizar/Views/Account/AccountScreen.swift",
            "DSH-Mizar/Views/LocalAgent/LocalWorkspaceView.swift",
            "DSH-Mizar/Views/LocalAgent/LocalAgentModelsView.swift",
            "DSH-Mizar/Views/Conversation/TurnResponseToolbar.swift",
            "DSH-Mizar/Views/Preview/PreviewSheet.swift",
            "DSH-Mizar/Views/Settings/ServerSettingsView.swift",
        ] {
            let source = try AppSourceContract.text(at: path)
            #expect(source.contains("PublicErrorPresenter"), "missing presenter: \(path)")
        }
    }

    @Test("local network observation reports the indeterminate states")
    func localNetworkObservationCanBeUnknown() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/App/Permissions.swift")
        #expect(source.contains("enum LocalNetworkPermissionObservation"))
        #expect(source.contains("return .allowed"))
        #expect(source.contains("return .denied"))
        #expect(source.contains("return .unknown"))
    }
}
