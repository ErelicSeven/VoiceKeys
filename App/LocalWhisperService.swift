import Foundation
import AVFoundation
import Network
import SherpaOnnx

/// 宿主 App 内的本地语音识别服务：
/// - 简易 HTTP 服务器（127.0.0.1:8765），给键盘扩展调用
/// - sherpa-onnx 跑打包在 App 里的 SenseVoice-Small 多语种模型（int8，约 240MB，离线，自带标点/逆文本归一化）
/// - 静音循环播放让 App 能常驻后台（需要 App 的 UIBackgroundModes=audio）
final class LocalWhisperServer {

    static let shared = LocalWhisperServer()
    static let port: UInt16 = 8765

    private let queue = DispatchQueue(label: "voicekeys.localasr.server")
    private var listener: NWListener?
    private var keeper: SilentAudioKeeper?
    private(set) var isRunning = false

    private init() {}

    func start() {
        startKeeper()
        startListener()
    }

    private func startKeeper() {
        if keeper == nil {
            keeper = SilentAudioKeeper()
        }
        keeper?.start()
    }

    private func startListener() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            guard let nwPort = NWEndpoint.Port(rawValue: Self.port) else { return }
            let l = try NWListener(using: params, on: nwPort)
            l.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            l.stateUpdateHandler = { [weak self] state in
                if case .ready = state { self?.isRunning = true }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            // 端口被占用等情况：忽略，下次进入前台再试
        }
    }

    // MARK: - HTTP

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else { conn.cancel(); return }
            var buf = buffer
            if let data = data { buf.append(data) }

            if let headerRange = buf.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = buf.subdata(in: 0..<headerRange.lowerBound)
                let headerText = String(decoding: headerData, as: UTF8.self)
                let lines = headerText.components(separatedBy: "\r\n")
                let requestLine = lines.first ?? ""
                var contentLength = 0
                for line in lines.dropFirst() {
                    if line.lowercased().hasPrefix("content-length:") {
                        if let colon = line.firstIndex(of: ":") {
                            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                            contentLength = Int(value) ?? 0
                        }
                    }
                }
                let bodyStart = headerRange.upperBound
                if buf.count - bodyStart >= contentLength {
                    let body = buf.subdata(in: bodyStart..<(bodyStart + contentLength))
                    self.handleRequest(conn, requestLine: requestLine, body: body)
                    return
                }
            }

            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self.receive(conn, buffer: buf)
        }
    }

    private func handleRequest(_ conn: NWConnection, requestLine: String, body: Data) {
        let parts = requestLine.split(separator: " ").map(String.init)
        let method = parts.first ?? ""
        let path = parts.count > 1 ? parts[1] : "/"

        if method == "GET" && path.hasPrefix("/ping") {
            sendJSON(conn, status: "200 OK", object: ["ok": true, "model": LocalModelRunner.shared.hasModel])
            return
        }

        if method == "POST" && path.hasPrefix("/whisper") {
            var lang = "zh"
            if let qIndex = path.firstIndex(of: "?") {
                let query = path[path.index(after: qIndex)...]
                for item in query.split(separator: "&") {
                    let kv = item.split(separator: "=", maxSplits: 1).map(String.init)
                    if kv.count == 2 && kv[0] == "lang" {
                        lang = String(kv[1].prefix(5))
                    }
                }
            }
            LocalModelRunner.shared.transcribe(pcm: body, language: lang) { [weak self] text in
                guard let self = self else { return }
                if let text = text {
                    self.sendJSON(conn, status: "200 OK", object: ["text": text])
                } else {
                    self.sendJSON(conn, status: "500 Internal Server Error", object: ["error": "asr failed"])
                }
            }
            return
        }

        sendJSON(conn, status: "404 Not Found", object: ["error": "not found"])
    }

    private func sendJSON(_ conn: NWConnection, status: String, object: [String: Any]) {
        let json = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: application/json; charset=utf-8\r\n"
        head += "Content-Length: \(json.count)\r\n"
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(json)
        conn.send(content: out, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}

// MARK: - sherpa-onnx + SenseVoice

final class LocalModelRunner {

    static let shared = LocalModelRunner()
    static let modelFile = "model.int8"
    static let tokensFile = "tokens"

    private let queue = DispatchQueue(label: "voicekeys.localasr.run", qos: .userInitiated)
    // 识别器按语言缓存（SenseVoice 的语言提示在初始化时指定）
    private var recognizers: [String: SherpaOnnxOfflineRecognizer] = [:]

    private init() {}

    var hasModel: Bool {
        Bundle.main.path(forResource: Self.modelFile, ofType: "onnx") != nil
            && Bundle.main.path(forResource: Self.tokensFile, ofType: "txt") != nil
    }

    /// 阻塞式识别（在后台队列执行），完成后主线程回调文本；失败回调 nil。
    func transcribe(pcm: Data, language: String, completion: @escaping (String?) -> Void) {
        queue.async {
            let text = self.run(pcm: pcm, language: language)
            DispatchQueue.main.async {
                completion(text)
            }
        }
    }

    private func recognizer(for language: String) -> SherpaOnnxOfflineRecognizer? {
        let key: String
        if language.hasPrefix("zh") {
            key = "zh"
        } else if language.hasPrefix("en") {
            key = "en"
        } else {
            key = "auto"
        }
        if let cached = recognizers[key] {
            return cached
        }
        guard let modelPath = Bundle.main.path(forResource: Self.modelFile, ofType: "onnx"),
              let tokensPath = Bundle.main.path(forResource: Self.tokensFile, ofType: "txt") else {
            return nil
        }
        let sv = sherpaOnnxOfflineSenseVoiceModelConfig(
            model: modelPath,
            language: key == "auto" ? "" : key,
            useInverseTextNormalization: true
        )
        let mc = sherpaOnnxOfflineModelConfig(
            tokens: tokensPath,
            numThreads: min(4, ProcessInfo.processInfo.processorCount),
            provider: "cpu",
            debug: 0,
            senseVoice: sv
        )
        let fc = sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80)
        var config = sherpaOnnxOfflineRecognizerConfig(featConfig: fc, modelConfig: mc)
        let rec = SherpaOnnxOfflineRecognizer(config: &config)
        recognizers[key] = rec
        return rec
    }

    private func run(pcm: Data, language: String) -> String? {
        guard let rec = recognizer(for: language) else { return nil }
        let n = pcm.count / 2
        guard n > 0 else { return "" }

        var samples = [Float](repeating: 0, count: n)
        let bytes = [UInt8](pcm)
        for i in 0..<n {
            let lo = UInt16(bytes[2 * i])
            let hi = UInt16(bytes[2 * i + 1]) << 8
            let v = Int16(bitPattern: lo | hi)
            samples[i] = Float(v) / 32768.0
        }

        let result = rec.decode(samples: samples, sampleRate: 16000)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 静音循环，保持 App 在后台存活

final class SilentAudioKeeper {

    private var player: AVAudioPlayer?
    private var observer: NSObjectProtocol?

    func start() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)

        if player == nil {
            let url = Self.silenceFileURL()
            player = try? AVAudioPlayer(contentsOf: url)
            player?.numberOfLoops = -1
            player?.volume = 0.01   // 近乎无声（不能严格为 0，否则系统可能认为没在播放）
            player?.prepareToPlay()
        }
        if player?.isPlaying == false {
            player?.play()
        }

        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let info = note.userInfo,
                      let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .ended {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self?.player?.play()
                }
            }
        }
    }

    private static func silenceFileURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voicekeys_silence.wav")
        if !FileManager.default.fileExists(atPath: url.path) {
            let sampleRate = 16000
            let frames = sampleRate  // 1 秒
            let dataSize = frames * 2
            var d = Data()
            d.append(contentsOf: Array("RIFF".utf8))
            d.appendLE(UInt32(36 + dataSize))
            d.append(contentsOf: Array("WAVEfmt ".utf8))
            d.appendLE(UInt32(16))
            d.appendLE(UInt16(1))
            d.appendLE(UInt16(1))
            d.appendLE(UInt32(sampleRate))
            d.appendLE(UInt32(sampleRate * 2))
            d.appendLE(UInt16(2))
            d.appendLE(UInt16(16))
            d.append(contentsOf: Array("data".utf8))
            d.appendLE(UInt32(dataSize))
            d.append(Data(count: dataSize))
            try? d.write(to: url)
        }
        return url
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0.prefix(4)) }
    }

    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0.prefix(2)) }
    }
}
