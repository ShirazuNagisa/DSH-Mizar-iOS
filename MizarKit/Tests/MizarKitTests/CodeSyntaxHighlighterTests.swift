//
//  CodeSyntaxHighlighterTests.swift
//  MizarKitTests
//
//  The highlighter behind the source preview. These lock the language guess,
//  the UTF-16 spans a text view can turn into an NSRange, and the grammars a
//  reader actually opens: Swift, Rust, JSON, markup, diff, and a shell script.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Code syntax highlighter")
struct CodeSyntaxHighlighterTests {
    @Test("names every language the preview can show")
    func displayNames() {
        #expect(CodeSyntaxLanguage.swift.displayName == "Swift")
        #expect(CodeSyntaxLanguage.rust.displayName == "Rust")
        #expect(CodeSyntaxLanguage.typescript.displayName == "TypeScript")
        #expect(CodeSyntaxLanguage.javascript.displayName == "JavaScript")
        #expect(CodeSyntaxLanguage.python.displayName == "Python")
        #expect(CodeSyntaxLanguage.go.displayName == "Go")
        #expect(CodeSyntaxLanguage.cFamily.displayName == "C / C++")
        #expect(CodeSyntaxLanguage.java.displayName == "Java")
        #expect(CodeSyntaxLanguage.kotlin.displayName == "Kotlin")
        #expect(CodeSyntaxLanguage.json.displayName == "JSON")
        #expect(CodeSyntaxLanguage.yaml.displayName == "YAML")
        #expect(CodeSyntaxLanguage.toml.displayName == "TOML")
        #expect(CodeSyntaxLanguage.shell.displayName == "Shell")
        #expect(CodeSyntaxLanguage.sql.displayName == "SQL")
        #expect(CodeSyntaxLanguage.html.displayName == "HTML / XML")
        #expect(CodeSyntaxLanguage.css.displayName == "CSS")
        #expect(CodeSyntaxLanguage.markdown.displayName == "Markdown")
        #expect(CodeSyntaxLanguage.diff.displayName == "Diff")
        #expect(CodeSyntaxLanguage.dockerfile.displayName == "Dockerfile")
        #expect(CodeSyntaxLanguage.makefile.displayName == "Makefile")
        #expect(CodeSyntaxLanguage.plain.displayName == "Plain Text")
        #expect(CodeSyntaxLanguage.allCases.count == 21)
    }

    @Test("detects extensions and the basenames a cache hash would hide")
    func detectFileName() {
        #expect(CodeSyntaxLanguage.detect(fileName: "App.swift") == .swift)
        #expect(CodeSyntaxLanguage.detect(fileName: "Sources/lib.rs") == .rust)
        #expect(CodeSyntaxLanguage.detect(fileName: "view.tsx") == .typescript)
        #expect(CodeSyntaxLanguage.detect(fileName: "app.mjs") == .javascript)
        #expect(CodeSyntaxLanguage.detect(fileName: "main.py") == .python)
        #expect(CodeSyntaxLanguage.detect(fileName: "main.go") == .go)
        #expect(CodeSyntaxLanguage.detect(fileName: "Widget.mm") == .cFamily)
        #expect(CodeSyntaxLanguage.detect(fileName: "Main.java") == .java)
        #expect(CodeSyntaxLanguage.detect(fileName: "App.kts") == .kotlin)
        #expect(CodeSyntaxLanguage.detect(fileName: "config.JSONC") == .json)
        #expect(CodeSyntaxLanguage.detect(fileName: "config.yml") == .yaml)
        #expect(CodeSyntaxLanguage.detect(fileName: "Cargo.toml") == .toml)
        #expect(CodeSyntaxLanguage.detect(fileName: "script.zsh") == .shell)
        #expect(CodeSyntaxLanguage.detect(fileName: "query.sql") == .sql)
        #expect(CodeSyntaxLanguage.detect(fileName: "page.svg") == .html)
        #expect(CodeSyntaxLanguage.detect(fileName: "theme.scss") == .css)
        #expect(CodeSyntaxLanguage.detect(fileName: "README.md") == .markdown)
        #expect(CodeSyntaxLanguage.detect(fileName: "changes.patch") == .diff)
        #expect(CodeSyntaxLanguage.detect(fileName: "Dockerfile") == .dockerfile)
        #expect(CodeSyntaxLanguage.detect(fileName: "dockerfile.dev") == .dockerfile)
        #expect(CodeSyntaxLanguage.detect(fileName: "Makefile") == .makefile)
        #expect(CodeSyntaxLanguage.detect(fileName: "GNUmakefile") == .makefile)
        #expect(CodeSyntaxLanguage.detect(fileName: "Cargo.lock") == .toml)
        #expect(CodeSyntaxLanguage.detect(fileName: ".zshrc") == .shell)
        #expect(CodeSyntaxLanguage.detect(fileName: ".bashrc") == .shell)
        #expect(CodeSyntaxLanguage.detect(fileName: ".gitignore") == .plain)
        #expect(CodeSyntaxLanguage.detect(fileName: "Podfile") == .plain)
        #expect(CodeSyntaxLanguage.detect(fileName: "Fastfile") == .plain)
        #expect(CodeSyntaxLanguage.detect(fileName: "Gemfile") == .plain)
        #expect(CodeSyntaxLanguage.detect(fileName: "notes.txt") == .plain)
    }

