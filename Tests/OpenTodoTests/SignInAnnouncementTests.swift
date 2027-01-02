import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import Testing
@testable import OpenTodo

@MainActor
struct SignInAnnouncementTests {
    @Test(arguments: [AppError.unauthorized, .expired, .insufficientScope])
    func serverRefusalUsesTheBannerTitle(_ error: AppError) async throws {
        let service = FakeSignInService(.init(probe: [.failure(error)]))
        let model = SignInModel(service: service, defaultServer: "server.example.com")
        await model.submitServer()
        let failure = try #require(model.error)
        #expect(model.signInErrorContext == .signInBeforeToken)
        for locale in [Locale(identifier: "de"), Locale(identifier: "en")] {
            let banner = ErrorPresentation(failure, context: .signInBeforeToken, locale: locale)
            #expect(model.errorAnnouncement(failure, locale: locale) == banner.title)
        }
    }

    @Test func rejectedTokenStillAnnouncesTheTokenError() async throws {
        let model = SignInModel(
            service: FakeSignInService(scenario: .invalidToken), defaultServer: "server.example.com")
        await model.submitServer()
        model.apiToken = "ot_synthetic"
        await model.submitAPIToken()
        let failure = try #require(model.error)
        #expect(model.signInErrorContext == .signIn)
        #expect(model.errorAnnouncement(failure, locale: Locale(identifier: "en")) == "This token isn't valid")
    }
}
