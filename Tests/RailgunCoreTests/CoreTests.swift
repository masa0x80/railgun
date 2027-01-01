import Foundation
import Testing
@testable import RailgunCore

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("railgun-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct CalculatorTests {
    @Test(arguments: [
        ("1+2*3", "7"), ("(1+2)*3", "9"), ("0.1+0.2", "0.3"), ("1-0.9", "0.1"), ("-2^2", "-4"),
        ("2^3^2", "512"), ("2^-1", "0.5"), ("2**10", "1024"), ("10/4", "2.5"), ("10%3", "1"),
        ("200+10%", "220"), ("200-10%", "180"), ("50%", "0.5"), ("200*10%", "20"),
        ("1,234*2", "2468"), ("2(3+4)", "14"), ("sqrt(16)+1", "5"), ("sin(pi)", "0"), ("log(1000)", "3"),
        ("１＋２", "3"), ("6÷2×3", "9"), ("5ー3", "2"), ("6・2", "3"), ("1e3+1", "1001"), ("1+1=", "2"),
        ("100000*100000", "10000000000"), ("1/3", "0.333333333333333"), ("1 - 1", "0"),
    ])
    func evaluates(input: String, expected: String) throws {
        #expect(Calculator.format(try #require(Calculator.evaluate(input))) == expected)
    }

    @Test(arguments: ["", "5", "-5", "e", "pi", "1password", "safari", "1+", "(1", "1/0", "1..2", "foo(1)", "3 4"])
    func rejects(input: String) {
        #expect(Calculator.evaluate(input) == nil)
    }

    @Test func survivesDeepNesting() {
        #expect(Calculator.evaluate(String(repeating: "(", count: 499) + "1") == nil)
        #expect(Calculator.evaluate("2" + String(repeating: "^2", count: 249)) == nil)
    }

    @Test func groupsDigits() {
        #expect(Calculator.format(1234567.5, grouping: true) == "1,234,567.5")
        #expect(Calculator.format(-123456, grouping: true) == "-123,456")
        #expect(Calculator.format(999, grouping: true) == "999")
    }
}

@Suite struct FuzzyMatcherTests {
    private func score(_ query: String, _ candidate: String) -> Int? {
        FuzzyMatcher.score(query: query, candidates: [candidate])
    }

    @Test func ranksBetterMatchesHigher() throws {
        let exact = try #require(score("safari", "Safari"))
        let prefix = try #require(score("saf", "Safari"))
        let word = try #require(score("code", "Visual Studio Code"))
        let initials = try #require(score("vsc", "Visual Studio Code"))
        let middle = try #require(score("far", "Safari"))
        #expect(exact > prefix && prefix > word && word > middle && middle > initials)
    }

    @Test func handlesJapanese() {
        #expect(score("めも", "メモ") != nil)
        #expect(score("ｓａｆ", "Safari") != nil)
    }

    @Test func rejectsUnrelated() {
        #expect(score("xyz", "Safari") == nil)
        #expect(score("sfr", "Safari") == nil)
        #expect(score("chrome zoom", "Google Chrome") == nil)
        #expect(score("chrome google", "Google Chrome") != nil)
    }
}

@Suite struct MeetingLinkTests {
    @Test func findsZoomInNotes() throws {
        let notes = "参加: https://example.zoom.us/j/123456789?pwd=abc.1&amp;x=1。\n電話: https://zoom.us/u/xyz"
        let link = try #require(MeetingLink.detect(in: [nil, "会議室A", notes]))
        #expect(link.service == .zoom)
        #expect(link.url.absoluteString == "https://example.zoom.us/j/123456789?pwd=abc.1&x=1")
        #expect(link.zoomAppURL?.absoluteString
            == "zoommtg://example.zoom.us/join?action=join&confno=123456789&pwd=abc.1")
    }

    @Test func findsMeet() {
        let link = MeetingLink.detect(in: ["<a href=\"https://meet.google.com/abc-defg-hij\">参加</a>"])
        #expect(link?.service == .googleMeet)
        #expect(link?.url.absoluteString == "https://meet.google.com/abc-defg-hij")
        #expect(link?.zoomAppURL == nil)
    }

    @Test func unwrapsGoogleRedirect() {
        let link = MeetingLink.detect(in: ["https://www.google.com/url?q=https%3A%2F%2Fzoom.us%2Fj%2F99&sa=D"])
        #expect(link?.url.absoluteString == "https://zoom.us/j/99")
    }

    @Test(arguments: [
        "https://zoom.us.evil.com/j/1", "https://evilzoom.us/j/1", "https://zoom.us@evil.com/j/1",
        "https://zoom.us/pricing", "https://meet.google.com/", "https://example.com/meet.google.com/abc-defg-hij",
    ])
    func rejectsOthers(text: String) {
        #expect(MeetingLink.detect(in: [text]) == nil)
    }
}

@Suite struct ScriptCommandTests {
    private let source = """
        #!/bin/bash
        # あいさつする
        # [railgun]
        # title = "Say Hello"
        # mode = "compact"
        # packageName = "Demo"
        # icon = "👋"
        # needsConfirmation = true
        # currentDirectoryPath = ".."
        #
        # arguments = [
        #   { placeholder = "Name", percentEncoded = true }, # 名前
        #   { placeholder = "Lang", optional = true, choices = [{ title = "日本語", value = "ja" }, "en"] },
        #   { placeholder = "Token", type = "password" },
        # ]

        # ここは説明
        echo first
        printf '\\033[31m%s\\033[0m:%s' "$1" "$2"
        """

