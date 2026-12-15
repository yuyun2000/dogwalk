import Foundation

public struct ParsedAgentLayoutResult: Sendable {
    public let layout: AgentUILayoutSpec
    public let designerName: String
    public let summaryNote: String?

    public init(layout: AgentUILayoutSpec, designerName: String, summaryNote: String?) {
        self.layout = layout
        self.designerName = designerName
        self.summaryNote = summaryNote
    }
}

public enum AgentLayoutParseError: LocalizedError, Sendable {
    case emptyInput
    case noJSONFound
    case invalidJSON(String)
    case unsupportedPayload

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "请先复制 AI 输出的设计方案。"
        case .noJSONFound:
            return "没找到设计方案。请复制包含 { 和 } 的整段 JSON。"
        case .invalidJSON(let detail):
            return detail
        case .unsupportedPayload:
            return "没找到可用的配色或布局。请让 AI 至少给出一个颜色，例如 {\"accent\":\"#14735F\"}。"
        }
    }
}

/// 仅用于用户手动粘贴或选文件预览。同步目录和自动采纳仍走原有 Codable 协议。
public enum AgentLayoutJSONExtractor {
    public static func parse(
        rawText: String,
        mergingOnto baseLayout: AgentUILayoutSpec = .default
    ) throws -> ParsedAgentLayoutResult {
        guard rawText.utf8.count <= 256 * 1024 else {
            throw AgentLayoutParseError.invalidJSON("内容超过 256 KB，请只复制一份主题 JSON。")
        }
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AgentLayoutParseError.emptyInput }

        // 有些复制按钮返回的是经过一次 JSON 编码的字符串。
        if text.hasPrefix("\""), let unwrapped = try? JSONDecoder().decode(String.self, from: Data(text.utf8)) {
            text = unwrapped
        }

        var problem: AgentLayoutParseError = .noJSONFound
        var result: ParsedAgentLayoutResult?
        for candidate in try candidates(in: text) {
            let parsed: ParsedAgentLayoutResult
            do {
                let root = try object(in: candidate)
                parsed = try PastedLayoutPatch.parse(root, mergingOnto: baseLayout)
            } catch let error as AgentLayoutParseError {
                // 说明文字里的 {} 不应盖过真正的字段错误。
                if case .unsupportedPayload = error, case .invalidJSON = problem { continue }
                problem = error
                continue
            } catch let error as DecodingError {
                problem = fieldError(error)
                continue
            } catch {
                problem = .invalidJSON("无法读取设计方案。请检查颜色和布局字段的格式。")
                continue
            }
            guard result == nil else {
                throw AgentLayoutParseError.invalidJSON("找到了多个设计方案。请只复制其中一份。")
            }
            result = parsed
        }
        guard let result else { throw problem }
        return result
    }

    private static func fieldError(_ error: DecodingError) -> AgentLayoutParseError {
        var path: [any CodingKey]
        switch error {
        case let .keyNotFound(key, context): path = context.codingPath + [key]
        case let .typeMismatch(_, context), let .valueNotFound(_, context),
             let .dataCorrupted(context): path = context.codingPath
        @unknown default: path = []
        }
        let key = path.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
        return .invalidJSON("请检查 \(key) 是否缺失或类型有误。也可以只复制配色部分。")
    }

    private static func object(in text: String) throws -> [String: Any] {
        do {
            // Foundation 负责语法分析，包括单引号、注释、未加引号的键和尾随逗号。
            let value = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.json5Allowed])
            guard let root = value as? [String: Any], JSONSerialization.isValidJSONObject(root) else {
                throw AgentLayoutParseError.unsupportedPayload
            }
            return root
        } catch let error as AgentLayoutParseError {
            throw error
        } catch {
            let offset = (error as NSError).userInfo["NSJSONSerializationErrorIndex"] as? Int ?? 0
            let line = 1 + text.utf8.prefix(max(offset, 0)).filter { $0 == 10 }.count
            throw AgentLayoutParseError.invalidJSON("JSON 第 \(line) 行附近有误，请检查双引号、冒号和逗号。")
        }
    }

    /// 从整段聊天中逐个提取外层对象。只在字符串之外修正全角符号，保留文案和转义字符。
    private static func candidates(in text: String) throws -> [String] {
        var results: [String] = []
        var buffer = ""
        var depth = 0
        var quote: Character?
        var escaped = false
        var commentEnd: Character?
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            i = text.index(after: i)
            if depth == 0, ch != "{", ch != "｛" { continue }
            if let end = commentEnd {
                if end == "\n", ch.isNewline {
                    buffer.append("\n")
                    commentEnd = nil
                } else if end == "*", ch == "*", i < text.endIndex, text[i] == "/" {
                    i = text.index(after: i)
                    commentEnd = nil
                }
                continue
            }
            if let end = quote {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == end {
                    quote = nil
                    buffer.append(end == "'" ? "'" : "\"")
                    continue
                } else if ch == "\"", end != "'" {
                    buffer.append("\\")
                }
                buffer.append(ch)
                continue
            }
            switch ch {
            case "/", "／":
                if i < text.endIndex, text[i] == "/" || text[i] == "*" {
                    commentEnd = text[i] == "/" ? "\n" : "*"
                    i = text.index(after: i)
                    buffer.append(" ")
                } else {
                    buffer.append(ch)
                }
            case "\"", "'", "“", "‘", "＂":
                quote = ch == "“" ? "”" : (ch == "‘" ? "’" : ch)
                buffer.append(ch == "'" ? "'" : "\"")
            case "{", "｛", "[", "［":
                depth += 1
                guard depth <= 48 else { throw AgentLayoutParseError.invalidJSON("JSON 嵌套过深，请精简设计方案。") }
                buffer.append(ch == "{" || ch == "｛" ? "{" : "[")
            case "}", "｝", "]", "］":
                depth -= 1
                buffer.append(ch == "}" || ch == "｝" ? "}" : "]")
                if depth == 0 {
                    guard results.count < 32 else {
                        throw AgentLayoutParseError.invalidJSON("内容太多，请只复制一份主题 JSON。")
                    }
                    results.append(buffer)
                    buffer = ""
                }
            case "：": buffer.append(":")
            case "，": buffer.append(",")
            case "　", "\u{FEFF}", "\u{200B}": buffer.append(" ")
            default: buffer.append(ch)
            }
        }
        guard depth == 0 else {
            throw AgentLayoutParseError.invalidJSON("JSON 没有复制完整。请检查引号是否成对，并复制到最后一个 }。")
        }
        return results
    }
}
