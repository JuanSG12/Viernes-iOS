import XCTest
@testable import ViernesCore

/// Comprobación real de modelos de Gemini: aparecer en la lista de Google no garantiza que el modelo se pueda usar.
/// Pruebas de unidad (sin red): el orden de las comprobaciones, la petición mínima y el texto del error.
final class GeminiProbeTests: XCTestCase {
    func testTheProbeUsesANonStreamingGenerateContentUrlAndATinyBody() throws {
        XCTAssertEqual(GeminiProtocol.generateURL(model: "gemini-2.5-flash-lite")?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-lite:generateContent")
        XCTAssertNil(GeminiProtocol.generateURL(model: "../otro?x=1"), "Nada raro entra en la URL")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: try GeminiProtocol.probeBody()) as? [String: Any])
        let config = try XCTUnwrap(body["generationConfig"] as? [String: Any])
        XCTAssertEqual(config["maxOutputTokens"] as? Int, 32)
        XCTAssertEqual((body["contents"] as? [[String: Any]])?.count, 1)
    }

    func testProbeOrderTriesSuggestionsFirstThenStableModelsThenNewestPreviews() {
        let ids = ["gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-2.5-pro", "gemini-3-flash-preview", "gemini-3.1-flash-lite", "gemini-3.1-pro-preview"]
        let order = GeminiModels.probeOrder(ids: ids, preferred: ["gemini-3.1-flash-lite"], excluding: "gemini-2.5-flash-lite")
        XCTAssertEqual(order, ["gemini-3.1-flash-lite", "gemini-2.5-flash", "gemini-2.5-pro", "gemini-3.1-pro-preview", "gemini-3-flash-preview"])
        XCTAssertFalse(order.contains("gemini-2.5-flash-lite"), "El modelo elegido ya se comprobó")
    }

    func testProbeOrderIsBoundedAndIgnoresPreferredModelsThatAreNotListed() {
        var ids: [String] = []
        for index in 0..<12 { ids.append("gemini-2.\(index)-flash") }
        let order = GeminiModels.probeOrder(ids: ids, preferred: ["gemini-9-no-existe"], excluding: "gemini-2.0-flash", limit: 6)
        XCTAssertEqual(order.count, 6, "Cada comprobación es una petición real: hay tope")
        XCTAssertFalse(order.contains("gemini-9-no-existe"))
    }

    func testAModelRejectedByTheProviderQuotesTheProvidersOwnReason() {
        let failure = ProviderFailure(kind: .modelNotFound, status: 404, providerMessage: "This model models/gemini-2.5-flash is no longer available to new users.")
        let message = failure.userMessage(provider: "Google Gemini", model: "gemini-2.5-flash")
        XCTAssertTrue(message.contains("no longer available to new users"), message)
        XCTAssertTrue(message.contains("(error 404)"))
        XCTAssertTrue(message.contains("Probar conexión"))
        let bare = ProviderFailure(kind: .modelNotFound, status: 404).userMessage(provider: "Google Gemini", model: "x")
        XCTAssertFalse(bare.contains("Respuesta de"), "Sin texto del proveedor no se inventa ninguno")
    }

    func testTheClassifierKeepsGoogleMessageOfA404() {
        let body = #"{"error":{"code":404,"message":"models/gemini-2.5-flash is not found for API version v1beta, or is not supported for generateContent.","status":"NOT_FOUND"}}"#
        let failure = ProviderFailureClassifier.classify(status: 404, headers: [:], body: body)
        XCTAssertEqual(failure.kind, .modelNotFound)
        XCTAssertTrue(failure.providerMessage?.contains("is not found for API version") ?? false)
    }
}