    private func parse(_ source: String) throws -> ScriptCommand? {
        try ScriptCommand(file: URL(fileURLWithPath: "/tmp/a/hello.sh"), source: source)
    }

    @Test func parsesMetadata() throws {
        let command = try #require(try parse(source))
        #expect(command.title == "Say Hello")
        #expect(command.mode == .compact)
        #expect(command.packageName == "Demo")
        #expect(command.icon == "👋")
        #expect(command.needsConfirmation)
        #expect(command.workingDirectory.path == "/tmp")
        #expect(command.arguments.map(\.type) == [.text, .dropdown, .password])
        #expect(command.arguments.map(\.isOptional) == [false, true, false])
        #expect(command.arguments[0].percentEncoded && !command.arguments[1].percentEncoded)
        #expect(command.arguments[1].choices.map(\.title) == ["日本語", "en"])
        #expect(command.arguments[1].choices.map(\.value) == ["ja", "en"])
    }

    @Test func parsesOtherCommentStyles() throws {
        let command = try parse("// [railgun]\r\n// title = \"T\"\r\n// mode = \"inline\"\r\n// refreshTime = \"5m\"\r\nx")
        #expect(command?.mode == .inline)
        #expect(command?.refreshInterval == 300)
        #expect(ScriptCommand.parseInterval("1s") == 10)
        #expect(try parse("-- [railgun]\n-- title = 'T'\n-- mode = 'inline'")?.mode == .compact)
        #expect(try parse("#[railgun]\n#title = 'T'")?.mode == .silent)
    }

    @Test func rejectsPlainAndBrokenScripts() throws {
        #expect(try parse("#!/bin/bash\necho hi") == nil)
        #expect(try parse("echo '[railgun]'") == nil)
        let error = #expect(throws: TOMLError.self) { try parse("#!/bin/bash\n\n# [railgun]\n# title = T") }
        #expect(error?.line == 4)
        for body in ["mode = 'silent'", "title = 'T'\n# mode = 'x'", "title = 'T'\n# refreshTime = '5'",
                     "title = 'T'\n# arguments = [{}, {}, {}, {}]", "title = 'T'\n# arguments = [{ type = 'dropdown' }]"] {
            #expect(throws: (any Error).self) { try parse("# [railgun]\n# " + body) }
        }
    }

