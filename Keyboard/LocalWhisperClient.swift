import Foundation

/// 键盘扩展 -> 宿主 App 的本地 Whisper 服务（127.0.0.1:8765）客户端。
/// 宿主 App 里跑 whisper.cpp（Whisper Base 多语种模型，打包在 App 内），
/// 键盘只负责录音，把 PCM 发过去拿回文字。
enum LocalWhisperClient {

    static let port: UInt16 = 8765

    static func transcribe(pcm: Data, language: String, completion: @escaping (Result<String, Error>) -> Void) {
        guard var comps = URLComponents(string: "http://127.0.0.1:\(port)/whisper") else {
            completion(.failure(NSError(domain: "LocalWhisper", code: -1)))
            return
        }
        comps.queryItems = [URLQueryItem(name: "lang", value: language)]
        guard let url = comps.url else {
            completion(.failure(NSError(domain: "LocalWhisper", code: -1)))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        URLSession.shared.uploadTask(with: request, from: pcm) { data, response, error in
            var result: Result<String, Error>
            if let error = error {
                result = .failure(error)
            } else if let data = data,
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let text = obj["text"] as? String {
                result = .success(text)
            } else {
                result = .failure(NSError(domain: "LocalWhisper", code: -2,
                                          userInfo: [NSLocalizedDescriptionKey: "返回数据异常"]))
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }.resume()
    }
}
