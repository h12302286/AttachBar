import Testing
@testable import AttachBarCore

struct ProviderErrorTests {
    @Test func depletedAIStudioCredits() {
        let s = ProviderError.explain(code: 402, message: "Your prepayment credits are depleted. Please go to AI Studio")
        #expect(s?.contains("credits are used up") == true)
    }

    @Test func vertexDisabledAndBlocked() {
        let off = ProviderError.explain(code: 403, message: "Agent Platform API has not been used in project 1 before or it is disabled. https://console.developers.google.com/apis/api/aiplatform.googleapis.com/overview")
        #expect(off?.contains("Vertex AI is not enabled") == true)
        let blocked = ProviderError.explain(code: 403, message: "Requests to this API aiplatform.googleapis.com method GenerateContent are blocked.")
        #expect(blocked?.contains("may not use Vertex AI") == true)
    }

    @Test func cloudKeyUsedForAIStudio() {
        let s = ProviderError.explain(code: 403, message: "Gemini API has not been used in project 1 before or it is disabled. generativelanguage.googleapis.com")
        #expect(s?.contains("choose Vertex AI") == true || s?.contains("Choose Vertex AI") == true)
    }

    @Test func unknownErrorsStayRaw() {
        #expect(ProviderError.explain(code: 500, message: "internal") == nil)
    }
}