    @Test func scansAndRunsWithoutExecutablePermission() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let nested = directory.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try source.write(to: nested.appendingPathComponent("hello.sh"), atomically: true, encoding: .utf8)
        try "# [railgun]".write(to: directory.appendingPathComponent("broken.sh"), atomically: true, encoding: .utf8)
        try "plain".write(to: directory.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let (commands, errors) = ScriptCommand.scan(directories: [directory])
        #expect(commands.count == 1 && errors.map(\.file.lastPathComponent) == ["broken.sh"])
        let result = await ScriptExecution(command: try #require(commands.first), arguments: ["a b", "ja", "t"]).run()
        #expect(result.succeeded)
        #expect(result.firstLine == "first")
        #expect(result.lastLine == "a%20b:ja")
    }

    private func run(_ body: String, timeout: Duration? = nil) async throws -> ScriptExecution.Result {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("s.sh")
        let text = "#!/bin/bash\n# [railgun]\n# title = \"T\"\n" + body
        try text.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let execution = ScriptExecution(command: try #require(try ScriptCommand(file: file, source: text)), arguments: [])
        if let timeout {
            Task {
                try? await Task.sleep(for: timeout)
                execution.cancel()
            }
        }
        return await execution.run()
    }

    @Test func reportsFailure() async throws {
        let result = try await run("echo oops >&2; exit 3")
        #expect(result.exitCode == 3)
        #expect(result.lastLine == "oops")
    }

    @Test func doesNotWaitForBackgroundChildren() async throws {
        let start = Date()
        #expect(try await run("sleep 5 &\necho done").lastLine == "done")
        #expect(Date().timeIntervalSince(start) < 4)
    }

    @Test func cancels() async throws {
        let start = Date()
        #expect(try await run("exec sleep 5", timeout: .milliseconds(200)).succeeded == false)
        #expect(Date().timeIntervalSince(start) < 4)
    }
}

@Suite struct SnippetTests {
    private let renderer = SnippetRenderer(
        clipboard: "{date}", now: Date(timeIntervalSince1970: 0),
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt)

    @Test func rendersPlaceholders() {
        #expect(renderer.render(#"{date format="yyyy-MM-dd"}"#).text == "1970-01-01")
        #expect(renderer.render(#"{date offset="+1d +2h" format="yyyy-MM-dd HH"}"#).text == "1970-01-02 02")
        #expect(renderer.render("{day} {unknown} {").text == "Thursday {unknown} {")
        #expect(renderer.render("<{clipboard}>").text == "<{date}>")
    }

    @Test func fillsNamedPlaceholders() {
        func names(_ text: String) -> [String] { Snippet(name: "", text: text).placeholders }
        #expect(names("a {?B_1} {? 名前 } {?B_1} {?new-name x} {?C:\\d}") == ["B_1", "名前", "new-name x", "C:\\d"])
        #expect(names("${V##{?pattern}} (?<={?BEFORE}).+(?={?AFTER}) {{?x}}") == ["pattern", "BEFORE", "AFTER", "x"])
        // シェルやテンプレートの記法は、入力欄にせずそのまま残す
        for text in ["echo ${?} {?} {? }", "{{.Names}} ${{ a.b }} ${V:-x} {a,b}", "cat <<'EOF'>>f", #"grep '\<a\>' \1"#, "{?a\nb}"] {
            #expect(names(text).isEmpty)
            #expect(renderer.render(text).text == text)
        }
        #expect(renderer.render("${V/{?p}/{?r}}", values: ["p": "a", "r": "{?p}"]).text == "${V/a/{?p}}")
        // 入力した値の中は展開しない。値がないものは残す
        #expect(renderer.render("{day} {?a}{cursor} {?b}", values: ["a": "{date}{cursor}"])
            == .init(text: "Thursday {date}{cursor} {?b}", cursorOffsetFromEnd: 5, placesCursor: true))
        // 波かっこそのものは \{ と \} で書く
        #expect(names(#"\{?a} {?b\} {?c\}\{d}"#) == ["c}{d"])
        #expect(renderer.render(#"\{?a\} \{date} \\{ {?c\}\{d}{cursor}{}"#, values: ["c}{d": #"\{"#])
            == .init(text: #"{?a} {date} \{ \{{}"#, cursorOffsetFromEnd: 2, placesCursor: true))
    }

    @Test func placesCursorAtFirstUnfilledValue() {
        func offset(_ text: String, _ unfilled: Set<String>) -> Int {
            renderer.render(text, values: ["a": "?a", "b": "?b"], unfilled: unfilled).cursorOffsetFromEnd
        }
        #expect(offset("x {?a} {?b} {?a}!", ["a", "b"]) == 7)
        #expect(offset("x {?a} {?b} {?a}!", ["b"]) == 4)
        #expect(offset("x {?a}", ["a"]) == 0)
        #expect(renderer.render("x {?a} {?b} {?a}!", values: ["a": "?a", "b": "?b"], unfilled: ["a", "b"]).text == "x  ?b ?a!")
        // {cursor} より優先し、未入力がなければ {cursor} に従う
        #expect(offset("{cursor}x {?a} y", ["a"]) == 2)
        #expect(offset("{cursor}x {?a} y", []) == 6)
        #expect(renderer.render("x{cursor}").placesCursor && !renderer.render("x").placesCursor)
    }

    @Test func shellKeywords() {
        func fields(_ snippets: (keyword: String?, text: String)...) -> [String] {
            ShellKeywords.text(for: snippets.map { Snippet(name: $0.text, text: $0.text, keyword: $0.keyword) })
                .components(separatedBy: "\0")
        }
        #expect(fields(("gst", "git status"), (nil, "x"), ("gst", "あとのもの")) == ["gst", "1", "git status", "", ""])
        #expect(fields(("w", "x {cursor} y")) == ["w", "", "x ", " y", ""])
        #expect(fields(("e", "tail {cursor}")) == ["e", "", "tail ", "", ""])
        #expect(fields(("r", "a {?x=@} {?y} {?z}")) == ["r", "?", "a @ ", " ?z", ""])
        #expect(fields(("d", "a {?x=@}")) == ["d", "?", "a @", "", ""])
        #expect(fields(("t", "{date format=\"yyyy\"}"), ("c", "{clipboard}")) == [""])
    }

    @Test func readsDefaultValues() {
        let snippet = Snippet(name: "", text: #"{?a} {?a=1} {?a=2} {? b = x=y } {?c=} {?d=\{1\}} {?=e}"#)
        #expect(snippet.placeholders == ["a", "b", "c", "d"])
        #expect(snippet.defaultValues == ["a": "1", "b": "x=y", "d": "{1}"])
        #expect(renderer.render(snippet.text, values: ["a": "A", "b": "B", "c": "C", "d": "D"]).text == "A A A B C D {?=e}")
    }

    @Test func readsChoices() {
        let snippet = Snippet(name: "", text: #"{?m= GET | POST||GET|a=b} {?m} {?p=a\|b} {?q=x\|y|\{z\}|\d} {?r=one|}"#)
        #expect(snippet.placeholders == ["m", "p", "q", "r"])
        #expect(snippet.choices == ["m": ["GET", "POST", "a=b"], "q": ["x|y", "{z}", #"\d"#]])
        #expect(snippet.defaultValues == ["m": "GET", "p": "a|b", "q": "x|y", "r": "one"])
    }

    @Test func tracksCursor() {
        #expect(renderer.render("ab{cursor}cd👨‍👩‍👧") == .init(text: "abcd👨‍👩‍👧", cursorOffsetFromEnd: 3, placesCursor: true))
        #expect(renderer.render("abc").cursorOffsetFromEnd == 0)
    }

    @Test func readsAndWritesFile() throws {
        let texts = ["a@example.com", "1 \"行\" 目\n\n  3 行目\n", "\\d \"\"\"\"\n\"", "\n先頭", "a\r\nb", "\"\"\"", "末尾\\\n\t"]
        for (keyword, tags) in [(nil, []), (";k", []), (nil, ["git", "a \"b\""]), (";k", ["作業"])] as [(String?, [String])] {
            let snippets = texts.enumerated().map { Snippet(name: "n \($0)", text: $1, keyword: keyword, tags: tags) }
            let decoded = try SnippetFile.decode(SnippetFile.text(for: snippets))
            #expect(decoded.inheritingIDs(from: snippets) == snippets)
        }
        let text = """
        plain = "a"
        "複数 行" = { keyword = ";k", text = \"""
        1 "行" 目
        2\""" }

        """
        let snippets = try SnippetFile.decode(text)
        #expect(snippets.map(\.name) == ["plain", "複数 行"] && snippets.map(\.keyword) == [nil, ";k"])
        #expect(snippets.map(\.text) == ["a", "1 \"行\" 目\n2"] && SnippetFile.text(for: snippets) == text)
        #expect(try SnippetFile.decode("z = 'a'\n[b]\ntext = 'b'\n[a]\ntext = 'c'").map(\.name) == ["z", "b", "a"])
        #expect(try SnippetFile.decode("").isEmpty)
        for broken in ["a = 'a'\nb = 1", "a = 'a'\nb = { keyword = 'k' }", "a = 'a'\nb = { keyword = 1, text = 'b' }",
                       "a = 'a'\nb = { tags = 'x', text = 'b' }", "a = 'a'\nb = { tags = [1], text = 'b' }"] {
            #expect(#expect(throws: TOMLError.self) { try SnippetFile.decode(broken) }?.line == 2)
        }
    }

    @Test func splitsTags() {
        #expect(Snippet.tags(from: " git, 作業 、git,, a b ") == ["git", "作業", "a b"])
        #expect(Snippet.tags(from: " , ").isEmpty)
    }

    @Test func updatesOnlyChangedSnippets() throws {
        let text = """
        # 先頭
        a = "1" # 1 つ目

        # 2 つ目
        "b 2" = \"""
        x
        y\"""
        c = { text = '3', keyword = 'k' } # 本文
        """
        func update(_ text: String, _ change: (inout [Snippet]) -> Void) throws -> String {
            let old = try SnippetFile.decode(text)
            var new = old
            change(&new)
            let updated = try SnippetFile.updated(text, from: old, to: new)
            #expect(try SnippetFile.decode(updated).inheritingIDs(from: new) == new)
            return updated
        }
        #expect(try update(text) { $0[0].name = "a.b"; $0[0].text = "\n4" }
            == text.replacing("a = \"1\"", with: "\"a.b\" = \"\"\"\n\n4\"\"\""))
        #expect(try update(text) { $0[1].keyword = "k2" }
            == text.replacing("= \"\"\"\nx\ny\"\"\"", with: "= { keyword = \"k2\", text = \"\"\"\nx\ny\"\"\" }"))
        #expect(try update(text) { $0[0].tags = ["git", "x"] }
            == text.replacing("a = \"1\"", with: "a = { tags = [\"git\", \"x\"], text = \"1\" }"))
        #expect(try update("a = { tags = ['x'], text = '1' } # メモ\n") { $0[0].tags = [] } == "a = \"1\" # メモ\n")
        #expect(try update(text) { $0[2].keyword = nil } == text.replacing("{ text = '3', keyword = 'k' }", with: "\"3\""))
        #expect(try update(text) { $0.remove(at: 1) } == text.replacing("\"b 2\" = \"\"\"\nx\ny\"\"\"\n", with: ""))
        #expect(try update(text) { $0.append(.init(name: "d", text: "4")) } == text + "\nd = \"4\"\n")
        #expect(try update("") { $0 = [.init(name: "d", text: "4")] } == "d = \"4\"\n")
        #expect(try update("# メモ\n") { $0 = [.init(name: "d", text: "4")] } == "# メモ\n\nd = \"4\"\n")
        #expect(try update("[a]\nkeyword = 'k'\ntext = '1' # x\n") { $0[0].name = "b"; $0[0].keyword = "k2" }
            == "[b]\nkeyword = \"k2\"\ntext = '1' # x\n")
        #expect(try update("[a]\ntext = '1'\n") { $0[0].keyword = "k" } == "a = { keyword = \"k\", text = \"1\" }\n")
        _ = try update(text) { $0 = [] }
        _ = try update(text) { ($0[0].name, $0[2].name) = ($0[2].name, $0[0].name) }
        #expect(throws: TOMLError.self) { try update(text) { $0[1].name = "a" } }
    }

