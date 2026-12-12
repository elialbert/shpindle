// Purpose: Remember line fits per typography (task 0081). A fit is only right
// for the font, size and spacing it was measured under, so the open seeds from
// the entry for the current typography, not the last one used.
//
// @coordinates-with: ReadiumReaderCoordinator+LineFit.swift

#if canImport(UIKit)
import Foundation
import ReadiumNavigator

enum ReaderLineFitMemory {
    /// Most remembered fits kept (book x typography entries, least recent dropped).
    static let capacity = 32
    private static let indexKey = "readerLineFitIndex"

    /// Same for any two preferences that lay text out alike (paint-only fields ignored).
    nonisolated static func signature(of preferences: EPUBPreferences) -> String {
        var layout = preferences
        layout.textColor = nil
        layout.backgroundColor = nil
        layout.theme = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(layout)) ?? Data()
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }

    nonisolated static func key(book: String?, signature: String?) -> String {
        let base = ReadiumReaderCoordinator.lineFitKey(book)
        return signature.map { "\(base).\($0)" } ?? base
    }

    /// The fit for this typography: this book's, else any book's.
    static func recall(
        book: String, signature: String?, in defaults: UserDefaults
    ) -> Double? {
        let value = (defaults.object(forKey: key(book: book, signature: signature))
            ?? defaults.object(forKey: key(book: nil, signature: signature))) as? Double
        guard let value, value.isFinite, value >= 0, value < 100 else { return nil }
        return value
    }

    static func remember(
        _ extra: Double, book: String, signature: String?, in defaults: UserDefaults
    ) {
        // Without a signature the keys are the legacy ones, which are not indexed.
        guard let signature else { return }
        let keys = [key(book: book, signature: signature), key(book: nil, signature: signature)]
        var index = (defaults.stringArray(forKey: indexKey) ?? []).filter { !keys.contains($0) }
        for key in keys {
            defaults.set(extra, forKey: key)
            index.insert(key, at: 0)
        }
        while index.count > capacity {
            defaults.removeObject(forKey: index.removeLast())
        }
        defaults.set(index, forKey: indexKey)
    }
}
#endif
