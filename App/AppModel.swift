import Foundation
import AVFoundation
import Speech
import Combine

final class AppModel: ObservableObject {

    @Published var micGranted = false
    @Published var speechStatus: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    @Published var testing = false
    @Published var testText = ""
    @Published var errorText = ""

    private let engine = SpeechEngine()

    var speechAuthorized: Bool {
        speechStatus == .authorized
    }

    init() {
        engine.onPhase = { [weak self] phase in
            if phase == .idle { self?.testing = false }
        }
        engine.onPartial = { [weak self] text in
            self?.testText = text
        }
        engine.onFinal = { [weak self] text in
            guard let self = self else { return }
            if !text.isEmpty { self.testText = text }
            self.testing = false
        }
        engine.onError = { [weak self] message in
            self?.errorText = message
            self?.testing = false
        }
        refresh()
    }

    func refresh() {
        micGranted = AVAudioSession.sharedInstance().recordPermission == .granted
        speechStatus = SFSpeechRecognizer.authorizationStatus()
    }

    func requestMic() {
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                self?.micGranted = granted
            }
        }
    }

    func requestSpeech() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                self?.speechStatus = status
            }
        }
    }

    func toggleTest() {
        errorText = ""
        if testing {
            engine.stop()
        } else {
            testText = ""
            testing = true
            if !engine.start(locale: Locale(identifier: "zh-CN")) {
                testing = false
            }
        }
    }

    func clearTest() {
        if testing { engine.cancel() }
        testText = ""
        errorText = ""
        testing = false
    }
}