    @Test func tracksKeywords() {
        let snippets = [Snippet(name: "a", text: "", keyword: ";ad"), Snippet(name: "b", text: "", keyword: "sig")]
        func type(_ text: String) -> String? {
            // 0.1 秒間隔で入力し、「…」では 0.4 秒あける
            var tracker = KeywordTracker()
            var time = 0.0
            for character in text {
                time += character == "…" ? 0.3 : 0.1
                switch character {
                case "…": break
                case "⌫": tracker.deleteBackward()
                default: tracker.type(String(character), at: time)
                }
            }
            return tracker.match(in: snippets)?.name
        }
        #expect(type("hello;ad") == "a")
        #expect(type(";ax⌫d") == "a" && type(";adx⌫") == "a")
        #expect(type(";adx") == nil && type(";ad ") == nil)
        #expect(type("sig") == "b")
        #expect(type("my sig") == "b")
        #expect(type("design") == nil && type("asig") == nil)
        // ページャーを q で閉じた後など、間をあけて入力したものは単語の始まりとみなす
        #expect(type("q…sig") == "b" && type("qs…ig") == nil && type("q…asig") == nil)
        #expect(type(String(repeating: "a", count: 200) + " sig") == "b")
    }
}

@Suite struct StorageTests {
    @Test func clipboardHistoryDeduplicatesPrunesAndPersists() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ClipboardHistory(directory: directory, maxItems: 2)
        history.add(text: "a", sourceApp: "X")
        history.togglePin(id: history.items[0].id)
        history.add(text: "b", sourceApp: nil)
        history.add(text: "a", sourceApp: nil)
        #expect(history.items.map(\.searchText) == ["a", "b"])
        #expect(history.items[0].isPinned)
        history.add(text: "  \n", sourceApp: nil)
        history.add(text: "c", sourceApp: nil)
        history.add(text: "d", sourceApp: nil)
        #expect(history.items.map(\.searchText) == ["d", "c", "a"])

