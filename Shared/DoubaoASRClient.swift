import Foundation

/// 豆包（火山引擎）语音识别配置
struct DoubaoConfig: Equatable {
    /// 新版控制台 API Key（X-Api-Key）
    var apiKey: String = ""
    /// 旧版控制台 APP ID（X-Api-App-Key）
    var appKey: String = ""
    /// 旧版控制台 Access Token（X-Api-Access-Key）
    var accessKey: String = ""
    /// 资源 ID，需与开通的模型版本一致
    var resourceId: String = "volc.bigasr.sauc.duration"
    /// 双向流式（优化版）接口地址
    var endpoint: String = "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async"

    var isValid: Bool {
        if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return !appKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !accessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 豆包大模型流式语音识别 WebSocket 客户端。
/// 协议：wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async
/// 输入：16kHz / 16bit / 单声道 PCM（小端）；所有回调都在主线程。
final class DoubaoASRClient {

    enum Phase { case idle, connecting, listening, finishing }

    var onPhase: ((Phase) -> Void)?
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let config: DoubaoConfig
    private(set) var phase: Phase = .idle

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var token = 0
    private var sendSeq: Int32 = 1
    private var lastText = ""
    private var watchdog: DispatchWorkItem?

    init(config: DoubaoConfig) {
        self.config = config
    }

    deinit {
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
    }

    // MARK: - 对外接口

    func start() {
        guard config.isValid else {
            onError?("未配置豆包语音识别 API Key")
            return
        }
        guard phase == .idle else { return }

        token += 1
        let myToken = token
        lastText = ""
        sendSeq = 1
        phase = .connecting
        onPhase?(.connecting)

        guard let url = URL(string: config.endpoint) else {
            phase = .idle
            onError?("无效的识别服务地址")
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let rid = UUID().uuidString
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        } else {
            request.setValue(config.appKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Api-App-Key")
            request.setValue(config.accessKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Api-Access-Key")
        }
        request.setValue(config.resourceId, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(rid, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue(rid, forHTTPHeaderField: "X-Api-Connect-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        let s = URLSession(configuration: cfg)
        session = s
        let t = s.webSocketTask(with: request)
        task = t
        t.resume()

        // 1) full client request（JSON + gzip）
        let payload: [String: Any] = [
            "user": ["uid": "voicekeys-ios"],
            "audio": ["format": "pcm", "codec": "raw", "rate": 16000, "bits": 16, "channel": 1],
            "request": [
                "model_name": "bigmodel",
                "enable_itn": true,
                "enable_punc": true,
                "enable_ddc": false,
                "show_utterances": true,
                "enable_nonstream": true
            ]
        ]
        let json = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        let pkt = DoubaoPacket.build(
            messageType: 0x1, flags: 0x1, serialization: 0x1, compression: 0x1,
            seq: sendSeq, payload: Gzip.compress(json)
        )
        sendSeq += 1
        t.send(.data(pkt)) { [weak self] error in
            guard let error = error else { return }
            DispatchQueue.main.async {
                guard let self = self, myToken == self.token else { return }
                self.fail("发送识别请求失败：\(error.localizedDescription)")
            }
        }

        phase = .listening
        onPhase?(.listening)
        receiveNext(t, token: myToken)
    }

    /// 发送一段 16k PCM 音频
    func sendAudio(_ pcm: Data) {
        guard phase == .listening, let t = task, !pcm.isEmpty else { return }
        let myToken = token
        let pkt = DoubaoPacket.build(
            messageType: 0x2, flags: 0x1, serialization: 0x0, compression: 0x1,
            seq: sendSeq, payload: Gzip.compress(pcm)
        )
        sendSeq += 1
        t.send(.data(pkt)) { [weak self] error in
            guard let error = error else { return }
            DispatchQueue.main.async {
                guard let self = self, myToken == self.token else { return }
                self.fail("发送音频失败：\(error.localizedDescription)")
            }
        }
    }

    /// 结束说话：把剩余的 PCM 作为最后一包发出，等待最终识别结果（onFinal / onError）。
    func finish(lastPcm: Data) {
        guard phase == .listening, let t = task else { return }
        phase = .finishing
        onPhase?(.finishing)
        let myToken = token
        let seq = sendSeq
        sendSeq += 1
        let pkt = DoubaoPacket.build(
            messageType: 0x2, flags: 0x3, serialization: 0x0, compression: 0x1,
            seq: -seq, payload: Gzip.compress(lastPcm)
        )
        t.send(.data(pkt)) { [weak self] error in
            guard let error = error else { return }
            DispatchQueue.main.async {
                guard let self = self, myToken == self.token else { return }
                self.fail("发送结束包失败：\(error.localizedDescription)")
            }
        }

        // 兜底：6 秒内没收到最终包，就用已有文本结束
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, myToken == self.token, self.phase == .finishing else { return }
            self.complete(text: self.lastText, error: self.lastText.isEmpty ? "识别超时，请重试" : nil)
        }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: work)
    }

    /// 取消本次识别，不再回调结果。
    func cancel() {
        guard phase != .idle else { return }
        shutdown()
        phase = .idle
        onPhase?(.idle)
    }

    // MARK: - 内部

    private func receiveNext(_ t: URLSessionWebSocketTask, token myToken: Int) {
        t.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, myToken == self.token else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .data(let data):
                        self.handleData(data)
                    case .string(let text):
                        self.handleText(text)
                    @unknown default:
                        break
                    }
                    if self.phase != .idle {
                        self.receiveNext(t, token: myToken)
                    }
                case .failure(let error):
                    self.handleTransportError(error)
                }
            }
        }
    }

    private func handleText(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        handleData(data)
    }

    private func handleData(_ data: Data) {
        guard let msg = DoubaoPacket.parse(data) else { return }

        if msg.messageType == 0x0F {
            let raw = msg.payload.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let short = raw.count > 160 ? String(raw.prefix(160)) : raw
            complete(text: lastText, error: lastText.isEmpty ? "豆包识别错误(\(msg.code))：\(short)" : nil)
            return
        }

        if msg.messageType == 0x09 {
            if let payload = msg.payload,
               let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] {
                if let result = obj["result"] as? [String: Any], let text = result["text"] as? String {
                    lastText = text
                    onPartial?(text)
                } else if let text = obj["text"] as? String {
                    lastText = text
                    onPartial?(text)
                }
            }
            if msg.isLast {
                complete(text: lastText, error: nil)
            }
        }
    }

