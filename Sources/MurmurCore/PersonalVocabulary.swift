import Foundation

/// A single spelling correction saved in the same plain-text file used by the weekly tuner.
public struct PersonalVocabulary: Sendable {
    public enum Problem: LocalizedError {
        case invalid, duplicate, changed
        public var errorDescription: String? {
            switch self {
            case .invalid: "Enter a spelling on one line. Leave out rule characters such as |, #, !, ? and brackets."
            case .duplicate: "That spelling is already saved."
            case .changed: "The vocabulary file changed. Open it to edit the spelling directly."
            }
        }
    }

    public struct Addition: Sendable {
        public let term: String
        private let saved: Data
        private let previousSize: Int
        private let url: URL

        fileprivate init(term: String, saved: Data, previousSize: Int, url: URL) {
            self.term = term
            self.saved = saved
            self.previousSize = previousSize
            self.url = url
        }

        public func undo() throws {
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            guard try handle.readToEnd() == saved else { throw Problem.changed }
            try handle.truncate(atOffset: UInt64(previousSize))
        }
    }

    public static func save(term: String, heard: String, in url: URL) throws -> Addition {
        let term = term.trimmingCharacters(in: .whitespaces)
        let heard = heard.trimmingCharacters(in: .whitespaces)
        let reserved = CharacterSet(charactersIn: "|#!?[]").union(.newlines).union(.controlCharacters)
        guard !term.isEmpty, term.rangeOfCharacter(from: reserved) == nil, heard.rangeOfCharacter(from: reserved) == nil,
              heard.lowercased() != term.lowercased() else { throw Problem.invalid }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let before = try handle.readToEnd() ?? Data()
        guard let current = String(data: before, encoding: .utf8) else { throw Problem.changed }
        let line = heard.isEmpty ? term : "\(term) | !\(heard)"
        guard !current.split(whereSeparator: \.isNewline).contains(where: { $0.trimmingCharacters(in: .whitespaces) == line })
        else { throw Problem.duplicate }
        let added = Data(((current.isEmpty || current.hasSuffix("\n") ? "" : "\n") + line + "\n").utf8)
        try handle.write(contentsOf: added)
        return Addition(term: term, saved: before + added, previousSize: before.count, url: url)
    }
}
