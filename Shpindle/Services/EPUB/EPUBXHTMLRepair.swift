// Purpose: Repairs common non-XML constructs in untrusted XHTML before XMLParser
// reads it for the TOC fallback.
//
// Key decisions:
// - One forward pass over the bytes, never revisiting them. Book files are
//   untrusted, and a backtracking regex here was quadratic on hostile input.
// - DOCTYPE declarations are dropped, so no book-defined entity can expand.
// - Output is capped; expansion past the limit rejects the document.
//
// @coordinates-with: EPUBTOCFallback.swift

import Foundation

struct EPUBXHTMLRepair {
    private static let xmlEntities: Set<String> = ["amp", "lt", "gt", "apos", "quot"]
    private static let htmlEntities: [String: String] = [
        "nbsp": "\u{00A0}", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "copy": "©",
        "reg": "®", "trade": "™", "eacute": "é", "Eacute": "É", "egrave": "è",
        "aacute": "á", "agrave": "à", "ouml": "ö", "uuml": "ü", "auml": "ä",
        "ntilde": "ñ", "ccedil": "ç", "times": "×", "middot": "·", "bull": "•",
    ]
    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
        "param", "source", "track", "wbr",
    ]

    private let input: [UInt8]
    private var output: [UInt8] = []
    private var index = 0

    /// Returns UTF-8 XML, or nil when the repaired document exceeds `maximumBytes`.
    static func repair(_ html: String, maximumBytes: Int) -> Data? {
        var repair = EPUBXHTMLRepair(input: Array(html.utf8))
        while repair.index < repair.input.count, repair.output.count <= maximumBytes {
            repair.step()
        }
        return repair.output.count <= maximumBytes ? Data(repair.output) : nil
    }

    private init(input: [UInt8]) {
        self.input = input
        output.reserveCapacity(input.count)
    }

    private mutating func step() {
        switch input[index] {
        case UInt8(ascii: "&"):
            entity()
        case UInt8(ascii: "<"):
            if matches("<!--") {
                copy(through: "-->", openedBy: "<!--")
            } else if matches("<![CDATA[") {
                copy(through: "]]>", openedBy: "<![CDATA[")
            } else if matches("<!DOCTYPE", ignoringCase: true) {
                skipDoctype()
            } else if matches("<?") {
                processingInstruction()
            } else {
                tag()
            }
        default:
            copyByte()
        }
    }

    private func matches(_ token: String, ignoringCase: Bool = false) -> Bool {
        var position = index
        for expected in token.utf8 {
            guard position < input.count else { return false }
            let byte = input[position]
            let same = byte == expected
                || ignoringCase && Self.lowercased(byte) == Self.lowercased(expected)
            guard same else { return false }
            position += 1
        }
        return true
    }

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(lowercased(byte))
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private mutating func copyByte() {
        output.append(input[index])
        index += 1
    }

    /// Copies a comment, CDATA section or processing instruction untouched.
    private mutating func copy(through terminator: String, openedBy opener: String) {
        let start = index
        index += opener.utf8.count
        while index < input.count, !matches(terminator) { index += 1 }
        index = min(index + terminator.utf8.count, input.count)
        output.append(contentsOf: input[start..<index])
    }

    private mutating func processingInstruction() {
        // The input is already decoded, so an XML declaration's encoding is stale.
        let isDeclaration = matches("<?xml ") || matches("<?xml\t")
            || matches("<?xml\r") || matches("<?xml\n")
        let count = output.count
        copy(through: "?>", openedBy: "<?")
        if isDeclaration { output.removeSubrange(count...) }
    }

    private mutating func skipDoctype() {
        var quote: UInt8?
        var inSubset = false
        while index < input.count {
            let byte = input[index]
            index += 1
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                quote = byte
            } else if byte == UInt8(ascii: "[") {
                inSubset = true
            } else if byte == UInt8(ascii: "]") {
                inSubset = false
            } else if byte == UInt8(ascii: ">"), !inSubset {
                return
            }
        }
    }

    /// Copies a tag, self-closing void elements and dropping their end tags.
    private mutating func tag() {
        let start = output.count
        copyByte()
        let isEndTag = index < input.count && input[index] == UInt8(ascii: "/")
        if isEndTag { copyByte() }
        var name: [UInt8] = []
        // Eight bytes are enough to tell every void element from a longer name.
        while index < input.count, Self.isNameByte(input[index]) {
            if name.count < 8 { name.append(Self.lowercased(input[index])) }
            copyByte()
        }
        let delimited = index < input.count
            && (input[index] <= 0x20 || input[index] == UInt8(ascii: "/")
                || input[index] == UInt8(ascii: ">"))
        let isVoid = delimited && Self.voidElements.contains(String(decoding: name, as: UTF8.self))

        var quote: UInt8?
        while index < input.count {
            let byte = input[index]
            if byte == UInt8(ascii: "&") {
                entity()
                continue
            }
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                quote = byte
            } else if byte == UInt8(ascii: "<") {
                return // Unterminated tag: leave it for XMLParser to reject.
            } else if byte == UInt8(ascii: ">") {
                if isVoid, isEndTag {
                    output.removeSubrange(start...)
                    index += 1
                    return
                }
                if isVoid, output.last != UInt8(ascii: "/") { output.append(UInt8(ascii: "/")) }
                copyByte()
                return
            }
            copyByte()
        }
    }

    /// Keeps XML and numeric references, decodes common HTML names, and escapes
    /// every other ampersand so it reads as literal text.
    private mutating func entity() {
        var end = index + 1
        // The longest reference worth keeping is far shorter than this.
        let limit = min(input.count, index + 32)
        while end < limit, Self.isNameByte(input[end]) || input[end] == UInt8(ascii: "#") {
            end += 1
        }
        if end < input.count, input[end] == UInt8(ascii: ";") {
            let name = String(decoding: input[(index + 1)..<end], as: UTF8.self)
            if Self.xmlEntities.contains(name) || Self.isNumericReference(name) {
                output.append(contentsOf: input[index...end])
                index = end + 1
                return
            }
            if let replacement = Self.htmlEntities[name] {
                output.append(contentsOf: replacement.utf8)
                index = end + 1
                return
            }
        }
        output.append(contentsOf: "&amp;".utf8)
        index += 1
    }

    private static func isNumericReference(_ name: String) -> Bool {
        guard name.first == "#" else { return false }
        let digits = name.dropFirst()
        if digits.first == "x" {
            return digits.count > 1 && digits.dropFirst().allSatisfy(\.isHexDigit)
        }
        return !digits.isEmpty && digits.allSatisfy { ("0"..."9").contains($0) }
    }
}