        let reloaded = ClipboardHistory(directory: directory, maxItems: 2)
        #expect(reloaded.items == history.items)
        let mode = try FileManager.default.attributesOfItem(
            atPath: directory.appendingPathComponent("history.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        reloaded.prune(now: Date().addingTimeInterval(31 * 86400))
        #expect(reloaded.items.map(\.searchText) == ["a"])
    }

    @Test func removesUnreferencedImages() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ClipboardHistory(directory: directory)
        history.add(png: Data([1, 2, 3]), sourceApp: nil)
        guard case .image(let name) = history.items[0].content else { Issue.record("画像でない"); return }
        #expect(FileManager.default.fileExists(atPath: history.imageURL(fileName: name).path))
        history.removeAllUnpinned()
        #expect(!FileManager.default.fileExists(atPath: history.imageURL(fileName: name).path))
    }

    @Test func keepsRichTextUntilDeleted() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ClipboardHistory(directory: directory)
        let rich = ["public.rtf": Data([1]), "public.html": Data([2])]
        history.add(text: "a", rich: rich, sourceApp: nil)
        history.add(text: "a", sourceApp: nil)
        let reloaded = ClipboardHistory(directory: directory)
        #expect(reloaded.items.count == 1 && reloaded.richData(for: reloaded.items[0]) == rich)