    @Test("reads a fenced code info string")
    func detectHint() {
        #expect(CodeSyntaxLanguage.detect(languageHint: nil) == .plain)
        #expect(CodeSyntaxLanguage.detect(languageHint: "  ") == .plain)
        #expect(CodeSyntaxLanguage.detect(languageHint: "Swift") == .swift)
        #expect(CodeSyntaxLanguage.detect(languageHint: "rs") == .rust)
        #expect(CodeSyntaxLanguage.detect(languageHint: "c++") == .cFamily)
        #expect(CodeSyntaxLanguage.detect(languageHint: "objc") == .cFamily)
        #expect(CodeSyntaxLanguage.detect(languageHint: "ts{1,4}") == .typescript)
        #expect(CodeSyntaxLanguage.detect(languageHint: "python title") == .python)
        #expect(CodeSyntaxLanguage.detect(languageHint: "golang") == .go)
        #expect(CodeSyntaxLanguage.detect(languageHint: "yml") == .yaml)
        #expect(CodeSyntaxLanguage.detect(languageHint: "shell") == .shell)
        #expect(CodeSyntaxLanguage.detect(languageHint: "not-a-language") == .plain)
    }

    @Test("colours a Swift function, string, comment, number, attribute, and type")
    func swiftSample() {
        let source = """
        @MainActor
        func hello() -> String {
            let count = 1_000
            let note = "你好🎉"
            return count // done
        }
        """
        let spans = spans(in: source, language: .swift)
        #expect(spans["@MainActor"] == .attribute)
        #expect(spans["func"] == .keyword)
        #expect(spans["hello"] == .function)
        #expect(spans["String"] == .type)
        #expect(spans["let"] == .keyword)
        #expect(spans["1_000"] == .number)
        #expect(spans["\"你好🎉\""] == .string)
        #expect(spans["// done"] == .comment)
        assertValid(source, .swift)
    }

    @Test("nests Swift block comments and keeps a raw string whole")
    func swiftCommentsAndRawStrings() {
        let nested = "/* outer /* inner */ still */ let x = 1\n"
        let comment = piece("/* outer /* inner */ still */", in: nested, language: .swift)
        #expect(comment == .comment)
        #expect(spans(in: nested, language: .swift)["let"] == .keyword)
        #expect(spans(in: nested, language: .swift)["still"] == nil)

        let raw = "let s = #\"say \"hi\"\"#\n"
        #expect(spans(in: raw, language: .swift)["#\"say \"hi\"\"#"] == .string)
        let triple = "let s = \"\"\"one\"\"\"\n"
        #expect(spans(in: triple, language: .swift)["\"\"\"one\"\"\""] == .string)
    }

    @Test("does not treat a Rust lifetime as a character literal")
    func rustLifetimeAndRawString() {
        let source = "fn take(x: &'a str) -> &'a str { x }\n"
        assertValid(source, .rust)
        let pieces = spans(in: source, language: .rust)
        #expect(pieces["fn"] == .keyword)
        #expect(pieces["take"] == .function)
        #expect(pieces["'a"] == .type)
        #expect(pieces["str"] == .type)
        #expect(!pieces.keys.contains { $0.contains("'a str") })

        let raw = "let s = r#\"hello \"world\"\"#;\n"
        #expect(spans(in: raw, language: .rust)["r#\"hello \"world\"\"#"] == .string)
        let derived = "#[derive(Debug)]\nstruct Planet { name: String }\n"
        #expect(spans(in: derived, language: .rust)["#[derive(Debug)]"] == .attribute)
        #expect(spans(in: derived, language: .rust)["Planet"] == .type)
        #expect(spans(in: derived, language: .rust)["String"] == .type)
    }

