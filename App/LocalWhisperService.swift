import Foundation
import AVFoundation
import Network
import whisper

/// 宿主 App 内的本地 Whisper 服务：
/// - 简易 HTTP 服务器（127.0.0.1:8765），给键盘扩展调用
/// - whisper.cpp 跑打包在 App 里的 Whisper Small（多语种）模型
/// - 静音循环播放让 App 能常驻后台（需要 App 的 UIBackgroundModes=audio）
final class LocalWhisperServer {

    static let shared = LocalWhisperServer()
    static let port: UInt16 = 8765

    private let queue = DispatchQueue(label: "voicekeys.whisper.server")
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
            sendJSON(conn, status: "200 OK", object: ["ok": true, "model": WhisperRunner.shared.hasModel])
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
            WhisperRunner.shared.transcribe(pcm: body, language: lang) { [weak self] text in
                guard let self = self else { return }
                if let text = text {
                    self.sendJSON(conn, status: "200 OK", object: ["text": text])
                } else {
                    self.sendJSON(conn, status: "500 Internal Server Error", object: ["error": "whisper failed"])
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

// MARK: - whisper.cpp

final class WhisperRunner {

    static let shared = WhisperRunner()
    static let modelName = "ggml-small-q5_1"

    private let queue = DispatchQueue(label: "voicekeys.whisper.run", qos: .userInitiated)

    private init() {}

    var hasModel: Bool {
        Bundle.main.path(forResource: Self.modelName, ofType: "bin") != nil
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

    private func run(pcm: Data, language: String) -> String? {
        guard let path = Bundle.main.path(forResource: Self.modelName, ofType: "bin") else { return nil }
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

        var cparams = whisper_context_default_params()
        cparams.use_gpu = false
        guard let ctx = whisper_init_from_file_with_params(path, cparams) else { return nil }
        defer { whisper_free(ctx) }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_realtime = false
        params.print_progress = false
        params.print_timestamps = false
        params.print_special = false
        params.no_timestamps = true
        params.no_context = true
        params.n_threads = Int32(min(4, ProcessInfo.processInfo.processorCount))
        let langPtr = strdup(language)
        params.language = UnsafePointer(langPtr)
        defer { free(langPtr) }

        // 中文场景用提示词引导输出简体中文 + 标点
        var promptPtr: UnsafeMutablePointer<CChar>? = nil
        if language.hasPrefix("zh") {
            promptPtr = strdup("以下是普通话的句子，请使用简体中文和标点符号。")
            params.initial_prompt = UnsafePointer(promptPtr)
        }
        defer { if let p = promptPtr { free(p) } }

        let rc: Int32 = samples.withUnsafeBufferPointer { buf in
            whisper_full(ctx, params, buf.baseAddress, Int32(n))
        }
        guard rc == 0 else { return nil }

        var out = ""
        let segs = whisper_full_n_segments(ctx)
        if segs > 0 {
            for i in 0..<segs {
                if let c = whisper_full_get_segment_text(ctx, i) {
                    out += String(cString: c)
                }
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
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
