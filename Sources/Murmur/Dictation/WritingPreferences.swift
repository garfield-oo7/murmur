import Foundation
import MurmurCore

enum WritingPreferences {
    static let fillersKey = "removeHesitations"
    static func key(for destination: DictationWriting.Destination) -> String { "writingStyle.\(destination.rawValue)" }

    static func apply(_ text: String, bundleID: String?, live: Bool) -> String {
        guard let destination = DictationWriting.Destination.forApp(bundleID) else { return text }
        let defaults = MurmurPreferences.shared
        let style = defaults.string(forKey: key(for: destination)).flatMap(DictationWriting.Style.init) ?? .natural
        let remove = defaults.object(forKey: fillersKey) as? Bool ?? true
        let protectedWords = style == .veryCasual || style == .formal ? Set(Vocabulary.load().terms) : []
        return DictationWriting.format(text, style: style, removeFillers: remove,
                                       allowLineBreaks: !live && TextInserter.method != .type, protectedWords: protectedWords)
    }
}
