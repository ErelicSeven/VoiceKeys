import SwiftUI

@main
struct VoiceKeysApp: App {

    init() {
        // 启动本地 Whisper 服务（127.0.0.1:8765）并保持后台常驻
        LocalWhisperServer.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
