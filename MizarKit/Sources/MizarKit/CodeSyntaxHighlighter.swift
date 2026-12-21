//
//  CodeSyntaxHighlighter.swift
//  MizarKit
//
//  A single-pass highlighter for the source preview and conversation code blocks.
//
//  The phone draws a prefix of a file the computer already holds. A regex
//  highlighter is the wrong tool for that: one nested comment or a long line of
//  punctuation can make it take longer than the open animation. This scanner
//  walks each UTF-16 code unit once, emits only the spans a theme will colour,
//  and stops at a newline inside a byte budget so a megabyte file stays plain
//  past the part a reader can see immediately.
//
//  Offsets are UTF-16 because that is the unit `NSRange` uses. An emoji or a
//  CJK comment is then a bounds-checked range, not a second decode.
//

import Foundation

/// A language the highlighter knows how to colour.
public enum CodeSyntaxLanguage: String, Sendable, Equatable, CaseIterable {
    case swift
    case rust
    case typescript
    case javascript
    case python
    case go
    case cFamily
    case java
    case kotlin
    case json
    case yaml
    case toml
    case shell
    case sql
    case html
    case css
    case markdown
    case diff
    case dockerfile
    case makefile
    case plain

    /// The name drawn in the preview subtitle and on a code block.
    public var displayName: String {
        switch self {
        case .swift: "Swift"
        case .rust: "Rust"
        case .typescript: "TypeScript"
        case .javascript: "JavaScript"
        case .python: "Python"
        case .go: "Go"
        case .cFamily: "C / C++"
        case .java: "Java"
        case .kotlin: "Kotlin"
        case .json: "JSON"
        case .yaml: "YAML"
        case .toml: "TOML"
        case .shell: "Shell"
        case .sql: "SQL"
        case .html: "HTML / XML"
        case .css: "CSS"
        case .markdown: "Markdown"
        case .diff: "Diff"
        case .dockerfile: "Dockerfile"
        case .makefile: "Makefile"
        case .plain: "Plain Text"
        }
    }

    /// The language of a file name, including extension-less names a cache must
    /// not lose (`Makefile`, `Dockerfile`) and dotfiles whose "extension" is
    /// the whole name (`.zshrc`).
    ///
    /// - Parameter fileName: a file name or a path. Only the last component is read.
    /// - Returns: the language, or ``plain`` when nothing here knows the file.
    public static func detect(fileName: String) -> CodeSyntaxLanguage {
        let base = (fileName as NSString).lastPathComponent
        switch base.lowercased() {
        case "dockerfile", "containerfile":
            return .dockerfile
        case "makefile", "gnumakefile":
            return .makefile
        case "cargo.lock":
            return .toml
        case ".zshrc", ".bashrc", ".bash_profile", ".zprofile", ".profile", ".zlogin", ".bash_login":
            return .shell
        case "podfile", "fastfile", "gemfile":
            // Ruby DSLs. There is no Ruby palette; leaving them plain is more
            // honest than borrowing Shell or Python keywords.
            return .plain
        case ".gitignore", ".gitattributes", ".gitmodules":
            return .plain
        default:
            break
        }
        if base.lowercased().hasPrefix("dockerfile") { return .dockerfile }
        let ext = (base as NSString).pathExtension.lowercased()
        return byExtension[ext] ?? .plain
    }

    /// The language of a Markdown fence info string (`swift`, `rs`, `c++`).
    ///
    /// The first token is the language. A brace suffix (`ts{1,3}`) and
    /// surrounding whitespace are ignored. An unknown hint is ``plain``.
    ///
    /// - Parameter languageHint: the info string, or nil when the fence was bare.
    /// - Returns: the language to highlight the fence body as.
    public static func detect(languageHint: String?) -> CodeSyntaxLanguage {
        guard let languageHint else { return .plain }
        let trimmed = languageHint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .plain }
        let head = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).first.map(String.init) ?? trimmed
        var key = head.lowercased()
        if let brace = key.firstIndex(of: "{") {
            key = String(key[..<brace])
        }
        key = key.trimmingCharacters(in: CharacterSet(charactersIn: ":;"))
        return byHint[key] ?? .plain
    }

    private static let byExtension: [String: CodeSyntaxLanguage] = [
        "swift": .swift,
        "rs": .rust,
        "ts": .typescript, "tsx": .typescript, "mts": .typescript, "cts": .typescript,
        "js": .javascript, "jsx": .javascript, "mjs": .javascript, "cjs": .javascript,
        "py": .python, "pyi": .python,
        "go": .go,
        "c": .cFamily, "h": .cFamily, "cpp": .cFamily, "cc": .cFamily, "cxx": .cFamily,
        "hpp": .cFamily, "hh": .cFamily, "m": .cFamily, "mm": .cFamily,
        "java": .java,
        "kt": .kotlin, "kts": .kotlin,
        "json": .json, "jsonc": .json,
        "yml": .yaml, "yaml": .yaml,
        "toml": .toml,
        "sh": .shell, "bash": .shell, "zsh": .shell,
        "sql": .sql,
        "html": .html, "htm": .html, "xml": .html, "svg": .html, "plist": .html,
        "css": .css, "scss": .css, "less": .css,
        "md": .markdown, "markdown": .markdown,
        "diff": .diff, "patch": .diff,
        "dockerfile": .dockerfile,
        "makefile": .makefile, "mk": .makefile,
    ]

    private static let byHint: [String: CodeSyntaxLanguage] = [
        "swift": .swift,
        "rs": .rust, "rust": .rust,
        "ts": .typescript, "tsx": .typescript, "typescript": .typescript, "mts": .typescript, "cts": .typescript,
        "js": .javascript, "jsx": .javascript, "javascript": .javascript, "mjs": .javascript, "cjs": .javascript, "node": .javascript,
        "py": .python, "python": .python, "pyi": .python,
        "go": .go, "golang": .go,
        "c": .cFamily, "h": .cFamily, "cpp": .cFamily, "c++": .cFamily, "cc": .cFamily, "cxx": .cFamily,
        "hpp": .cFamily, "hh": .cFamily, "m": .cFamily, "mm": .cFamily,
        "objc": .cFamily, "objective-c": .cFamily, "objectivec": .cFamily, "obj-c": .cFamily,
        "java": .java,
        "kt": .kotlin, "kts": .kotlin, "kotlin": .kotlin,
        "json": .json, "jsonc": .json,
        "yml": .yaml, "yaml": .yaml,
        "toml": .toml,
        "sh": .shell, "bash": .shell, "zsh": .shell, "shell": .shell, "shellscript": .shell,
        "sql": .sql,
        "html": .html, "htm": .html, "xml": .html, "svg": .html, "plist": .html,
        "css": .css, "scss": .css, "less": .css,
        "md": .markdown, "markdown": .markdown,
        "diff": .diff, "patch": .diff,
        "dockerfile": .dockerfile, "docker": .dockerfile,
        "makefile": .makefile, "make": .makefile,
        "text": .plain, "txt": .plain, "plain": .plain,
    ]
}

