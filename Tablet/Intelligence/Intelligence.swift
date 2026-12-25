import Foundation
import FoundationModels

/// What Tablet asks Apple Intelligence to do. Everything runs on the device.
nonisolated enum Intelligence {
    static var isAvailable: Bool { SystemLanguageModel.default.isAvailable }

    /// Why Apple Intelligence can't be used now, or `nil` if it can.
    static var unavailableMessage: LocalizedStringResource? {
        guard case .unavailable(let reason) = SystemLanguageModel.default.availability else { return nil }
        return switch reason {
        case .deviceNotEligible: "This device doesn’t support Apple Intelligence."
        case .appleIntelligenceNotEnabled: "Turn on Apple Intelligence in Settings to ask questions about databases."
        case .modelNotReady: "Apple Intelligence is still getting ready. Try again later."
        @unknown default: "Apple Intelligence isn’t available."
        }
    }

    static func session(instructions: String) -> LanguageModelSession {
        LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
    }

    /// How much of a database to describe: about three characters a token, in half of the model's
    /// context. The rest holds the instructions, the request and the answer.
    static var schemaCharacterLimit: Int { max(2_000, SystemLanguageModel.default.contextSize * 3 / 2) }

    /// Options for one attempt. The first is the model's best guess; later ones vary, since the
    /// same guess would fail again. The length is capped because an answer can run on until the
    /// context is full.
    static func options(attempt: Int = 0, maximumTokens: Int) -> GenerationOptions {
        GenerationOptions(
            samplingMode: attempt == 0 ? .greedy : .random(top: 20, seed: UInt64(attempt)), maximumResponseTokens: maximumTokens)
    }
}

/// A request Apple Intelligence couldn't carry out, in words to show.
nonisolated struct IntelligenceError: LocalizedError {
    let message: LocalizedStringResource
    var errorDescription: String? { String(localized: message) }

    init(_ message: LocalizedStringResource) { self.message = message }

    init(_ error: any Error) {
        message =
            switch error {
            case let error as IntelligenceError: error.message
            case LanguageModelError.contextSizeExceeded: "That’s too much for Apple Intelligence to read at once."
            case LanguageModelError.unsupportedLanguageOrLocale: "Apple Intelligence doesn’t support this language yet."
            case LanguageModelError.guardrailViolation, LanguageModelError.refusal: "Apple Intelligence can’t help with that request."
            case LanguageModelError.rateLimited: "Apple Intelligence is busy. Try again in a moment."
            default: "Apple Intelligence couldn’t do that. Try saying it another way."
            }
    }

    /// Whether asking again could help: when an answer was cut short or didn't fit its form, or
    /// when the model turned down a harmless request, which it does now and then.
    static func isWorthRetrying(_ error: any Error) -> Bool {
        switch error {
        case is CancellationError: false
        case LanguageModelError.guardrailViolation, LanguageModelError.refusal: true
        case is LanguageModelError: false
        default: true
        }
    }
}
