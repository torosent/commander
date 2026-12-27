import Foundation

/// Lexical highlighting only. Match comments and strings before interpreting words inside them.
enum Syntax {
    private static let families = [
        "swift": "swift", "py": "python", "pyi": "python",
        "js": "js", "jsx": "js", "mjs": "js", "cjs": "js", "ts": "js", "tsx": "js",
        "sh": "shell", "bash": "shell", "zsh": "shell", "go": "go", "rs": "rust",
        "c": "c", "h": "c", "cc": "c", "cpp": "c", "cxx": "c", "hpp": "c",
        "java": "java", "cs": "cs", "html": "markup", "htm": "markup", "xml": "markup",
        "css": "css", "sql": "sql", "yaml": "yaml", "yml": "yaml", "json": "json",
    ]

    private static let keywords = [
        "swift": "actor associatedtype async await catch class defer enum extension fileprivate func guard import in init internal is let nil open optional override private protocol public some static struct throws try typealias var weak where",
        "python": "and as assert async await class def del elif except finally from global import in is lambda nonlocal not or pass raise try with yield True False None",
        "js": "async await class const declare enum export extends from function implements import in instanceof interface let new of private public static throw try typeof undefined var void yield catch finally",
        "shell": "case do done elif esac export fi function in local then until echo set source",
        "go": "chan const defer fallthrough func go import interface map nil package range select struct type var",
        "rust": "as async await const crate dyn enum fn impl in let loop match mod move mut pub ref self static struct trait type unsafe use where",
        "c": "auto char class const constexpr double enum extern float int long namespace new private protected public short signed sizeof static struct template typedef union unsigned using void volatile",
        "java": "abstract boolean byte catch char class double enum extends final finally float implements import int interface long new package private protected public static super this throw throws try void",
        "cs": "abstract async await bool catch class const decimal double enum finally float foreach in int interface internal namespace new override private protected public static string struct this throw try using var void",
        "sql": "add all alter and as asc begin by case create database delete desc distinct drop else end from group having in index inner insert into is join left like limit not on or order outer primary right select set table then union update values when where with",
    ]

    static func supports(_ ext: String) -> Bool { families[ext] != nil }

    static func highlight(_ text: String, ext: String) throws(ViewerPreview.Failure) -> [ViewerPreview.Span] {
        guard let family = families[ext] else { return [] }
        var words = Set((keywords[family] ?? "").split(separator: " ").map(String.init))
        if !words.isEmpty && family != "sql" {
            words.formUnion(["if", "else", "for", "while", "return", "break", "continue", "case", "switch", "default"])
        }
        words.formUnion(["true", "false", "null"])
        let comment: String
        switch family {
        case "python": comment = #"#[^\r\n]*"#
        // Not the # in $# or in a URL.
        case "shell", "yaml": comment = #"(?<!\S)#[^\r\n]*"#
        case "markup": comment = #"<!--[\s\S]*?(?:-->|\z)"#
        case "sql": comment = #"--[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#
        case "css": comment = #"/\*[\s\S]*?(?:\*/|\z)"#
        case "json": comment = #"(?!)"#
        default: comment = #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#
        }
        let key: String
        switch family {
        case "markup": key = #"</?[\w:.-]+|\b[\w:.-]++(?=\s*=)"#
        case "css": key = #"\b[\w.-]++(?=[ \t]*:)"#
        case "yaml": key = #"\b[\w.-]++(?=[ \t]*:(?:\s|\z))"#
        case "shell": key = #"\$\w+|\b\w++(?==)"#
        default: key = #"(?!)"#
        }
        let double = #""(?:[^"\\\r\n]++|\\.)*+"?"#
        let single = #"'(?:[^'\\\r\n]++|\\.)*+'?"#
        let quoted: String
        switch family {
        // An apostrophe inside a word, as in don't, isn't a quote.
        case "yaml", "markup": quoted = #"(?<!\w)(?:\#(double)|\#(single))"#
        // Only whole character literals, because 'a on its own is a lifetime.
        case "rust": quoted = #"\#(double)|'(?:[^'\\\r\n]|\\[^\r\n]+?)'"#
        case "python", "swift", "java", "cs":
            quoted = #""{3}[\s\S]*?(?:"{3}|\z)|'{3}[\s\S]*?(?:'{3}|\z)|\#(double)|\#(single)|`[^`]*+`?"#
        default: quoted = #"\#(double)|\#(single)|`[^`]*+`?"#
        }
        let number = #"\b(?:0[xX][\da-fA-F]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#
        let pattern = "(\(comment))|(\(key))|(\(quoted))([ \\t]*:)?|(\(number))|\\b\\w+"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            assertionFailure("Invalid highlighting expression")
            throw .tooComplex
        }
        let string = text as NSString
        var spans: [ViewerPreview.Span] = []
        regex.enumerateMatches(in: text, options: .reportProgress, range: NSRange(location: 0, length: string.length)) { match, _, stop in
            if Task.isCancelled || spans.count >= ViewerPreview.spanLimit {
                stop.pointee = true
                return
            }
            guard let match else { return }
            let style: ViewerPreview.Style
            var range = match.range
            if match.range(at: 1).location != NSNotFound { style = .comment }
            else if match.range(at: 2).location != NSNotFound { style = .key }
            else if match.range(at: 3).location != NSNotFound {
                range = match.range(at: 3)
                style = match.range(at: 4).location == NSNotFound ? .string : .key
            } else if match.range(at: 5).location != NSNotFound { style = .number }
            else {
                let word = string.substring(with: range)
                guard words.contains(family == "sql" ? word.lowercased() : word) else { return }
                style = .keyword
            }
            spans.append(.init(range: range, style: style))
        }
        // The styling budget must not discard the rest of the text, formatting or line numbers.
        guard !Task.isCancelled else { throw .tooComplex }
        return spans
    }
}
