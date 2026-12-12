import Foundation
import MurmurCore
import Translation

enum HindiTranslation {
    static let key = "typeHindiAsEnglish"

    static func translate(_ recognition: Recognition) async -> String? {
        guard recognition.containsHindi else { return nil }
        let hindi = Locale.Language(identifier: "hi")
        let english = Locale.Language(identifier: "en")
        guard await LanguageAvailability().status(from: hindi, to: english) == .installed else { return nil }
        let session = TranslationSession(installedSource: hindi, target: english)
        guard let text = try? await session.translate(recognition.text).targetText,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
