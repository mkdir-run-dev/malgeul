import Foundation

/// replace.tsv(원문<TAB>바꿀 말)의 치환 규칙. Python 판 load_replacer 와 같다.
struct Replacer {
    struct Rule {
        let source: String
        let target: String
    }

    /// 원문 뒤에 붙어도 그대로 남기는 조사·어미.
    static let suffixes = [
        "으로", "로", "에서", "에", "을", "를", "은", "는", "가", "도", "만", "와", "과",
        "부터", "까지", "하고", "하기", "해줘", "해요", "해", "할게", "합니다",
    ]

    let rules: [Rule]
    private let regex: NSRegularExpression?
    private let targets: [String: String]

    /// 파일을 읽지 못하면(없음·권한 등) 던진다. 형식이 갖춰지지 않은 줄은 건너뛰고 로그에 남긴다.
    init(path: String) throws {
        self.init(text: try String(contentsOfFile: path, encoding: .utf8))
    }

    /// report 가 거짓이면 건너뛴 줄을 로그에 남기지 않는다(백업 목록처럼 여러 파일을 읽을 때 쓴다).
    init(text: String, report: Bool = true) {
        var rules: [Rule] = []
        for (number, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            // 원문<TAB>바꿀 말 형식이 아닌 줄은 건너뛴다. 한 줄 때문에 표 전체가 실패하지 않게 한다.
            guard let tab = line.firstIndex(of: "\t") else {
                if report {
                    Log.info("치환표 \(number + 1)번째 줄 건너뜀: \(line)")
                }
                continue
            }
            let source = String(line[..<tab]).trimmingCharacters(in: .whitespaces)
            let target = String(line[line.index(after: tab)...]).trimmingCharacters(in: .whitespaces)
            if source.isEmpty || target.isEmpty {
                if report {
                    Log.info("치환표 \(number + 1)번째 줄 건너뜀: \(line)")
                }
                continue
            }
            rules.append(Rule(source: source, target: target))
        }
        self.rules = rules
        targets = Dictionary(rules.map { ($0.source, $0.target) }, uniquingKeysWith: { first, _ in first })

        // 긴 구가 먼저 걸리도록 길이 순으로 놓는다. 같은 길이는 파일 순서를 지킨다.
        let sources = rules.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.source.unicodeScalars.count != rhs.element.source.unicodeScalars.count {
                    return lhs.element.source.unicodeScalars.count > rhs.element.source.unicodeScalars.count
                }
                return lhs.offset < rhs.offset
            }
            .map { NSRegularExpression.escapedPattern(for: $0.element.source) }
        let pattern = "(?<!\\S)(" + sources.joined(separator: "|") + ")(" + Replacer.suffixes.joined(separator: "|") + ")?(?=$|[\\s.,!?;:])"
        // 규칙 원문은 모두 이스케이프돼 있어 정규식이 깨지지 않는다. 만약을 위해 실패하면 치환 없이 그대로 돌려준다.
        regex = try? NSRegularExpression(pattern: pattern)
        if regex == nil {
            Log.error("치환표 정규식을 만들지 못해 치환 없이 동작한다")
        }
    }

    func apply(_ text: String) -> String {
        guard let regex else { return text }
        let base = text as NSString
        let result = NSMutableString(string: text)
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: base.length))
        for match in matches.reversed() {
            let source = base.substring(with: match.range(at: 1))
            let suffixRange = match.range(at: 2)
            let suffix = suffixRange.location == NSNotFound ? "" : base.substring(with: suffixRange)
            result.replaceCharacters(in: match.range, with: (targets[source] ?? source) + suffix)
        }
        return result as String
    }
}
