import Foundation

/// AI 润色配置（OpenAI 兼容接口）
struct PolishConfig: Equatable {
    var llmEnabled: Bool = false
    var baseURL: String = ""
    var apiKey: String = ""
    var model: String = ""

    var isValid: Bool {
        llmEnabled
            && !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 文本润色：本地规则（默认）+ 可选的大模型润色（OpenAI 兼容接口）。
enum TextPolisher {

    // MARK: - 本地规则

    static func localPolish(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return s }

        // 1) 句首/标点后单独出现的口气词（嗯/呃/额/啊/哦/唉）
        s = replace(s, pattern: "(^|[，。！？；：,.!?;:])\\s*(?:嗯+|呃+|额+|啊+|哦+|唉+)[，,、]?\\s*", template: "$1")
        // 2) 连续重复的字词：“这个这个”→“这个”
        s = replace(s, pattern: "([\\u4e00-\\u9fa5]{2,4})\\1+", template: "$1")
        // 3) 中英文/数字之间补空格
        s = replace(s, pattern: "([\\u4e00-\\u9fa5])([A-Za-z0-9])", template: "$1 $2")
        s = replace(s, pattern: "([A-Za-z0-9])([\\u4e00-\\u9fa5])", template: "$1 $2")
        // 4) 合并多余空格、去掉标点前空格
        s = replace(s, pattern: "[ \\t]{2,}", template: " ")
        s = replace(s, pattern: "\\s+([，。！？；：,.!?;:])", template: "$1")
        // 5) 末尾多余的逗号/顿号去掉
        if let last = s.last, "，,、；;：:".contains(last) {
            s.removeLast()
        }
        // 6) 句末没有标点就补一个句号
        if let last = s.last, (last.isLetter || last.isNumber), !"，。！？；：,.!?;:”\"".contains(last) {
            s += "。"
        }
        return s
    }

    private static func replace(_ text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    // MARK: - 大模型润色（OpenAI 兼容 /chat/completions）

    static func llmPolish(_ text: String, config: PolishConfig, completion: @escaping (String?) -> Void) {
        guard config.isValid else {
            completion(nil)
            return
        }
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/chat/completions") else {
            completion(nil)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")

        let body: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "temperature": 0.2,
            "stream": false,
            "messages": [
                [
                    "role": "system",
                    "content": "你是语音输入法的润色助手。请把用户口述转写的文本整理成通顺、准确的书面文字：修正同音字和识别错误、去掉口头禅和重复词、补全标点、整理中英文之间的空格和大小写。不要改变原意，不要添加解释，不要扩写，只输出润色后的文本。"
                ],
                ["role": "user", "content": text]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            completion(nil)
            return
        }
        request.httpBody = data

        URLSession.shared.dataTask(with: request) { respData, _, _ in
            var result: String?
            if let respData = respData,
               let obj = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any],
               let choices = obj["choices"] as? [[String: Any]],
               let first = choices.first,
               let message = first["message"] as? [String: Any],
               let content = message["content"] as? String {
                var cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
                // 去掉模型偶尔加上的引号/前缀
                if cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"") && cleaned.count > 2 {
                    cleaned = String(cleaned.dropFirst().dropLast())
                }
                if !cleaned.isEmpty { result = cleaned }
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }.resume()
    }
}