/// What a coloured span is.
public enum CodeTokenKind: String, Sendable, Equatable {
    case keyword
    case type
    case string
    case comment
    case number
    case attribute
    case function
    case property
    case tag
    case diffAddition
    case diffDeletion
    case diffHunk
}

/// One coloured range, in UTF-16 code units from the start of the source.
public struct CodeTokenSpan: Sendable, Equatable {
    public let kind: CodeTokenKind
    /// The first UTF-16 code unit of the span.
    public let utf16Location: Int
    /// How many UTF-16 code units the span covers.
    public let utf16Length: Int

    public init(kind: CodeTokenKind, utf16Location: Int, utf16Length: Int) {
        self.kind = kind
        self.utf16Location = utf16Location
        self.utf16Length = utf16Length
    }
}

/// A hand-written scanner. No regular expressions.
public enum CodeSyntaxHighlighter {
    /// How many UTF-8 bytes of a file are coloured.
    ///
    /// Past this, colouring stops on the last newline inside the budget and the
    /// rest of the string stays plain. 256 KB is enough for a real source file
    /// and small enough that opening a 1 MB log does not hitch.
    public static let defaultHighlightByteLimit = 262_144

    /// Colour `source` as `language`.
    ///
    /// - Parameters:
    ///   - source: the text to scan. It is not modified.
    ///   - language: which grammar to use. ``CodeSyntaxLanguage/plain`` yields no spans.
    ///   - byteLimit: the UTF-8 budget. Zero colours nothing.
    /// - Returns: non-overlapping spans in order. Plain text has no span.
    public static func tokenize(
        _ source: String,
        language: CodeSyntaxLanguage,
        byteLimit: Int = defaultHighlightByteLimit,
    ) -> [CodeTokenSpan] {
        guard language != .plain, byteLimit > 0, !source.isEmpty else { return [] }
        let prefix = highlightPrefix(source, byteLimit: byteLimit)
        guard !prefix.isEmpty else { return [] }
        var lexer = Lexer(text: prefix as NSString, language: language)
        lexer.run()
        return lexer.tokens
    }

    /// The longest prefix that ends on a newline inside `byteLimit` UTF-8 bytes.
    ///
    /// A file with no newline inside the budget is cut on a character boundary
    /// instead, so a single long line still gets a prefix rather than nothing.
    private static func highlightPrefix(_ source: String, byteLimit: Int) -> String {
        var bytes = 0
        var end = source.startIndex
        var lastNewlineEnd: String.Index?
        for index in source.indices {
            let extra = source[index].utf8.count
            if bytes + extra > byteLimit { break }
            bytes += extra
            let next = source.index(after: index)
            end = next
            if source[index] == "\n" { lastNewlineEnd = next }
        }
        if end == source.endIndex { return source }
        if let lastNewlineEnd, lastNewlineEnd > source.startIndex {
            return String(source[..<lastNewlineEnd])
        }
        return String(source[..<end])
    }
}

// MARK: - Scanner

/// One left-to-right walk. Every branch advances `index`, and the loop checks
/// that it did, so a byte it does not understand cannot stall the scan.
private struct Lexer {
    let text: NSString
    let language: CodeSyntaxLanguage
    var index = 0
    var tokens: [CodeTokenSpan] = []

    var length: Int { text.length }

    mutating func run() {
        switch language {
        case .plain:
            return
        case .json:
            scanJSON()
        case .yaml:
            scanYAML()
        case .toml:
            scanTOML()
        case .html:
            scanHTML()
        case .css:
            scanCSS()
        case .diff:
            scanDiff()
        case .markdown:
            scanMarkdown()
        case .shell:
            scanShell()
        case .dockerfile:
            scanDockerfile()
        case .makefile:
            scanMakefile()
        case .swift, .rust, .typescript, .javascript, .python, .go, .cFamily, .java, .kotlin, .sql:
            scanCode()
        }
    }

    // MARK: JSON

