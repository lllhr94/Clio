import AVFoundation
import Craft
import Foundation
import NaturalLanguage
import Observation
import UIKit

/// Unified speech engine for reading replies aloud:
/// supports system `AVSpeechSynthesizer` (configurable rate & voice with automatic CJK/EN/JP/KR detection)
/// and optional OpenAI-compatible `/audio/speech` cloud TTS (reusing `VoiceEndpoint` + same-origin redirect guard
/// + origin-isolated Keychain `Vault` keys, with safe fallback to system speech).
@MainActor @Observable
final class SpeechPlayer: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = SpeechPlayer()

    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case system
        case cloud

        var id: String { rawValue }

        var title: String {
            switch self {
            case .system: L.t("tts.modeSystemTitle")
            case .cloud: L.t("tts.modeCloudTitle")
            }
        }

        var subtitle: String {
            switch self {
            case .system: L.t("tts.modeSystemSubtitle")
            case .cloud: L.t("tts.modeCloudSubtitle")
            }
        }
    }

    static let modeKey = "chat.tts.mode"
    static let rateKey = "chat.tts.rate"
    static let systemVoiceKey = "chat.tts.systemVoice"
    static let baseURLKey = "chat.tts.baseURL"
    static let modelKey = "chat.tts.model"
    static let voiceKey = "chat.tts.voice"

    static let rateStops: [Double] = [0.75, 0.9, 1.0, 1.15, 1.3, 1.5]
    static let defaultCloudVoices: [String] = ["alloy", "nova", "shimmer", "echo", "coral", "sage"]

    private(set) var speakingText: String?
    private(set) var isPaused = false
    private(set) var isLoadingCloud = false

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var audioPlayer: AVAudioPlayer?
    @ObservationIgnored private var cloudTask: Task<Void, Never>?
    @ObservationIgnored private var onStateChange: ((String?) -> Void)?

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - Settings

    nonisolated static var mode: Mode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: modeKey),
                  let parsed = Mode(rawValue: raw) else { return .system }
            return parsed
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }

    nonisolated static var rateMultiplier: Double {
        get {
            let stored = UserDefaults.standard.double(forKey: rateKey)
            return stored > 0 ? max(0.5, min(2.0, stored)) : 1.0
        }
        set { UserDefaults.standard.set(max(0.5, min(2.0, newValue)), forKey: rateKey) }
    }

    nonisolated static var systemVoiceIdentifier: String {
        get { UserDefaults.standard.string(forKey: systemVoiceKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: systemVoiceKey) }
    }

    nonisolated static var baseURL: String {
        get { UserDefaults.standard.string(forKey: baseURLKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.set("", forKey: baseURLKey)
                return
            }
            guard case .success(let parsed) = VoiceEndpoint.parse(trimmed) else { return }
            UserDefaults.standard.set(parsed.baseURL, forKey: baseURLKey)
        }
    }

    nonisolated static var cloudModel: String {
        get {
            let v = (UserDefaults.standard.string(forKey: modelKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? "tts-1" : v
        }
        set { UserDefaults.standard.set(newValue, forKey: modelKey) }
    }

    nonisolated static var cloudVoice: String {
        get {
            let v = (UserDefaults.standard.string(forKey: voiceKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? "alloy" : v
        }
        set { UserDefaults.standard.set(newValue, forKey: voiceKey) }
    }

    nonisolated static func vaultKey(for endpoint: URL) -> String? {
        guard let origin = VoiceEndpoint.originKey(for: endpoint) else { return nil }
        return "voice-tts-key-\(origin)"
    }

    static func readKey(for endpoint: URL) async -> String {
        guard let slot = vaultKey(for: endpoint) else { return "" }
        return (await Vault.readString(slot) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func saveKey(_ value: String, for endpoint: URL) async {
        guard let slot = vaultKey(for: endpoint) else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        await Task.detached(priority: .userInitiated) {
            if trimmed.isEmpty {
                Vault.remove(slot)
            } else {
                Vault.save(trimmed, as: slot)
            }
        }.value
    }

    static func installedSystemVoices() -> [AVSpeechSynthesisVoice] {
        let preferredPrefixes = ["zh", "en", "ja", "ko"]
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in preferredPrefixes.contains(where: { voice.language.lowercased().hasPrefix($0) }) }
            .sorted { lhs, rhs in
                if lhs.language != rhs.language {
                    let li = preferredPrefixes.firstIndex(where: { lhs.language.lowercased().hasPrefix($0) }) ?? 99
                    let ri = preferredPrefixes.firstIndex(where: { rhs.language.lowercased().hasPrefix($0) }) ?? 99
                    if li != ri { return li < ri }
                    return lhs.language < rhs.language
                }
                if lhs.quality.rawValue != rhs.quality.rawValue {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                return lhs.name < rhs.name
            }
    }

    // MARK: - Playback Controls

    var isActive: Bool {
        speakingText != nil || synthesizer.isSpeaking || audioPlayer?.isPlaying == true || isLoadingCloud
    }

    func stop() {
        cloudTask?.cancel()
        cloudTask = nil
        isLoadingCloud = false
        if synthesizer.isSpeaking || synthesizer.isPaused {
            _ = synthesizer.stopSpeaking(at: .immediate)
        }
        audioPlayer?.stop()
        audioPlayer = nil
        isPaused = false
        speakingText = nil
        onStateChange?(nil)
    }

    func pauseOrResume() {
        if let player = audioPlayer {
            if player.isPlaying {
                player.pause()
                isPaused = true
            } else {
                player.play()
                isPaused = false
            }
            return
        }
        if synthesizer.isSpeaking {
            if synthesizer.isPaused {
                _ = synthesizer.continueSpeaking()
                isPaused = false
            } else {
                _ = synthesizer.pauseSpeaking(at: .word)
                isPaused = true
            }
        }
    }

    func toggleSpeak(_ text: String, dictationSlot: ChatDictationSlot? = nil, onChange: ((String?) -> Void)? = nil) {
        if let active = dictationSlot?.instance, active.busy {
            active.cancel()
        }
        let wasSame = (speakingText == text) && isActive
        stop()
        onStateChange = onChange
        if wasSame {
            return
        }

        speakingText = text
        onChange?(text)

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)

        let prepared = Self.prepareTextForSpeech(text)
        guard !prepared.plain.isEmpty else {
            stop()
            return
        }

        if Self.mode == .cloud {
            cloudTask = Task { [weak self] in
                await self?.speakWithCloudOrFallback(originalText: text, prepared: prepared)
            }
        } else {
            speakWithSystem(prepared: prepared)
        }
    }

    func testSpeak() {
        toggleSpeak("你好，这是 Clio 的朗读效果试听。")
    }

    private func speakWithCloudOrFallback(originalText: String, prepared: PreparedSpeech) async {
        isLoadingCloud = true
        defer { isLoadingCloud = false }
        do {
            let audioData = try await Self.synthesizeCloudAudio(text: prepared.plain)
            guard !Task.isCancelled, speakingText == originalText else { return }
            let player = try AVAudioPlayer(data: audioData)
            player.delegate = self
            player.enableRate = true
            player.rate = Float(Self.rateMultiplier)
            player.prepareToPlay()
            audioPlayer = player
            isPaused = false
            player.play()
        } catch {
            guard !Task.isCancelled, speakingText == originalText else { return }
            ToastCenter.shared.show("云端朗读不可用，已改用系统朗读", symbol: "speaker.wave.2", tint: Ink.warn)
            speakWithSystem(prepared: prepared)
        }
    }

    private func speakWithSystem(prepared: PreparedSpeech) {
        let utterance = AVSpeechUtterance(string: prepared.plain)
        let savedID = Self.systemVoiceIdentifier
        if !savedID.isEmpty, let picked = AVSpeechSynthesisVoice(identifier: savedID) {
            utterance.voice = picked
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: prepared.language)
                ?? AVSpeechSynthesisVoice(language: "zh-CN")
        }
        let scaled = Float(Double(AVSpeechUtteranceDefaultSpeechRate) * Self.rateMultiplier)
        utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, scaled))
        isPaused = false
        synthesizer.speak(utterance)
    }

    // MARK: - Cloud TTS Client (OpenAI `/audio/speech` compatible)

    nonisolated static func speechEndpointURL(from parsedBase: URL) -> URL {
        var url = parsedBase
        let lower = url.path.lowercased()
        if lower.hasSuffix("/audio/speech") {
            return url
        }
        url.appendPathComponent("audio")
        url.appendPathComponent("speech")
        return url
    }

    static func synthesizeCloudAudio(text: String) async throws -> Data {
        let rawBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawBase.isEmpty else {
            throw VoiceTranscription.Problem.message("请先在语音设置中填写云端朗读地址。")
        }
        let parsed: VoiceEndpoint.Parsed
        switch VoiceEndpoint.parse(rawBase) {
        case .success(let p): parsed = p
        case .failure(let err): throw VoiceTranscription.Problem.message(err.localizedDescription)
        }
        let apiKey = await readKey(for: parsed.endpoint)
        guard !apiKey.isEmpty else {
            throw VoiceTranscription.Problem.message("请先填写云端朗读 API Key。")
        }

        let targetURL = speechEndpointURL(from: parsed.endpoint)
        let clipped = text.count > 4000 ? String(text.prefix(4000)) : text
        let payload: [String: Any] = [
            "model": cloudModel,
            "input": clipped,
            "voice": cloudVoice,
            "response_format": "mp3",
            "speed": max(0.25, min(4.0, rateMultiplier))
        ]
        var req = URLRequest(url: targetURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let guardDelegate = VoiceTranscription.SameOriginRedirectGuard(origin: parsed.endpoint)
        let session = URLSession(configuration: .ephemeral, delegate: guardDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw VoiceTranscription.Problem.message("云端朗读接口没有返回有效响应。")
        }
        if let finalURL = http.url, !VoiceEndpoint.allowsRedirect(from: parsed.endpoint, to: finalURL) {
            throw VoiceTranscription.Problem.message("云端朗读接口发生了跨站重定向，已拒绝。")
        }
        guard (200..<300).contains(http.statusCode), !data.isEmpty else {
            throw VoiceTranscription.Problem.message("云端朗读失败（HTTP \(http.statusCode)）。")
        }
        return data
    }

    // MARK: - AVSpeechSynthesizerDelegate & AVAudioPlayerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.speakingText = nil
            self.isPaused = false
            self.onStateChange?(nil)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.audioPlayer == nil && !self.isLoadingCloud {
                self.speakingText = nil
                self.isPaused = false
                self.onStateChange?(nil)
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.audioPlayer = nil
            self.speakingText = nil
            self.isPaused = false
            self.onStateChange?(nil)
        }
    }

    // MARK: - Text Sanitization, Secret Redaction & Language Detection

    private struct PreparedSpeech {
        let plain: String
        let language: String
    }

    private static func prepareTextForSpeech(_ raw: String) -> PreparedSpeech {
        let redactedInput = redactSecrets(raw)
        let plain = redactSecrets(stripMarkdownBlocks(redactedInput, dropCodeBlocks: false))
        let proseSample = redactSecrets(stripMarkdownBlocks(redactedInput, dropCodeBlocks: true))
        let detectionInput = proseSample.isEmpty ? plain : proseSample
        return PreparedSpeech(plain: plain, language: detectLanguage(for: detectionInput))
    }

    private static func stripMarkdownBlocks(_ raw: String, dropCodeBlocks: Bool) -> String {
        var source = raw
        if dropCodeBlocks {
            source = source.replacingOccurrences(of: #"```[\s\S]*?```"#, with: " ", options: .regularExpression)
            source = source.replacingOccurrences(of: #"`[^`\n]+`"#, with: " ", options: .regularExpression)
            source = source.replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
        } else {
            source = source.replacingOccurrences(of: #"(?m)^[ \t]*```[^\n]*\n?"#, with: "", options: .regularExpression)
        }
        source = source.replacingOccurrences(of: #"(?m)^[ \t]*#{1,6}[ \t]+"#, with: "", options: .regularExpression)
        source = source.replacingOccurrences(of: #"(?m)^[ \t]*>[ \t]?"#, with: "", options: .regularExpression)
        source = source.replacingOccurrences(of: #"(?m)^[ \t]*[-*_]{3,}[ \t]*$"#, with: "", options: .regularExpression)
        let parsed = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            .map { String($0.characters) } ?? source
        return parsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func redactSecrets(_ raw: String) -> String {
        var out = raw
        for secret in Vault.allStrings() where secret.count >= 6 {
            if out.contains(secret) {
                out = out.replacingOccurrences(of: secret, with: "（已跳过密钥）")
            }
        }
        return out
    }

    private static func detectLanguage(for sample: String) -> String {
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "zh-CN" }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 4)
        let dominant = recognizer.dominantLanguage

        var cjk = 0
        var kana = 0
        var hangul = 0
        var latin = 0
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) { kana += 1 }
            else if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v) { hangul += 1 }
            else if scalar.properties.isIdeographic { cjk += 1 }
            else if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) { latin += 1 }
        }

        if kana > 0 && (dominant == .japanese || (hypotheses[.japanese] ?? 0) >= 0.15) { return "ja-JP" }
        if hangul > 0 && (dominant == .korean || (hypotheses[.korean] ?? 0) >= 0.15) { return "ko-KR" }
        let total = cjk + kana + hangul + latin
        if cjk >= 2 && kana == 0 && total > 0 {
            let ratio = Double(cjk) / Double(total)
            let zhWeight = (hypotheses[.simplifiedChinese] ?? 0) + (hypotheses[.traditionalChinese] ?? 0)
            if ratio >= 0.15 || (cjk >= 4 && zhWeight >= 0.12) {
                return (hypotheses[.traditionalChinese] ?? 0) > (hypotheses[.simplifiedChinese] ?? 0) ? "zh-TW" : "zh-CN"
            }
        }
        if let dominant, let mapped = mapLanguage(dominant) { return mapped }
        if let top = hypotheses.max(by: { $0.value < $1.value }), top.value >= 0.35, let mapped = mapLanguage(top.key) {
            return mapped
        }
        if kana > 0 && kana + cjk >= hangul { return "ja-JP" }
        if hangul > 0 && hangul >= cjk { return "ko-KR" }
        if cjk > 0 { return "zh-CN" }
        if latin > 0 { return "en-US" }
        return "zh-CN"
    }

    private static func mapLanguage(_ lang: NLLanguage) -> String? {
        switch lang {
        case .simplifiedChinese: return "zh-CN"
        case .traditionalChinese: return "zh-TW"
        case .english: return "en-US"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        case .french: return "fr-FR"
        case .german: return "de-DE"
        case .spanish: return "es-ES"
        case .italian: return "it-IT"
        case .portuguese: return "pt-BR"
        case .russian: return "ru-RU"
        case .arabic: return "ar-SA"
        case .thai: return "th-TH"
        case .vietnamese: return "vi-VN"
        case .indonesian: return "id-ID"
        case .dutch: return "nl-NL"
        case .polish: return "pl-PL"
        case .turkish: return "tr-TR"
        case .hindi: return "hi-IN"
        case .undetermined: return nil
        default: return lang.rawValue
        }
    }
}