        reloaded.add(text: "big", rich: ["public.html": Data(count: ClipboardHistory.maxRichBytes + 1)], sourceApp: nil)
        #expect(reloaded.items[0].richFileName == nil)
        reloaded.removeAllUnpinned()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("rich").path).isEmpty)
    }

    @Test func readsHistoryWithoutRichText() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","content":{"text":{"_0":"old"}},"date":0,"isPinned":true}"#
        #expect(try JSONDecoder().decode(ClipboardItem.self, from: Data(json.utf8)).richFileName == nil)
    }

    @Test func partialConfigUsesDefaults() throws {
        let config = try TOMLFile.decode(Config.self, from: "[clipboard]\nmaxItems = 10")
        #expect(config.clipboard.maxItems == 10 && config.tabs.maxImages == 16)
        #expect(try TOMLFile.decode(Config.self, from: "[tabs]\nmaxImages = 4").tabs.maxImages == 4)
        #expect(config.clipboard.enabled && config.hotkeys.launcher == "option+space")
    }

    @Test func distinguishesOmittedAndEmptyHotkeys() throws {
        let omitted = try TOMLFile.decode(Config.self, from: "[hotkeys]")
        #expect(omitted.hotkeys.launcher == "option+space")
        let disabled = try TOMLFile.decode(Config.self, from: "hotkeys.launcher = ''")
        #expect(disabled.hotkeys.launcher == nil)
        #expect(try TOMLFile.decode(Config.self, from: TOMLFile.text(for: disabled)) == disabled)
    }

    @Test func writesThroughSymlinks() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = directory.appendingPathComponent("real.json")
        let link = directory.appendingPathComponent("link.json")
        try "[]".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try JSONFile.write(["x"], to: link)
        #expect(try JSONFile.read([String].self, from: real) == ["x"])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }

    @Test func parsesHotkeys() {
        #expect(Hotkey("option+space")?.keyCode == 49)
        #expect(Hotkey("Cmd + Shift + V")?.modifiers == 0x0300)
        #expect(Hotkey("f5") != nil)
        #expect(Hotkey(keyCode: 9, modifiers: 0x0300)?.text == "shift+cmd+v")
        #expect(Hotkey(keyCode: 9, modifiers: 0x0300)?.symbol == "⇧⌘V")
        #expect(Hotkey("option+space")?.symbol == "⌥Space")
        #expect(Hotkey(keyCode: 9, modifiers: 0) == nil)
        #expect(Hotkey("a") == nil)
        #expect(Hotkey("shift+a") == nil)
        #expect(Hotkey("cmd") == nil)
        #expect(Hotkey("cmd+nope") == nil)
    }

    @Test func usageDecays() {
        var usage = Usage()
        let now = Date()
        usage.record("x", now: now)
        #expect(usage.bonus("x", now: now) == 40)
        #expect(usage.bonus("x", now: now.addingTimeInterval(7 * 86400)) == 20)
        #expect(usage.bonus("y") == 0)
    }

    @Test func findsNextOccurrence() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        func date(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 9))! }
        func next(_ rule: Recurrence, _ from: Date) -> Date? {
            rule.daysUntilNext(after: from, calendar: calendar).map { calendar.date(byAdding: .day, value: $0, to: from)! }
        }
        // 2027-01-04 は月曜日
        #expect(next(.init(.daily, interval: 3), date(2027, 1, 30)) == date(2027, 2, 2))
        #expect(next(.init(.weekly), date(2027, 1, 4)) == date(2027, 1, 11))
        #expect(next(.init(.weekly, interval: 2, weekdays: [2, 5]), date(2027, 1, 4)) == date(2027, 1, 7))
        #expect(next(.init(.weekly, interval: 2, weekdays: [2, 5]), date(2027, 1, 7)) == date(2027, 1, 18))
        #expect(next(.init(.monthly), date(2027, 1, 31)) == date(2027, 3, 31))
        #expect(next(.init(.monthly, monthDays: [1, 15]), date(2027, 1, 15)) == date(2027, 2, 1))
        #expect(next(.init(.yearly), date(2028, 2, 29)) == date(2032, 2, 29))
        #expect(next(.init(.daily, end: date(2027, 1, 5)), date(2027, 1, 4)) == date(2027, 1, 5))
        #expect(next(.init(.daily, end: date(2027, 1, 5)), date(2027, 1, 5)) == nil)
    }

    @Test func findsSettingsPanes() throws {
        let panes = SettingsPane.scan(languages: ["ja-JP"])
        #expect(Set(panes.map(\.id)).count == panes.count)
        let displays = try #require(panes.first { $0.id == "com.apple.Displays-Settings.extension" })
        #expect(displays.name == "ディスプレイ" && displays.otherNames == ["Displays"])
        #expect(displays.url.absoluteString == "x-apple.systempreferences:com.apple.Displays-Settings.extension")
        #expect(panes.contains { $0.name == "Wi-Fi" })
        let battery = try #require(panes.first { $0.id == "com.apple.Battery-Settings.extension" })
        #expect(battery.name == "バッテリー" && battery.iconPath == nil)
        // 英語が優先でも、次に優先する日本語の名前で探せる
        let english = SettingsPane.scan(languages: ["en-US", "ja-JP"])
        #expect(english.contains { $0.name == "Displays" && $0.otherNames == ["ディスプレイ"] })
        #expect(english.contains { $0.name == "Apple Account" && $0.otherNames.isEmpty })
        #expect(english.contains { $0.name == "Wallpaper" && $0.otherNames == ["壁紙"] })
        #expect(english.contains { $0.name == "Battery" && $0.otherNames == ["バッテリー"] })
    }

    @Test func findsInstalledApps() {
        let apps = InstalledApp.scan()
        #expect(apps.contains { $0.fileName == "Calculator" })
        #expect(apps.contains { $0.fileName == "Finder" })
    }

    @Test func parsesDictionaryMarkup() {
        let paragraphs = DictionaryMarkup.parse("""
            <html><head><style>a{}</style></head><body><entry><span class="hg x_xh0"><span class="hw">run </span>\
            <span> | </span><span> | rən | </span></span><span class="se1 x_xd0"><span class="posg x_xdh">verb </span>\
            <span class="x_xd1"><span class="x_xdh">1 </span><span class="x_xd2">move &amp; go: <span class="eg">I run.</span></span></span>\
            </span></entry></body></html>
            """)
        #expect(paragraphs?.map(\.text) == ["run | rən |", "verb", "1 move & go: I run."])
        #expect(paragraphs?.map(\.indent) == [0, 0, 1])
        #expect(paragraphs?.last?.runs.map(\.style) == [.label, .body, .example])
        #expect(DictionaryMarkup.parse("<broken") == nil)
    }

    @Test func readsDatesFromText() throws {
        let calendar = Calendar.current
        let dentist = try #require(DateText.parse("明日10時に歯医者"))
        #expect(dentist.title == "歯医者" && dentist.hasTime && dentist.end == nil)
        #expect(calendar.isDateInTomorrow(dentist.start) && calendar.component(.hour, from: dentist.start) == 10)

        let dayOnly = try #require(DateText.parse("明日 歯医者"))
        #expect(dayOnly.title == "歯医者" && !dayOnly.hasTime)

        let meeting = try #require(DateText.parse("打ち合わせ 1/15 14:00-15:30"))
        #expect(meeting.title == "打ち合わせ" && meeting.end?.timeIntervalSince(meeting.start) == 5400)

        let now = Date()
        let call = try #require(DateText.parse("30分後に電話", now: now))
        #expect(call.title == "電話" && call.hasTime && call.start.timeIntervalSince(now) == 1800)

        #expect(DateText.parse("明日")?.title == "明日")
        #expect(DateText.parse("tomorrow 3pm dentist")?.hasTime == true)
        #expect(DateText.parse("牛乳を買う") == nil)
    }
}