    mutating func scanJSON() {
        while index < length {
            let before = index
            skipWhitespace()
            if index >= length { break }
            let c = at(index)
            if c == U.slash && at(index + 1) == U.slash {
                scanLineComment()
            } else if c == U.slash && at(index + 1) == U.star {
                scanBlockComment(nested: false)
            } else if c == U.quote {
                let start = index
                scanDelimited(quote: U.quote, triple: false, escapes: true, stopAtNewline: false, record: false)
                let end = index
                let saved = index
                skipInlineSpace()
                if at(index) == U.colon {
                    emit(.property, start, end)
                } else {
                    index = saved
                    emit(.string, start, end)
                }
            } else if c == U.minus || isDigit(c) {
                _ = scanNumber(allowSign: true, cssUnit: false)
            } else if isIdentStart(c) {
                let start = index
                scanIdentBody()
                let word = slice(start, index)
                if word == "true" || word == "false" || word == "null" {
                    emit(.keyword, start, index)
                }
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
    }

    // MARK: YAML

    mutating func scanYAML() {
        while index < length {
            let before = index
            if atLineContentStart && (starts("---") || starts("...")) {
                scanUntilNewline()
                emit(.tag, before, index)
                consumeNewline()
                continue
            }
            let c = at(index)
            if c == U.hash {
                scanLineComment()
            } else if c == U.quote || c == U.apos {
                let start = index
                scanDelimited(quote: c, triple: false, escapes: c == U.quote, stopAtNewline: true, record: false)
                let end = index
                let saved = index
                skipInlineSpace()
                if at(index) == U.colon {
                    emit(.property, start, end)
                } else {
                    index = saved
                    emit(.string, start, end)
                }
            } else if c == U.minus && isDigit(at(index + 1)) || isDigit(c) {
                _ = scanNumber(allowSign: true, cssUnit: false)
            } else if isIdentStart(c) {
                let start = index
                scanIdentBody()
                let word = slice(start, index)
                let saved = index
                skipInlineSpace()
                if at(index) == U.colon {
                    emit(.property, start, saved)
                } else if Self.yamlWords.contains(word) {
                    index = saved
                    emit(.keyword, start, saved)
                } else {
                    index = saved
                }
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
    }

    // MARK: TOML

    mutating func scanTOML() {
        while index < length {
            let before = index
            let c = at(index)
            if c == U.hash {
                scanLineComment()
            } else if c == U.lbrack && atLineContentStart {
                let start = index
                index += 1
                if at(index) == U.lbrack { index += 1 }
                while index < length && at(index) != U.rbrack && at(index) != U.newline && at(index) != U.cr {
                    index += 1
                }
                if at(index) == U.rbrack { index += 1 }
                if at(index) == U.rbrack { index += 1 }
                emit(.tag, start, index)
            } else if c == U.quote || c == U.apos {
                let triple = at(index + 1) == c && at(index + 2) == c
                let start = index
                scanDelimited(quote: c, triple: triple, escapes: c == U.quote, stopAtNewline: !triple, record: false)
                let end = index
                let saved = index
                skipInlineSpace()
                if at(index) == U.equal {
                    emit(.property, start, end)
                } else {
                    index = saved
                    emit(.string, start, end)
                }
            } else if isDigit(c) || (c == U.minus && isDigit(at(index + 1))) || (c == U.plus && isDigit(at(index + 1))) {
                _ = scanNumber(allowSign: true, cssUnit: false)
            } else if isIdentStart(c) {
                let start = index
                scanIdentBody()
                while at(index) == U.dot && isIdentStart(at(index + 1)) {
                    index += 1
                    scanIdentBody()
                }
                let word = slice(start, index)
                let saved = index
                skipInlineSpace()
                if at(index) == U.equal {
                    emit(.property, start, saved)
                } else if word == "true" || word == "false" {
                    index = saved
                    emit(.keyword, start, saved)
                } else {
                    index = saved
                }
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
    }

    // MARK: HTML / XML

    mutating func scanHTML() {
        while index < length {
            let before = index
            if starts("<!--") {
                let start = index
                index += 4
                var closed = false
                while index + 2 < length {
                    if at(index) == U.minus && at(index + 1) == U.minus && at(index + 2) == U.gt {
                        index += 3
                        closed = true
                        break
                    }
                    index += 1
                }
                if !closed { index = length }
                emit(.comment, start, index)
            } else if at(index) == U.lt {
                scanTag()
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
    }

    mutating func scanTag() {
        let start = index
        index += 1
        if at(index) == U.slash { index += 1 }
        if at(index) == U.bang || at(index) == U.question {
            while index < length && at(index) != U.gt { index += 1 }
            if index < length { index += 1 }
            emit(.keyword, start, index)
            return
        }
        let nameStart = index
        scanTagName()
        if index > nameStart { emit(.tag, nameStart, index) }
        while index < length && at(index) != U.gt {
            let c = at(index)
            if c == U.quote || c == U.apos {
                scanDelimited(quote: c, triple: false, escapes: false, stopAtNewline: false)
            } else if c == U.equal || c == U.slash || isSpace(c) {
                index += 1
            } else {
                let attr = index
                while index < length {
                    let d = at(index)
                    if d == U.equal || d == U.gt || d == U.slash || isSpace(d) { break }
                    index += 1
                }
                if index > attr { emit(.property, attr, index) }
            }
        }
        if at(index) == U.gt { index += 1 }
    }

    // MARK: CSS

    mutating func scanCSS() {
        var depth = 0
        var expectingProperty = false
        while index < length {
            let before = index
            let c = at(index)
            if c == U.slash && at(index + 1) == U.star {
                scanBlockComment(nested: false)
            } else if c == U.slash && at(index + 1) == U.slash {
                scanLineComment()
            } else if c == U.quote || c == U.apos {
                scanDelimited(quote: c, triple: false, escapes: true, stopAtNewline: true)
            } else if c == U.at && isIdentStart(at(index + 1)) {
                let start = index
                index += 1
                scanIdentBody()
                emit(.keyword, start, index)
            } else if c == U.hash {
                if depth > 0 && !expectingProperty && hexRunLength(from: index + 1).map({ [3, 4, 6, 8].contains($0) }) == true {
                    let start = index
                    index += 1 + (hexRunLength(from: index + 1) ?? 0)
                    emit(.number, start, index)
                } else {
                    let start = index
                    index += 1
                    scanIdentBody()
                    emit(.tag, start, index)
                }
            } else if c == U.lbrace {
                depth += 1
                expectingProperty = true
                index += 1
            } else if c == U.rbrace {
                depth = max(0, depth - 1)
                expectingProperty = false
                index += 1
            } else if c == U.semi {
                expectingProperty = depth > 0
                index += 1
            } else if c == U.colon && depth > 0 && expectingProperty {
                expectingProperty = false
                index += 1
            } else if isDigit(c) || (c == U.dot && isDigit(at(index + 1))) || (c == U.minus && isDigit(at(index + 1))) {
                _ = scanNumber(allowSign: true, cssUnit: true)
            } else if isIdentStart(c) || c == U.dot || c == U.star {
                let start = index
                if c == U.dot || c == U.star { index += 1 }
                scanIdentBody()
                // A colon that reaches `;`, `}`, or `)` is a property. A colon
                // that reaches `{` is a pseudo-class on a selector (`.card:hover`).
                if colonIntroducesValue() {
                    emit(.property, start, index)
                } else if depth == 0 || expectingProperty {
                    emit(.tag, start, index)
                } else if Self.cssValueWords.contains(slice(start, index)) {
                    emit(.keyword, start, index)
                }
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
    }

    /// True when the colon after an identifier starts a declaration value
    /// (`color: #fff`) rather than a pseudo-class (`.card:hover {`).
    func colonIntroducesValue() -> Bool {
        var cursor = index
        var seenColon = false
        var looked = 0
        while cursor < length && looked < 160 {
            looked += 1
            let c = at(cursor)
            if isSpace(c) || c == U.newline || c == U.cr {
                cursor += 1
                continue
            }
            if !seenColon {
                if c != U.colon { return false }
                seenColon = true
                cursor += 1
                continue
            }
            if c == U.lbrace { return false }
            if c == U.semi || c == U.rbrace || c == U.rparen { return true }
            cursor += 1
        }
        return seenColon
    }

    // MARK: Diff

    mutating func scanDiff() {
        while index < length {
            let start = index
            scanUntilNewline()
            let line = slice(start, index)
            let kind: CodeTokenKind?
            if line.hasPrefix("@@") {
                kind = .diffHunk
            } else if line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("---") || line.hasPrefix("+++") {
                kind = .comment
            } else if line.hasPrefix("+") {
                kind = .diffAddition
            } else if line.hasPrefix("-") {
                kind = .diffDeletion
            } else {
                kind = nil
            }
            if let kind, index > start { emit(kind, start, index) }
            consumeNewline()
        }
    }

    // MARK: Markdown

    mutating func scanMarkdown() {
        while index < length {
            let before = index
            if atLineContentStart && at(index) == U.hash {
                let start = index
                while at(index) == U.hash { index += 1 }
                emit(.keyword, start, index)
            } else if atLineContentStart && starts("```") {
                let start = index
                scanUntilNewline()
                emit(.attribute, start, index)
                consumeNewline()
            } else if at(index) == U.backtick {
                scanDelimited(quote: U.backtick, triple: false, escapes: false, stopAtNewline: true)
            } else if at(index) == U.lt && starts("<!--") {
                let start = index
                index += 4
                var closed = false
                while index + 2 < length {
                    if at(index) == U.minus && at(index + 1) == U.minus && at(index + 2) == U.gt {
                        index += 3
                        closed = true
                        break
                    }
                    index += 1
                }
                if !closed { index = length }
                emit(.comment, start, index)
            } else if at(index) == U.lbrack {
                index += 1
                while index < length && at(index) != U.rbrack && at(index) != U.newline { index += 1 }
                if at(index) == U.rbrack { index += 1 }
                if at(index) == U.lparen {
                    let start = index + 1
                    index += 1
                    while index < length && at(index) != U.rparen && at(index) != U.newline { index += 1 }
                    if index > start { emit(.property, start, index) }
                    if at(index) == U.rparen { index += 1 }
                }
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
    }

    // MARK: Shell

    mutating func scanShell() {
        while index < length {
            let before = index
            let c = at(index)
            if c == U.hash {
                scanLineComment()
            } else if c == U.apos {
                scanDelimited(quote: U.apos, triple: false, escapes: false, stopAtNewline: true)
            } else if c == U.quote {
                scanDelimited(quote: U.quote, triple: false, escapes: true, stopAtNewline: true)
            } else if c == U.backtick {
                scanDelimited(quote: U.backtick, triple: false, escapes: true, stopAtNewline: false)
            } else if c == U.dollar {
                scanDollar()
            } else if isDigit(c) {
                _ = scanNumber(allowSign: false, cssUnit: false)
            } else if isIdentStart(c) {
                classifyIdent(keywords: Self.shellWords, caseInsensitive: false)
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
    }

    mutating func scanDollar() {
        let start = index
        index += 1
        if at(index) == U.lbrace {
            index += 1
            while index < length && at(index) != U.rbrace && at(index) != U.newline { index += 1 }
            if at(index) == U.rbrace { index += 1 }
            emit(.property, start, index)
            return
        }
        if at(index) == U.lparen {
            index += 1
            var depth = 1
            while index < length && depth > 0 && at(index) != U.newline && at(index) != U.cr {
                if at(index) == U.lparen { depth += 1 }
                else if at(index) == U.rparen { depth -= 1 }
                if depth > 0 { index += 1 } else { index += 1; break }
            }
            emit(.property, start, index)
            return
        }
        let c = at(index)
        if c == U.hash || c == U.at || c == U.question || c == U.dollar || c == U.bang || c == U.star || c == U.minus || isDigit(c) {
            index += 1
            emit(.property, start, index)
            return
        }
        if isIdentStart(c) {
            scanIdentBody()
            emit(.property, start, index)
            return
        }
    }

    // MARK: Dockerfile

    mutating func scanDockerfile() {
        while index < length {
            skipInlineSpace()
            if index >= length { break }
            if at(index) == U.newline || at(index) == U.cr {
                consumeNewline()
                continue
            }
            if at(index) == U.hash {
                scanLineComment()
                continue
            }
            let lineStart = index
            if isIdentStart(at(index)) {
                let start = index
                scanIdentBody()
                let word = slice(start, index).lowercased()
                if Self.dockerWords.contains(word) { emit(.keyword, start, index) }
            }
            while index < length && at(index) != U.newline && at(index) != U.cr {
                let before = index
                let c = at(index)
                if c == U.hash {
                    scanLineComment()
                } else if c == U.quote || c == U.apos {
                    scanDelimited(quote: c, triple: false, escapes: true, stopAtNewline: true)
                } else if isIdentStart(c) {
                    let wordStart = index
                    scanIdentBody()
                    let word = slice(wordStart, index).lowercased()
                    if Self.dockerWords.contains(word) { emit(.keyword, wordStart, index) }
                } else {
                    index += 1
                }
                if index == before { index += 1 }
            }
            if index == lineStart { index += 1 }
        }
    }

    // MARK: Makefile

    mutating func scanMakefile() {
        while index < length {
            let line = index
            if at(index) == U.tab {
                scanMakefileRecipe()
                continue
            }
            skipInlineSpace()
            if index >= length { break }
            if at(index) == U.newline || at(index) == U.cr {
                consumeNewline()
                continue
            }
            if at(index) == U.hash {
                scanLineComment()
                consumeNewline()
                continue
            }
            if at(index) == U.dot && isIdentStart(at(index + 1)) {
                let start = index
                index += 1
                scanIdentBody()
                emit(.keyword, start, index)
                scanUntilNewline()
                consumeNewline()
                continue
            }
            let contentStart = index
            var cursor = index
            var sawAssign = false
            var assignAt = 0
            var colonAt = -1
            while cursor < length && at(cursor) != U.newline && at(cursor) != U.cr && at(cursor) != U.hash {
                if at(cursor) == U.equal || (at(cursor) == U.colon && at(cursor + 1) == U.equal) || (at(cursor) == U.plus && at(cursor + 1) == U.equal) || (at(cursor) == U.question && at(cursor + 1) == U.equal) {
                    sawAssign = true
                    assignAt = cursor
                    break
                }
                if at(cursor) == U.colon && colonAt < 0 { colonAt = cursor }
                cursor += 1
            }
            if sawAssign {
                emit(.property, contentStart, trimmedEnd(contentStart, assignAt))
                index = assignAt
                while index < length && at(index) != U.newline && at(index) != U.cr && at(index) != U.equal { index += 1 }
                if at(index) == U.equal { index += 1 }
                scanMakefileRestOfLine()
            } else if colonAt >= 0 {
                let targetEnd = trimmedEnd(contentStart, colonAt)
                if targetEnd > contentStart { emit(.tag, contentStart, targetEnd) }
                index = colonAt + 1
                scanMakefileRestOfLine()
            } else if isIdentStart(at(index)) {
                classifyIdent(keywords: Self.makeWords, caseInsensitive: false)
                scanMakefileRestOfLine()
            } else {
                scanMakefileRestOfLine()
            }
            if index == line { index += 1 }
        }
    }

    mutating func scanMakefileRecipe() {
        while index < length && at(index) != U.newline && at(index) != U.cr {
            let before = index
            if at(index) == U.hash {
                scanLineComment()
            } else if at(index) == U.dollar {
                scanDollar()
            } else if at(index) == U.quote || at(index) == U.apos {
                scanDelimited(quote: at(index), triple: false, escapes: true, stopAtNewline: true)
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
        consumeNewline()
    }

    mutating func scanMakefileRestOfLine() {
        while index < length && at(index) != U.newline && at(index) != U.cr {
            let before = index
            let c = at(index)
            if c == U.hash {
                scanLineComment()
            } else if c == U.dollar {
                scanDollar()
            } else if c == U.quote || c == U.apos {
                scanDelimited(quote: c, triple: false, escapes: true, stopAtNewline: true)
            } else if isIdentStart(c) {
                classifyIdent(keywords: Self.makeWords, caseInsensitive: false)
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
        consumeNewline()
    }

    func trimmedEnd(_ start: Int, _ end: Int) -> Int {
        var end = end
        while end > start && isSpace(at(end - 1)) { end -= 1 }
        return end
    }

    // MARK: C-family, Swift, Rust, Python, Go, Java, Kotlin, SQL

    mutating func scanCode() {
        let nestedComments = language == .swift || language == .rust
        let hashComments = language == .python
        let dashComments = language == .sql
        let words = keywordSet
        let types = typeSet
        let ignoreCase = language == .sql
        while index < length {
            let before = index
            let c = at(index)
            if c == U.slash && at(index + 1) == U.slash {
                scanLineComment()
            } else if c == U.slash && at(index + 1) == U.star {
                scanBlockComment(nested: nestedComments)
            } else if hashComments && c == U.hash {
                scanLineComment()
            } else if dashComments && c == U.minus && at(index + 1) == U.minus {
                scanLineComment()
            } else if tryRawString() {
                // consumed
            } else if tryTripleString() {
                // consumed
            } else if c == U.quote || singleQuoteIsString && c == U.apos {
                scanDelimited(quote: c, triple: false, escapes: true, stopAtNewline: true)
            } else if backtickIsString && c == U.backtick {
                let raw = language == .go
                scanDelimited(quote: U.backtick, triple: false, escapes: !raw, stopAtNewline: false)
            } else if charQuoteLanguages && c == U.apos {
                _ = tryCharOrLifetime()
            } else if isDigit(c) || (c == U.dot && isDigit(at(index + 1))) {
                _ = scanNumber(allowSign: false, cssUnit: false)
            } else if c == U.minus && isDigit(at(index + 1)) && !isIdentCont(at(index - 1)) {
                _ = scanNumber(allowSign: true, cssUnit: false)
            } else if c == U.at && (isIdentStart(at(index + 1)) || (language == .cFamily && at(index + 1) == U.quote)) {
                if language == .cFamily && at(index + 1) == U.quote {
                    let start = index
                    index += 1
                    scanDelimited(quote: U.quote, triple: false, escapes: true, stopAtNewline: true, record: false)
                    emit(.string, start, index)
                } else {
                    let start = index
                    index += 1
                    scanIdentBody()
                    emit(.attribute, start, index)
                }
            } else if c == U.hash {
                if language == .rust && at(index + 1) == U.lbrack {
                    scanRustAttribute()
                } else if (language == .swift || language == .cFamily || language == .rust) && isIdentStart(at(index + 1)) {
                    let start = index
                    index += 1
                    scanIdentBody()
                    emit(.attribute, start, index)
                } else {
                    index += 1
                }
            } else if isIdentStart(c) {
                classifyIdent(keywords: words, types: types, caseInsensitive: ignoreCase)
            } else {
                index += 1
            }
            if index == before { index += 1 }
        }
    }

    mutating func classifyIdent(keywords: Set<String>, types: Set<String> = [], caseInsensitive: Bool) {
        let start = index
        scanIdentBody()
        let raw = slice(start, index)
        let word = caseInsensitive ? raw.lowercased() : raw
        if keywords.contains(word) {
            emit(.keyword, start, index)
            return
        }
        if at(index) == U.lparen {
            emit(.function, start, index)
            return
        }
        if types.contains(word) || looksLikeType(raw) {
            emit(.type, start, index)
        }
    }

    func looksLikeType(_ word: String) -> Bool {
        guard let first = word.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first) else { return false }
        if word.unicodeScalars.contains(where: { CharacterSet.lowercaseLetters.contains($0) }) { return true }
        // Short all-caps names are types in practice: URL, ID, UUID.
        let letters = word.unicodeScalars.allSatisfy { CharacterSet.uppercaseLetters.contains($0) }
        return letters && word.count >= 2 && word.count <= 5
    }

    mutating func tryRawString() -> Bool {
        if language == .swift {
            guard at(index) == U.hash else { return false }
            var hashes = 0
            var cursor = index
            while at(cursor) == U.hash {
                hashes += 1
                cursor += 1
            }
            guard hashes > 0, at(cursor) == U.quote else { return false }
            scanSwiftOrRustRaw(start: index, hashes: hashes, openingQuote: cursor)
            return true
        }
        if language == .rust && at(index) == U.r {
            var cursor = index + 1
            var hashes = 0
            while at(cursor) == U.hash {
                hashes += 1
                cursor += 1
            }
            guard at(cursor) == U.quote else { return false }
            scanSwiftOrRustRaw(start: index, hashes: hashes, openingQuote: cursor)
            return true
        }
        return false
    }

    mutating func scanSwiftOrRustRaw(start: Int, hashes: Int, openingQuote: Int) {
        index = openingQuote + 1
        while index < length {
            if at(index) == U.quote {
                var matched = 0
                var cursor = index + 1
                while matched < hashes && at(cursor) == U.hash {
                    matched += 1
                    cursor += 1
                }
                if matched == hashes {
                    index = cursor
                    emit(.string, start, index)
                    return
                }
            }
            index += 1
        }
        emit(.string, start, index)
    }

    mutating func tryTripleString() -> Bool {
        let allows = language == .swift || language == .python || language == .kotlin || language == .java
        guard allows else { return false }
        let c = at(index)
        guard c == U.quote || (language == .python && c == U.apos) else { return false }
        guard at(index + 1) == c && at(index + 2) == c else { return false }
        scanDelimited(quote: c, triple: true, escapes: true, stopAtNewline: false)
        return true
    }

    /// A Rust lifetime (`'a`, `'static`) is not a character literal. A real
    /// character literal is quote, one unit or an escape, quote.
    mutating func tryCharOrLifetime() -> Bool {
        guard at(index) == U.apos else { return false }
        let start = index
        if language == .rust && isIdentStart(at(index + 1)) {
            var cursor = index + 1
            while isIdentCont(at(cursor)) { cursor += 1 }
            if at(cursor) != U.apos {
                index = cursor
                emit(.type, start, index)
                return true
            }
        }
        index += 1
        if at(index) == U.backslash {
            index += 1
            if index < length { index += 1 }
        } else if index < length && at(index) != U.apos && at(index) != U.newline && at(index) != U.cr {
            index += 1
        }
        if at(index) == U.apos {
            index += 1
            emit(.string, start, index)
            return true
        }
        index = start + 1
        return true
    }

    mutating func scanRustAttribute() {
        let start = index
        index += 2
        var depth = 1
        while index < length && depth > 0 {
            let c = at(index)
            if c == U.quote || c == U.apos {
                let quote = c
                index += 1
                while index < length && at(index) != quote && at(index) != U.newline {
                    if at(index) == U.backslash { index += 2; continue }
                    index += 1
                }
                if at(index) == quote { index += 1 }
                continue
            }
            if c == U.lbrack { depth += 1 }
            else if c == U.rbrack { depth -= 1 }
            index += 1
        }
        emit(.attribute, start, index)
    }

    // MARK: Shared consumers

    mutating func scanLineComment() {
        let start = index
        scanUntilNewline()
        emit(.comment, start, index)
    }

    mutating func scanBlockComment(nested: Bool) {
        let start = index
        index += 2
        var depth = 1
        while index < length {
            if nested && at(index) == U.slash && at(index + 1) == U.star {
                depth += 1
                index += 2
                continue
            }
            if at(index) == U.star && at(index + 1) == U.slash {
                depth -= 1
                index += 2
                if depth == 0 { break }
                continue
            }
            index += 1
        }
        emit(.comment, start, index)
    }

    mutating func scanDelimited(quote: UInt16, triple: Bool, escapes: Bool, stopAtNewline: Bool, record: Bool = true) {
        let start = index
        let opener = triple ? 3 : 1
        index += opener
        while index < length {
            let c = at(index)
            if escapes && c == U.backslash {
                index += 1
                if index < length { index += 1 }
                continue
            }
            if c == quote {
                if triple {
                    if at(index + 1) == quote && at(index + 2) == quote {
                        index += 3
                        break
                    }
                    index += 1
                    continue
                }
                index += 1
                break
            }
            if stopAtNewline && (c == U.newline || c == U.cr) { break }
            index += 1
        }
        if record { emit(.string, start, index) }
    }

    @discardableResult
    mutating func scanNumber(allowSign: Bool, cssUnit: Bool) -> Bool {
        let start = index
        if allowSign && (at(index) == U.minus || at(index) == U.plus) { index += 1 }
        if at(index) == U.zero {
            let mark = at(index + 1)
            let hex = mark == U.x || mark == U.X
            let binary = mark == U.b || mark == U.B
            let octal = mark == U.o || mark == U.O
            if hex || binary || octal {
                index += 2
                let digits = index
                while isRadixDigit(at(index), hex: hex, binary: binary, octal: octal) || (at(index) == U.underscore && isRadixDigit(at(index + 1), hex: hex, binary: binary, octal: octal)) {
                    index += 1
                }
                if index == digits {
                    index = start + 1
                }
                emit(.number, start, index)
                return true
            }
        }
        var sawDigit = false
        while isDigit(at(index)) || (at(index) == U.underscore && isDigit(at(index + 1))) {
            sawDigit = true
            index += 1
        }
        if at(index) == U.dot && isDigit(at(index + 1)) {
            index += 1
            while isDigit(at(index)) || (at(index) == U.underscore && isDigit(at(index + 1))) {
                sawDigit = true
                index += 1
            }
        }
        if at(index) == U.e || at(index) == U.E {
            var cursor = index + 1
            if at(cursor) == U.plus || at(cursor) == U.minus { cursor += 1 }
            if isDigit(at(cursor)) {
                index = cursor
                while isDigit(at(index)) || (at(index) == U.underscore && isDigit(at(index + 1))) { index += 1 }
                sawDigit = true
            }
        }
        guard sawDigit else {
            index = start
            return false
        }
        if cssUnit {
            if at(index) == U.percent {
                index += 1
            } else if isIdentStart(at(index)) {
                let unit = index
                var cursor = index
                while isIdentCont(at(cursor)) { cursor += 1 }
                if cursor - unit <= 6 { index = cursor }
            }
        }
        emit(.number, start, index)
        return true
    }

    mutating func scanIdentBody() {
        while isIdentCont(at(index)) { index += 1 }
    }

    mutating func scanTagName() {
        while index < length {
            let c = at(index)
            if isIdentCont(c) || c == U.colon || c == U.minus || c == U.dot { index += 1 }
            else { break }
        }
    }

    mutating func scanUntilNewline() {
        while index < length && at(index) != U.newline && at(index) != U.cr { index += 1 }
    }

    mutating func consumeNewline() {
        if at(index) == U.cr { index += 1 }
        if at(index) == U.newline { index += 1 }
    }

    mutating func skipWhitespace() {
        while isSpace(at(index)) || at(index) == U.newline || at(index) == U.cr { index += 1 }
    }

    mutating func skipInlineSpace() {
        while isSpace(at(index)) { index += 1 }
    }

    mutating func emit(_ kind: CodeTokenKind, _ start: Int, _ end: Int) {
        guard end > start, start >= 0, end <= length else { return }
        tokens.append(CodeTokenSpan(kind: kind, utf16Location: start, utf16Length: end - start))
    }

    func at(_ i: Int) -> UInt16 {
        guard i >= 0, i < length else { return 0 }
        return text.character(at: i)
    }

    func slice(_ start: Int, _ end: Int) -> String {
        guard end > start, start >= 0, end <= length else { return "" }
        return text.substring(with: NSRange(location: start, length: end - start))
    }

    func starts(_ prefix: String) -> Bool {
        let units = Array(prefix.utf16)
        guard index + units.count <= length else { return false }
        for (offset, unit) in units.enumerated() where at(index + offset) != unit { return false }
        return true
    }

    var atLineContentStart: Bool {
        var cursor = index - 1
        while cursor >= 0 && isSpace(at(cursor)) { cursor -= 1 }
        return cursor < 0 || at(cursor) == U.newline || at(cursor) == U.cr
    }

    func hexRunLength(from start: Int) -> Int? {
        var cursor = start
        while isHex(at(cursor)) { cursor += 1 }
        let count = cursor - start
        guard count > 0, !isHex(at(cursor)) && !isIdentCont(at(cursor)) else { return nil }
        return count
    }

    func isIdentStart(_ c: UInt16) -> Bool {
        (c >= U.A && c <= U.Z) || (c >= U.a && c <= U.z) || c == U.underscore || c >= 128 && c < 0xD800 || c > 0xDFFF
    }

    func isIdentCont(_ c: UInt16) -> Bool {
        isIdentStart(c) || isDigit(c)
    }

    func isDigit(_ c: UInt16) -> Bool { c >= U.zero && c <= U.nine }

    func isHex(_ c: UInt16) -> Bool {
        isDigit(c) || (c >= U.a && c <= U.f) || (c >= U.A && c <= U.F)
    }

    func isSpace(_ c: UInt16) -> Bool { c == U.space || c == U.tab || c == 11 || c == 12 }

    func isRadixDigit(_ c: UInt16, hex: Bool, binary: Bool, octal: Bool) -> Bool {
        if binary { return c == U.zero || c == U.one }
        if octal { return c >= U.zero && c <= U.seven }
        if hex { return isHex(c) }
        return isDigit(c)
    }

    var singleQuoteIsString: Bool {
        switch language {
        case .python, .javascript, .typescript, .shell, .sql, .yaml, .toml: true
        default: false
        }
    }

    var backtickIsString: Bool {
        switch language {
        case .javascript, .typescript, .go, .shell: true
        default: false
        }
    }

    var charQuoteLanguages: Bool {
        switch language {
        case .rust, .cFamily, .java, .kotlin, .go: true
        default: false
        }
    }

    var keywordSet: Set<String> {
        switch language {
        case .swift: Lexer.swiftWords
        case .rust: Lexer.rustWords
        case .typescript: Lexer.tsWords
        case .javascript: Lexer.jsWords
        case .python: Lexer.pythonWords
        case .go: Lexer.goWords
        case .cFamily: Lexer.cWords
        case .java: Lexer.javaWords
        case .kotlin: Lexer.kotlinWords
        case .sql: Lexer.sqlWords
        default: []
        }
    }

    var typeSet: Set<String> {
        switch language {
        case .swift: Lexer.swiftTypes
        case .rust: Lexer.rustTypes
        case .typescript, .javascript: Lexer.scriptTypes
        case .python: Lexer.pythonTypes
        case .go: Lexer.goTypes
        case .cFamily: Lexer.cTypes
        case .java: Lexer.javaTypes
        case .kotlin: Lexer.kotlinTypes
        default: []
        }
    }
}

// MARK: - Words

private extension Lexer {
    static func words(_ source: String) -> Set<String> {
        Set(source.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init))
    }

    static let swiftWords = words("""
    associatedtype as async await break case catch class continue convenience default defer deinit
    do else enum extension fallthrough false fileprivate final for func get guard if import in
    indirect init inout internal is lazy let mutating nil nonmutating open operator override
    postfix precedencegroup prefix private protocol public repeat required rethrows return
    self set some static struct subscript super switch throw throws true try typealias
    unowned var weak where while actor any isolated macro package consume copy discard each
    borrowing consuming
    """)

    static let swiftTypes = words("""
    Int Int8 Int16 Int32 Int64 UInt UInt8 UInt16 UInt32 UInt64 Float Double Bool String Character
    Array Dictionary Set Optional Result Void Any AnyObject Never Error Protocol Self
    """)

    static let rustWords = words("""
    as async await break const continue crate dyn else enum extern false fn for if impl in let
    loop match mod move mut pub ref return self static struct super trait true type unsafe use
    where while abstract become box do final macro override priv typeof unsized virtual yield try gen
    """)

    static let rustTypes = words("""
    i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option
    Result Box Rc Arc Self
    """)

    static let jsWords = words("""
    break case catch class const continue debugger default delete do else export extends false
    finally for function if import in instanceof new null return super switch this throw true
    try typeof var void while with yield async await of from let static enum implements
    package private protected public
    """)

    static let tsWords = words("""
    break case catch class const continue debugger default delete do else export extends false
    finally for function if import in instanceof new null return super switch this throw true
    try typeof var void while with yield async await of from as let static enum implements
    interface package private protected public type namespace declare abstract readonly override
    satisfies infer keyof is never unknown any
    """)

    static let scriptTypes = words("""
    string number boolean object symbol bigint undefined void never unknown any Date Array Promise
    Map Set Record Partial Required Pick Omit Error Int Float Double Boolean Object String
    """)

    static let pythonWords = words("""
    False None True and as assert async await break class continue def del elif else except
    finally for from global if import in is lambda nonlocal not or pass raise return try
    while with yield match case
    """)

    static let pythonTypes = words("""
    int float str bool bytes list dict set tuple object type Any Optional Union List Dict Set Tuple
    """)

    static let goWords = words("""
    break case chan const continue default defer else fallthrough for func go goto if import
    interface map package range return select struct switch type var true false nil iota
    """)

    static let goTypes = words("""
    bool byte rune string int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr
    float32 float64 complex64 complex128 error any
    """)

    static let cWords = words("""
    auto break case char const continue default do double else enum extern float for goto if
    inline int long register restrict return short signed sizeof static struct switch typedef
    union unsigned void volatile while class namespace template typename public private protected
    virtual friend operator new delete this try catch throw using constexpr noexcept nullptr
    concept requires co_await co_return co_yield export module import and or not bool true false
    wchar_t char8_t char16_t char32_t id instancetype BOOL YES NO nil Nil NULL self super
    atomic nonatomic retain assign weak strong readonly readwrite IBOutlet IBAction
    interface implementation end property synthesize dynamic selector protocol encode synchronized
    autoreleasepool
    """)

    static let cTypes = words("""
    int char short long float double void bool size_t ssize_t ptrdiff_t intptr_t uintptr_t
    int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t NSInteger NSUInteger
    CGFloat NSString NSObject BOOL
    """)

    static let javaWords = words("""
    abstract assert boolean break byte case catch char class const continue default do double
    else enum extends final finally float for goto if implements import instanceof int interface
    long native new package private protected public return short static strictfp super switch
    synchronized this throw throws transient try void volatile while true false null var yield
    record sealed permits
    """)

    static let javaTypes = words("String Integer Boolean Object List Map Set Optional Exception Override Long Double Float Short Byte Character Void")

    static let kotlinWords = words("""
    as break class continue do else false for fun if in interface is null object package return
    super this throw true try typealias typeof val var when while by catch constructor delegate
    dynamic field file finally get import init param property receiver set setparam where actual
    abstract annotation companion const crossinline data enum expect external final infix inline
    inner internal lateinit noinline open operator out override private protected public reified
    sealed suspend tailrec value vararg
    """)

    static let kotlinTypes = words("Int Long Short Byte Float Double Boolean Char String Unit Any Nothing List Map Set")

    static let sqlWords = words("""
    select from where and or not insert into values update set delete create table view index
    drop alter add column primary key foreign references constraint unique null is in like
    between join inner left right full outer on group by order having limit offset as distinct
    union all case when then else end exists with recursive begin commit rollback transaction
    grant revoke true false asc desc count sum avg min max
    """)

    static let shellWords = words("""
    if then fi elif else for in do done case esac function export local set unset return exit
    while until select time coproc declare typeset readonly shift source alias unalias trap
    eval exec
    """)

    static let yamlWords: Set<String> = ["true", "false", "yes", "no", "on", "off", "null", "~"]

    static let dockerWords = words("""
    from run cmd label maintainer expose env add copy entrypoint volume user workdir arg
    onbuild stopsignal healthcheck shell as
    """)

    static let makeWords = words("""
    ifeq ifneq ifdef ifndef else endif include sinclude define endef undefine override
    export unexport vpath private
    """)

    static let cssValueWords = words("""
    auto none inherit initial unset revert solid dashed dotted double transparent currentcolor
    important block inline flex grid absolute relative fixed sticky hidden visible bold normal
    center left right justify
    """)
}

/// ASCII code units the scanner compares against. Named so a condition reads
/// as the character it is, without pulling a regex or a `Character` walk in.
private enum U {
    static let newline: UInt16 = 10
    static let tab: UInt16 = 9
    static let cr: UInt16 = 13
    static let space: UInt16 = 32
    static let hash: UInt16 = 35
    static let dollar: UInt16 = 36
    static let percent: UInt16 = 37
    static let apos: UInt16 = 39
    static let lparen: UInt16 = 40
    static let rparen: UInt16 = 41
    static let star: UInt16 = 42
    static let plus: UInt16 = 43
    static let minus: UInt16 = 45
    static let dot: UInt16 = 46
    static let slash: UInt16 = 47
    static let zero: UInt16 = 48
    static let nine: UInt16 = 57
    static let colon: UInt16 = 58
    static let semi: UInt16 = 59
    static let lt: UInt16 = 60
    static let equal: UInt16 = 61
    static let gt: UInt16 = 62
    static let question: UInt16 = 63
    static let at: UInt16 = 64
    static let A: UInt16 = 65
    static let Z: UInt16 = 90
    static let lbrack: UInt16 = 91
    static let backslash: UInt16 = 92
    static let rbrack: UInt16 = 93
    static let underscore: UInt16 = 95
    static let backtick: UInt16 = 96
    static let a: UInt16 = 97
    static let z: UInt16 = 122
    static let lbrace: UInt16 = 123
    static let rbrace: UInt16 = 125
    static let bang: UInt16 = 33
    static let quote: UInt16 = 34
    static let one: UInt16 = 49
    static let seven: UInt16 = 55
    static let B: UInt16 = 66
    static let E: UInt16 = 69
    static let F: UInt16 = 70
    static let O: UInt16 = 79
    static let X: UInt16 = 88
    static let b: UInt16 = 98
    static let e: UInt16 = 101
    static let f: UInt16 = 102
    static let o: UInt16 = 111
    static let r: UInt16 = 114
    static let x: UInt16 = 120
}