    @Test("colours JSON keys separately from values")
    func jsonKeys() {
        let source = """
        {
          "name": "Mizar",
          "count": 12,
          "ok": true,
          "extra": null
        }
        """
        let pieces = spans(in: source, language: .json)
        #expect(pieces["\"name\""] == .property)
        #expect(pieces["\"Mizar\""] == .string)
        #expect(pieces["12"] == .number)
        #expect(pieces["true"] == .keyword)
        #expect(pieces["null"] == .keyword)
        assertValid(source, .json)
    }

    @Test("colours YAML keys and TOML tables")
    func yamlAndToml() {
        let yaml = """
        # server
        name: mizar
        port: 8080
        debug: true
        """
        let yamlSpans = spans(in: yaml, language: .yaml)
        #expect(yamlSpans["# server"] == .comment)
        #expect(yamlSpans["name"] == .property)
        #expect(yamlSpans["8080"] == .number)
        #expect(yamlSpans["true"] == .keyword)

        let toml = """
        # app
        [package]
        name = "mizar"
        authors = ["a"]
        """
        let tomlSpans = spans(in: toml, language: .toml)
        #expect(tomlSpans["# app"] == .comment)
        #expect(tomlSpans["[package]"] == .tag)
        #expect(tomlSpans["name"] == .property)
        #expect(tomlSpans["\"mizar\""] == .string)
        assertValid(yaml, .yaml)
        assertValid(toml, .toml)
    }

    @Test("colours HTML tags and CSS properties")
    func htmlAndCSS() {
        let html = """
        <!-- note -->
        <view id="main" hidden>Hi</view>
        """
        let htmlSpans = spans(in: html, language: .html)
        #expect(htmlSpans["<!-- note -->"] == .comment)
        #expect(htmlSpans["view"] == .tag)
        #expect(htmlSpans["id"] == .property)
        #expect(htmlSpans["\"main\""] == .string)

        let css = """
        /* card */
        @media (min-width: 20px) {
          .card { color: #fff; }
        }
        """
        let cssSpans = spans(in: css, language: .css)
        #expect(cssSpans["/* card */"] == .comment)
        #expect(cssSpans["@media"] == .keyword)
        #expect(cssSpans[".card"] == .tag)
        #expect(cssSpans["color"] == .property)
        #expect(cssSpans["#fff"] == .number)
        #expect(cssSpans["20px"] == .number)
        assertValid(html, .html)
        assertValid(css, .css)
    }

    @Test("colours a unified diff by line kind")
    func diffLines() {
        let source = """
        diff --git a/App.swift b/App.swift
        --- a/App.swift
        +++ b/App.swift
        @@ -1,2 +1,3 @@
         same
        -old
        +new
        """
        let pieces = spans(in: source, language: .diff)
        #expect(pieces["diff --git a/App.swift b/App.swift"] == .comment)
        #expect(pieces["--- a/App.swift"] == .comment)
        #expect(pieces["+++ b/App.swift"] == .comment)
        #expect(pieces["@@ -1,2 +1,3 @@"] == .diffHunk)
        #expect(pieces["-old"] == .diffDeletion)
        #expect(pieces["+new"] == .diffAddition)
        assertValid(source, .diff)
    }

    @Test("colours shell variables and keywords")
    func shellScript() {
        let source = """
        # build
        export NAME=\"mizar\"
        if [ -n \"$HOME\" ]; then
          echo $HOME
          echo ${NAME}
        fi
        """
        let pieces = spans(in: source, language: .shell)
        #expect(pieces["# build"] == .comment)
        #expect(pieces["export"] == .keyword)
        #expect(pieces["if"] == .keyword)
        #expect(pieces["then"] == .keyword)
        #expect(pieces["fi"] == .keyword)
        #expect(pieces["$HOME"] == .property)
        #expect(pieces["${NAME}"] == .property)
        #expect(pieces["\"mizar\""] == .string)
        assertValid(source, .shell)
    }