@Suite struct TOMLTests {
    @Test func parsesValues() throws {
        let text = #"""
        # コメント
        title = "a\tb \u3042 # 文字" # 行末
        path = 'C:\x'
        lines = """
        one
        two \
            three"""
        count = 1_000
        hex = 0xFF
        ratio = -1.5e2
        on = true
        list = [
          1, # 途中のコメント
          2,
        ]
        a.b = "dotted"

        [table."key with.dot"]
        inline = { x = 1, y.z = [] }
        """#
        #expect(try TOMLDocument(text).root == .table([
            "title": .string("a\tb あ # 文字"), "path": .string("C:\\x"), "lines": .string("one\ntwo three"),
            "count": .integer(1000), "hex": .integer(255), "ratio": .float(-150), "on": .bool(true),
            "list": .array([.integer(1), .integer(2)]), "a": .table(["b": .string("dotted")]),
            "table": .table(["key with.dot": .table([
                "inline": .table(["x": .integer(1), "y": .table(["z": .array([])])]),
            ])]),
        ]))
        #expect(try TOMLDocument("a = 1\r\n[b]\r\nc = 2\r\n").root
            == .table(["a": .integer(1), "b": .table(["c": .integer(2)])]))
    }

    @Test(arguments: [
        ("a = 1\na = 2", 2), ("[a]\n[a]", 2), ("a = { b = 1 }\n[a]", 2), ("a = { b = 1 }\na.c = 1", 2),
        ("a.b = 1\n[a]", 2), ("a = 1\n[a.b]", 2), ("\na = option", 2), ("a = \"x\nb = 1", 1), ("a = 1 b = 2", 1),
        ("a =", 1), ("a = [1", 1), ("a = 010", 1), ("a = \"\\q\"", 1), ("[[a]]", 1), ("a = 2026-01-01", 1),
        ("a:b = 1", 1), ("a = { b = 1, b = 2 }", 1),
    ])
    func reportsErrorLine(text: String, line: Int) {
        let error = #expect(throws: TOMLError.self) { try TOMLDocument(text) }
        #expect(error?.line == line)
    }

    @Test func writesReadableConfig() throws {
        var config = Config()
        config.shortcuts = ["app:/a \"b\".app": .init(alias: "a\\", hotkey: "cmd+a"), "x": .init(alias: "x")]
        let text = try TOMLFile.text(for: config)
        #expect(try TOMLFile.decode(Config.self, from: text) == config)
        #expect(text.hasPrefix("scriptDirectories = [\"~/.config/railgun/scripts\"]\nsnippetExpansion = true\n\n[clipboard]\n"))
        #expect(text.hasSuffix("[shortcuts]\n\"app:/a \\\"b\\\".app\" = { alias = \"a\\\\\", hotkey = \"cmd+a\" }\nx = { alias = \"x\" }\n\n[tabs]\nmaxImages = 16\n"))
    }

    private func update(_ text: String, _ change: (inout Config) -> Void) throws -> String {
        let old = try TOMLFile.decode(Config.self, from: text)
        var new = old
        change(&new)
        let updated = try TOMLFile.updated(text, from: old, to: new)
        #expect(try TOMLFile.decode(Config.self, from: updated) == new)
        return updated
    }

    @Test func updatesOnlyChangedValues() throws {
        let text = """
        # 先頭
        unknown = 1

        [shortcuts]
        # 履歴
        "command:clipboard" = { alias = "cb" } # よく使う
        b = { alias = "b" }

        # ランチャー
        [hotkeys]
        launcher = 'cmd+space' # 起動
        """
        #expect(try update(text) { config in
            config.shortcuts["command:clipboard"]?.hotkey = "cmd+v"
            config.shortcuts["b"] = nil
            config.shortcuts["c"] = .init(alias: "c")
            config.hotkeys.launcher = nil
            config.scriptDirectories = ["~/s"]
        } == """
        # 先頭
        unknown = 1
        scriptDirectories = ["~/s"]

        [shortcuts]
        # 履歴
        "command:clipboard" = { alias = "cb", hotkey = "cmd+v" } # よく使う
        c = { alias = "c" }

        # ランチャー
        [hotkeys]
        launcher = "" # 起動
        """)
    }

    @Test func resolvesSnippetFiles() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(config: root, data: root)
        var config = Config()
        #expect(config.snippetFileURLs(in: paths) == [paths.snippetsFile])
        #expect(try !TOMLFile.text(for: config).contains("snippetFiles"))
        config.snippetFiles = []
        #expect(config.snippetFileURLs(in: paths) == [paths.snippetsFile])
        try "".write(to: paths.snippetsFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.toml"), withDestinationURL: paths.snippetsFile)
        config = try TOMLFile.decode(Config.self, from: "snippetFiles = ['snippets.toml', 'link.toml', '~/a.toml', '/b/../c.toml']")
        #expect(config.snippetFileURLs(in: paths).map(\.path)
            == [paths.snippetsFile.standardizedFileURL.path, NSHomeDirectory() + "/a.toml", "/c.toml"])
    }

    @Test func updatesOtherStyles() throws {
        // 見出しで書いた項目
        #expect(try update("[shortcuts.a]\nalias = \"a\" # x\n\n[shortcuts.b]\nalias = \"b\"") { config in
            config.shortcuts["a"]?.hotkey = "cmd+a"
            config.shortcuts["b"] = nil
        } == "[shortcuts.a]\nalias = \"a\" # x\nhotkey = \"cmd+a\"\n\n")
        // ドットでつないだ項目
        #expect(try update("shortcuts.a.alias = \"a\" # x\n[clipboard]\nmaxDays = 3") { config in
            config.shortcuts["b"] = .init(alias: "b")
        } == "shortcuts.a.alias = \"a\" # x\nshortcuts.b = { alias = \"b\" }\n[clipboard]\nmaxDays = 3")
        // まだ何も書いていないファイル
        #expect(try update("# メモ") { config in config.shortcuts["a"] = .init(alias: "a") }
            == "# メモ\n\n[shortcuts]\na = { alias = \"a\" }\n")
        #expect(try update("[clipboard]\nmaxDays = 3\n") { config in config.scriptDirectories = [] }
            == "scriptDirectories = []\n\n[clipboard]\nmaxDays = 3\n")
    }
}

@Suite struct OpenTabTests {
    @Test func readsRexTabs() throws {
        #expect(try OpenTab.rexSessionIDs(Data(#"{"sessions":[{"session_id":"session:1","label":"main"}]}"#.utf8)) == ["session:1"])
        let json = """
            {"session_id": "session:1", "label": "main", "windows": [
                {"window_id": "window:1", "label": "\u{F03A4}  railgun ‹ masa0x80", "layers": [
                    {"blocks": [{"block_id": "1", "label": "shell"}, {"block_id": "2", "label": "テストの実行"}]}, {"blocks": [{"block_id": "3", "label": "テストの実行"}]}]},
                {"window_id": "window:2", "layers": [{"blocks": [{"block_id": "4", "label": "vim"}]}]}]}
            """
        #expect(try OpenTab.rexTabs(Data(json.utf8)) == [
            OpenTab(id: "window:1", windowID: "session:1", title: "railgun ‹ masa0x80", detail: "main · テストの実行",
                    panes: [.init(id: "1", label: "shell"), .init(id: "2", label: "テストの実行"), .init(id: "3", label: "テストの実行")]),
            OpenTab(id: "window:2", windowID: "session:1", title: "vim", detail: "main", panes: [.init(id: "4", label: "vim")]),
        ])
    }

    @Test func addsRexStatusToTabs() throws {
        let tabs = [["1", "2"], ["3"], ["4"]].map { ids in
            OpenTab(id: ids[0], windowID: "s", title: "", panes: ids.map { .init(id: $0, label: "") })
        }
        let json = #"""
            {"count": 4, "records": [{"block_id": "1", "state": "done"}, {"block_id": "2", "state": "blocked", "msg": "許可"},
                {"block_id": "3", "state": "working"}, {"block_id": "4", "state": "未知"}]}
            """#
        #expect(try OpenTab.addingRexStatus(Data(json.utf8), to: tabs).map(\.status)
            == [.init(state: .blocked, message: "許可"), .init(state: .working), nil])
        #expect(try OpenTab.addingRexStatus(Data(#"{"count": 0, "records": {}}"#.utf8), to: tabs) == tabs)
    }

    @Test func readsColoredScreen() {
        let screen = TerminalScreen(
            "古い行\r\n\u{1B}[0m\u{1B}[1m\u{1B}[38;5;2mA\u{1B}[0m \u{1B}[38;2;1;2;3;48:2::4:5:6mB\r\n\u{1B}[0;7mC\u{1B}[27m\u{F03A4}漢\u{1B}]8;;https://a\u{1B}\\D\r\n\u{1B}[0m  \r\n",
            palette: "\u{1B}]4;2;rgb:4d/f0/8a\u{1B}\\\u{1B}]4;16;rgb:27/2a/38\u{1B}\\", lines: 2)
        #expect(screen.background == 0x272A38 && screen.foreground == 0xFFFFFF && screen.columns == 5)
        #expect(screen.lines == [
            [.init(text: "A", foreground: 0x4DF08A, isBold: true), .init(text: " "), .init(text: "B", foreground: 0x010203, background: 0x040506)],
            [.init(text: "C", foreground: 0x272A38, background: 0xFFFFFF), .init(text: " 漢D")],
        ])
        #expect(TerminalScreen("\r\n", lines: 3).lines.isEmpty)
    }

    @Test func shortensURL() {
        func subtitle(_ url: String) -> String { OpenTab(id: "", windowID: "", title: "", url: url).subtitle }
        #expect(subtitle("https://www.example.com/") == "example.com")
        #expect(subtitle("https://ja.wikipedia.org/wiki/%E7%8C%AB") == "ja.wikipedia.org/wiki/猫")
        #expect(subtitle("chrome://settings") == "chrome://settings")
    }
}

@Suite struct TabSettlingTests {
    @Test func settlesOncePerTab() {
        var settling = TabSettling()
        func results(_ titles: String?...) -> [Bool] { titles.map { settling.settles(with: $0) } }
        #expect(results("a", "a", "a", "a", "a") == [false, false, true, false, false])
        // 通り過ぎただけのタブや、題名の分からないウインドウは撮らない
        #expect(results("b", "b", "c", nil, nil, nil, nil) == Array(repeating: false, count: 7))
        // 戻ってきたら、新しい状態を撮り直す
        #expect(results("a", "a", "a") == [false, false, true])
    }
}

@Suite struct TabWindowTests {
    private let here = CGRect(x: 0, y: 30, width: 900, height: 700)
    private let there = CGRect(x: 500, y: 30, width: 900, height: 700)

    private func index(_ tab: String, _ windows: (String?, CGRect)..., bounds: CGRect? = nil) -> Int? {
        TabWindow.index(showing: tab, bounds: bounds, in: windows.map { (title: $0.0, frame: $0.1) }, appName: "Vivaldi")
    }

    @Test func findsWindow() {
        #expect(index("GitHub", ("railgun · GitHub - Vivaldi", here), ("GitHub - Vivaldi", here)) == 1)
        #expect(index("A  B", ("x", here), ("A B", here)) == 1)
        #expect(index("A", ("A - Google Chrome - 仕事", here)) == 0)
        #expect(index("A", ("仕事 — A", here)) == 0)
        // 題名だけで決まらなければ、位置で見分ける
        #expect(index("A", ("A - Vivaldi", here), ("A - Vivaldi", there), bounds: there) == 1)
        #expect(index("A", ("別の付け方", here), ("B", there), (nil, here), bounds: here) == 0)
    }

    @Test func refusesAmbiguousWindow() {
        #expect(index("A", ("B - Vivaldi", here)) == nil)
        #expect(index("A", ("B - Vivaldi", here), bounds: there) == nil)
        #expect(index("Git", ("GitHub - Vivaldi", here)) == nil)
        #expect(index("A", ("A - Vivaldi", here), ("A - Vivaldi", here), bounds: here) == nil)
        #expect(index("A", ("B", here), ("C", here), bounds: here) == nil)
        #expect(index("", ("", here)) == nil && index("A") == nil)
    }
}