    private func handleTransportError(_ error: Error) {
        guard phase != .idle else { return }
        var message = "豆包语音识别连接失败：\(error.localizedDescription)"
        if let http = task?.response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 {
                message = "豆包鉴权失败（HTTP \(http.statusCode)），请检查 API Key / APP ID / Access Key 是否正确"
            } else if http.statusCode != 101 {
                message = "豆包握手失败（HTTP \(http.statusCode)），请检查 Resource ID 是否与开通的模型一致"
            }
        }
        complete(text: lastText, error: lastText.isEmpty ? message : nil)
    }

    private func complete(text: String, error: String?) {
        guard phase != .idle else { return }
        shutdown()
        phase = .idle
        onPhase?(.idle)
        if let error = error {
            onError?(error)
        } else {
            onFinal?(text)
        }
    }

    private func fail(_ message: String) {
        complete(text: lastText, error: lastText.isEmpty ? message : nil)
    }

    private func shutdown() {
        token += 1
        watchdog?.cancel()
        watchdog = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }
}

// MARK: - 二进制协议封包 / 解包

enum DoubaoPacket {

    struct Message {
        var messageType: UInt8 = 0
        var flags: UInt8 = 0
        var sequence: Int32 = 0
        var isLast = false
        var code: Int32 = 0
        var payload: Data?
    }

    /// 4 字节 header + [4 字节 seq] + 4 字节 payload size + payload
    static func build(messageType: UInt8, flags: UInt8, serialization: UInt8, compression: UInt8, seq: Int32?, payload: Data) -> Data {
        var pkt = Data()
        pkt.append(0x11)                                  // version 1, header size = 4
        pkt.append((messageType << 4) | (flags & 0x0F))
        pkt.append((serialization << 4) | (compression & 0x0F))
        pkt.append(0x00)
        if let seq = seq { pkt.appendInt32BE(seq) }
        pkt.appendUInt32BE(UInt32(payload.count))
        pkt.append(payload)
        return pkt
    }

    static func parse(_ data: Data) -> Message? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return nil }
        var msg = Message()
        let headerSize = Int(bytes[0] & 0x0F) * 4
        guard headerSize >= 4, headerSize <= bytes.count else { return nil }
        msg.messageType = bytes[1] >> 4
        msg.flags = bytes[1] & 0x0F
        let compression = bytes[2] & 0x0F
        var pos = headerSize

        func readInt32() -> Int32 {
            let v = UInt32(bytes[pos]) << 24 | UInt32(bytes[pos + 1]) << 16 | UInt32(bytes[pos + 2]) << 8 | UInt32(bytes[pos + 3])
            return Int32(bitPattern: v)
        }
        func readUInt32() -> UInt32 {
            UInt32(bytes[pos]) << 24 | UInt32(bytes[pos + 1]) << 16 | UInt32(bytes[pos + 2]) << 8 | UInt32(bytes[pos + 3])
        }

        if msg.flags & 0x01 != 0 {
            guard pos + 4 <= bytes.count else { return msg }
            msg.sequence = readInt32()
            pos += 4
        }
        if msg.flags & 0x02 != 0 {
            msg.isLast = true
        }
        if msg.flags & 0x04 != 0 {
            guard pos + 4 <= bytes.count else { return msg }
            pos += 4 // event
        }

        var size = 0
        if msg.messageType == 0x09 {
            guard pos + 4 <= bytes.count else { return msg }
            size = Int(readUInt32())
            pos += 4
        } else if msg.messageType == 0x0F {
            guard pos + 8 <= bytes.count else { return msg }
            msg.code = readInt32()
            size = Int(readUInt32())
            pos += 8
        } else {
            return msg
        }

        let end = size > 0 ? min(bytes.count, pos + size) : bytes.count
        guard pos < end else { return msg }
        var payload = Data(bytes[pos..<end])
        if compression == 0x01, let inflated = Gzip.decompress(payload) {
            payload = inflated
        }
        msg.payload = payload
        return msg
    }
}

extension Data {
    mutating func appendUInt32BE(_ value: UInt32) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendInt32BE(_ value: Int32) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