    @Test("colours Python, SQL, Go, and a Dockerfile without leaving the string")
    func moreLanguages() {
        let python = "@decorator\ndef greet(name: str) -> str:\n    return f\"hi\"  # note\n"
        #expect(spans(in: python, language: .python)["@decorator"] == .attribute)
        #expect(spans(in: python, language: .python)["def"] == .keyword)
        #expect(spans(in: python, language: .python)["greet"] == .function)
        #expect(spans(in: python, language: .python)["str"] == .type)
        #expect(spans(in: python, language: .python)["# note"] == .comment)

        let sql = "SELECT name FROM users WHERE id = 10; -- tail\n"
        #expect(spans(in: sql, language: .sql)["SELECT"] == .keyword)
        #expect(spans(in: sql, language: .sql)["FROM"] == .keyword)
        #expect(spans(in: sql, language: .sql)["-- tail"] == .comment)
        #expect(spans(in: sql, language: .sql)["10"] == .number)

        let go = "func main() {\n\tmsg := `raw`\n\tprintln(msg)\n}\n"
        #expect(spans(in: go, language: .go)["func"] == .keyword)
        #expect(spans(in: go, language: .go)["main"] == .function)
        #expect(spans(in: go, language: .go)["`raw`"] == .string)

        let docker = "FROM swift:6\nRUN echo \"hi\"\n# done\n"
        #expect(spans(in: docker, language: .dockerfile)["FROM"] == .keyword)
        #expect(spans(in: docker, language: .dockerfile)["RUN"] == .keyword)
        #expect(spans(in: docker, language: .dockerfile)["\"hi\""] == .string)
        #expect(spans(in: docker, language: .dockerfile)["# done"] == .comment)

        let make = "NAME = mizar\nbuild: \n\techo $(NAME)\n"
        #expect(spans(in: make, language: .makefile)["NAME"] == .property)
        #expect(spans(in: make, language: .makefile)["build"] == .tag)
        #expect(spans(in: make, language: .makefile)["$(NAME)"] == .property)

        for language in [CodeSyntaxLanguage.python, .sql, .go, .dockerfile, .makefile, .java, .kotlin, .javascript, .cFamily, .markdown] {
            assertValid(python + sql + go + docker + make + "<item>1</item>\n", language)
        }
    }

    @Test("stops on a newline inside the byte budget")
    func byteBudget() {
        let line = "// " + String(repeating: "a", count: 20) + "\n"
        #expect(line.utf8.count == 24)
        let source = String(repeating: line, count: 20)
        let tokens = CodeSyntaxHighlighter.tokenize(source, language: .swift, byteLimit: 50)
        let end = tokens.map { $0.utf16Location + $0.utf16Length }.max() ?? 0
        // Two full lines fit in 50 bytes (24 + 24). A comment span stops before
        // its newline, so the last coloured unit is the final `a`, not the `\n`.
        #expect(end == 47)
        #expect(tokens.count == 2)
        #expect(tokens.allSatisfy { $0.kind == .comment })
        #expect(CodeSyntaxHighlighter.tokenize(source, language: .swift, byteLimit: 0).isEmpty)
        #expect(CodeSyntaxHighlighter.tokenize("let x = 1\n", language: .plain).isEmpty)
    }

    @Test("UTF-16 ranges survive emoji and CJK and never overlap")
    func utf16Ranges() {
        let source = "let s = \"a🎉b\" // 注释\nlet n = 0xFF\n"
        assertValid(source, .swift)
        let ns = source as NSString
        let stringToken = CodeSyntaxHighlighter.tokenize(source, language: .swift).first { token in
            ns.substring(with: NSRange(location: token.utf16Location, length: token.utf16Length)) == "\"a🎉b\""
        }
        #expect(stringToken?.kind == .string)
        let comment = CodeSyntaxHighlighter.tokenize(source, language: .swift).first { token in
            ns.substring(with: NSRange(location: token.utf16Location, length: token.utf16Length)).hasPrefix("//")
        }
        #expect(comment?.kind == .comment)
        #expect(spans(in: source, language: .swift)["0xFF"] == .number)
    }

    @Test("a punctuation soup stays inside every grammar")
    func punctuationSoup() {
        let source = String(repeating: "/* \" \\\\ ' @ # $ { } < > \\n */\n", count: 30)
        for language in CodeSyntaxLanguage.allCases {
            assertValid(source, language)
        }
    }

    // MARK: - Helpers

    private func spans(in source: String, language: CodeSyntaxLanguage) -> [String: CodeTokenKind] {
        let ns = source as NSString
        var result: [String: CodeTokenKind] = [:]
        for token in CodeSyntaxHighlighter.tokenize(source, language: language) {
            let text = ns.substring(with: NSRange(location: token.utf16Location, length: token.utf16Length))
            result[text] = token.kind
        }
        return result
    }

    private func piece(_ text: String, in source: String, language: CodeSyntaxLanguage) -> CodeTokenKind? {
        spans(in: source, language: language)[text]
    }

    private func assertValid(_ source: String, _ language: CodeSyntaxLanguage) {
        let ns = source as NSString
        var cursor = 0
        for token in CodeSyntaxHighlighter.tokenize(source, language: language) {
            #expect(token.utf16Location >= cursor)
            #expect(token.utf16Length > 0)
            #expect(token.utf16Location + token.utf16Length <= ns.length)
            _ = ns.substring(with: NSRange(location: token.utf16Location, length: token.utf16Length))
            cursor = token.utf16Location + token.utf16Length
        }
    }
}
