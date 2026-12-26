import Foundation
import AVFoundation
import UIKit
import Combine

struct Utterance: Identifiable {
    let id = UUID()
    var start: Double
    var end: Double
    var availableAt: Double
    var text: String
    var isQuestion: Bool
    var speaker: String   // "me" | "other"
    var zh: String = ""
}

struct Candidate: Identifiable {
    let id = UUID()
    var start: Double
    var end: Double
    var text: String
    var zh: String
    var isUser: Bool
}

struct AnswerLine: Identifiable {
    let id = UUID()
    var en: String
    var zh: String
}

struct TelemetryRow: Codable {
    var t: Double
    var battery: Double
    var thermal: String
    var utts: Int
    var clicks: Int
    var memMB: Double
}

struct DiarSeg {
    var start: Double
    var end: Double
    var isUser: Bool
}

final class AppModel: ObservableObject {
    // MARK: UI state
    @Published var statusText = "待机"
    @Published var running = false
    @Published var enrolling = false
    @Published var enrollProgress = 0.0
    @Published var hasVoiceprint = false
    @Published var transcript: [Utterance] = []
    @Published var partialText = ""
    @Published var candidates: [Candidate] = []
    @Published var selectedCandidate = 0
    @Published var answers: [AnswerLine] = []
    @Published var answerRaw = ""
    @Published var batteryPercent = 0
    @Published var thermalText = "nominal"
    @Published var elapsedSec = 0
    @Published var clicksCount = 0
    @Published var logLines: [String] = []
    @Published var autoClickEnabled = true
    @Published var diarCount = 0
    @Published var modelReady = false

    // Settings
    @Published var apiURL: String = UserDefaults.standard.string(forKey: "apiURL") ?? "https://www.workbuddy.ai/v2/chat/completions" {
        didSet { UserDefaults.standard.set(apiURL, forKey: "apiURL") }
    }
    @Published var apiToken: String = UserDefaults.standard.string(forKey: "apiToken") ?? "" {
        didSet { UserDefaults.standard.set(apiToken, forKey: "apiToken") }
    }
    @Published var apiUserId: String = UserDefaults.standard.string(forKey: "apiUserId") ?? "" {
        didSet { UserDefaults.standard.set(apiUserId, forKey: "apiUserId") }
    }
    @Published var apiDomain: String = UserDefaults.standard.string(forKey: "apiDomain") ?? "www.workbuddy.ai" {
        didSet { UserDefaults.standard.set(apiDomain, forKey: "apiDomain") }
    }
    @Published var modelName: String = UserDefaults.standard.string(forKey: "modelName") ?? "hy4.1-flash" {
        didSet { UserDefaults.standard.set(modelName, forKey: "modelName") }
    }
    @Published var reasoningEffort: String = UserDefaults.standard.string(forKey: "reasoningEffort") ?? "none" {
        didSet { UserDefaults.standard.set(reasoningEffort, forKey: "reasoningEffort") }
    }

    // MARK: Sherpa objects
    private var recognizer: SherpaOnnxRecognizer!
    private var punct: SherpaOnnxOnlinePunctuationWrapper!
    private var embExtractor: SherpaOnnxSpeakerEmbeddingExtractorWrapper!
    private var userEmbedding: [Float]?

    // MARK: Audio
    private let audioEngine = AVAudioEngine()
    private let audioQueue = DispatchQueue(label: "asked.audio")
    private let diarQueue = DispatchQueue(label: "asked.diar", qos: .utility)
    private var audioConverter: AVAudioConverter?
    private var outputFormat: AVAudioFormat!
    private var ring: [Float] = []
    private var totalSamples: Int64 = 0
    private var asrSegStart: Double = 0
    private var lastPartialAt: Double = -10
    private var lastDiarAt: Double = -100
    private var partials: [(t: Double, segStart: Double, text: String)] = []
    private var diarSegs: [DiarSeg] = []
    private var translating = Set<UUID>()
    private var enrollBuffer: [Float] = []
    private var enrollTarget: Int = 0
    private var enrollTimer: Timer?
    private var timers: [Timer] = []
    private var telemetry: [TelemetryRow] = []
    private var startDate: Date?
    private var clickTask: Task<Void, Never>?
    private var sessionActive = false

    // MARK: Model paths
    private func resPath(_ rel: String) -> String {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Resources/" + rel).path,
            Bundle.main.resourceURL?.appendingPathComponent("Resources/" + rel).path ?? "",
            Bundle.main.resourceURL?.appendingPathComponent(rel).path ?? "",
        ]
        for c in candidates where FileManager.default.fileExists(atPath: c) { return c }
        return candidates[0]
    }

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        loadModels()
        refreshBattery()
    }

    func loadModels() {
        do {
            let asrDir = "asr"
            let modelConfig = sherpaOnnxOnlineModelConfig(
                tokens: resPath(asrDir + "/tokens.txt"),
                transducer: sherpaOnnxOnlineTransducerModelConfig(
                    encoder: resPath(asrDir + "/encoder.onnx"),
                    decoder: resPath(asrDir + "/decoder.onnx"),
                    joiner: resPath(asrDir + "/joiner.onnx")
                ),
                numThreads: 2
            )
            var config = sherpaOnnxOnlineRecognizerConfig(
                featConfig: sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80),
                modelConfig: modelConfig,
                enableEndpoint: true,
                rule1MinTrailingSilence: 1.2,
                rule2MinTrailingSilence: 0.8,
                rule3MinUtteranceLength: 12,
                decodingMethod: "greedy_search",
                maxActivePaths: 4
            )
            recognizer = SherpaOnnxRecognizer(config: &config)

            var pcfg = sherpaOnnxOnlinePunctuationConfig(
                model: sherpaOnnxOnlinePunctuationModelConfig(
                    cnnBiLstm: resPath("punct/model.int8.onnx"),
                    bpeVocab: resPath("punct/bpe.vocab"),
                    numThreads: 1
                )
            )
            punct = SherpaOnnxOnlinePunctuationWrapper(config: &pcfg)

            var ecfg = sherpaOnnxSpeakerEmbeddingExtractorConfig(
                model: resPath("emb/3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx"),
                numThreads: 2
            )
            embExtractor = SherpaOnnxSpeakerEmbeddingExtractorWrapper(config: &ecfg)
            outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)
            modelReady = true
            log("模型加载完成")
        } catch {
            log("模型加载失败: \(error)")
        }
    }

    func log(_ s: String) {
        let ts = String(format: "%.1f", elapsedSec)
        DispatchQueue.main.async {
            self.logLines.append("[\(ts)] \(s)")
            if self.logLines.count > 200 { self.logLines.removeFirst(self.logLines.count - 200) }
        }
    }

    // MARK: Voiceprint enrollment (10s)
    func startEnroll() {
        guard !enrolling && !running else { return }
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
            guard ok else { self.log("没有麦克风权限"); return }
            DispatchQueue.main.async { self.beginEnroll() }
        }
    }

    private func beginEnroll() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default, options: [])
            try session.setActive(true)
            enrollBuffer = []
            enrollTarget = 16000 * 10
            enrolling = true
            enrollProgress = 0
            statusText = "登记声纹：请播放本人 10 秒独说音频"
            try startEngine()
            enrollTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.enrollProgress = min(1.0, Double(self.enrollBuffer.count) / Double(self.enrollTarget))
                if self.enrollBuffer.count >= self.enrollTarget {
                    self.finishEnroll()
                }
            }
        } catch {
            log("录音启动失败: \(error)")
        }
    }

    private func finishEnroll() {
        enrollTimer?.invalidate(); enrollTimer = nil
        stopEngine()
        enrolling = false
        let clip = Array(enrollBuffer.prefix(64000))
        enrollBuffer = []
        if let v = embedding(of: clip) {
            userEmbedding = v
            hasVoiceprint = true
            statusText = "声纹登记完成"
            log("声纹登记完成（10s）")
        } else {
            statusText = "声纹登记失败"
            log("声纹提取失败")
        }
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    // MARK: Start / stop the 60-min session
    func startSession() {
        guard !running else { return }
        guard hasVoiceprint else { statusText = "请先登记声纹"; return }
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
            guard ok else { self.log("没有麦克风权限"); return }
            DispatchQueue.main.async { self.beginSession() }
        }
    }

    private func beginSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setPreferredSampleRate(16000)
            try session.setActive(true)
            UIApplication.shared.isIdleTimerDisabled = true
            UIScreen.main.brightness = 0.5
            transcript = []
            partials = []
            diarSegs = []
            candidates = []
            answers = []
            answerRaw = ""
            telemetry = []
            clicksCount = 0
            elapsedSec = 0
            startDate = Date()
            audioQueue.sync {
                self.ring = []
                self.totalSamples = 0
                self.asrSegStart = 0
                self.lastPartialAt = -10
                self.lastDiarAt = -100
            }
            try startEngine()
            running = true
            statusText = "运行中（60 分钟测试）"
            log("开始 60 分钟测试")

            let t1 = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                self?.tickTelemetry()
            }
            let t2 = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                guard let self, self.autoClickEnabled, self.running else { return }
                self.simulateClick()
            }
            timers = [t1, t2]
            RunLoop.main.add(t2, forMode: .common)
        } catch {
            log("启动失败: \(error)")
        }
    }

    func stopSession() {
        guard running else { return }
        running = false
        timers.forEach { $0.invalidate() }; timers = []
        clickTask?.cancel()
        stopEngine()
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false)
        saveTelemetry()
        statusText = "已停止"
        log("已停止")
    }

    private func startEngine() throws {
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        let input = audioEngine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        audioConverter = AVAudioConverter(from: inFormat, to: outputFormat)
        let outFormat = outputFormat!
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            guard let self, let converter = self.audioConverter else { return }
            let cap = AVAudioFrameCount(outFormat.sampleRate) * buffer.frameLength / AVAudioFrameCount(buffer.format.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
            var got = false
            let inputBlock: AVAudioConverterInputBlock = { _, status in
                if got { status.pointee = .noDataNow; return nil }
                got = true
                status.pointee = .haveData
                return buffer
            }
            var err: NSError?
            converter.convert(to: out, error: &err, withInputFrom: inputBlock)
            let n = Int(out.frameLength)
            guard n > 0, let ch = out.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: ch, count: n))
            if self.enrolling {
                self.enrollBuffer.append(contentsOf: samples)
            } else if self.running {
                self.audioQueue.async { self.handleSamples(samples) }
            }
        }
        audioEngine.prepare()
        try audioEngine.start()
    }

    private func stopEngine() {
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
    }

    // MARK: Audio processing (audioQueue)
    private func handleSamples(_ samples: [Float]) {
        ring.append(contentsOf: samples)
        let maxRing = 16000 * 26
        if ring.count > maxRing { ring.removeFirst(ring.count - maxRing) }
        totalSamples += Int64(samples.count)
        let now = Double(totalSamples) / 16000.0

        // ASR feed
        let g: Float = 1.0
        let scaled = samples.map { max(Float(-0.98), min(Float(0.98), $0 * g)) }
        recognizer.acceptWaveform(samples: scaled)
        while recognizer.isReady() { recognizer.decode() }
        let isEndpoint = recognizer.isEndpoint()
        let raw = recognizer.getResult().text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isEndpoint {
            if !raw.isEmpty {
                let pt = cleanPunct(punct.addPunct(text: raw.lowercased()))
                let segStart = asrSegStart
                let segEnd = now
                let sents = splitSentences(segStart, segEnd, pt)
                DispatchQueue.main.async {
                    for s in sents {
                        let u = Utterance(start: s.0, end: s.1, availableAt: segEnd, text: s.2, isQuestion: s.3, speaker: "other")
                        self.transcript.append(u)
                        if self.transcript.count > 300 { self.transcript.removeFirst(self.transcript.count - 300) }
                        self.translate(u.id)
                    }
                    self.partialText = ""
                }
            }
            recognizer.reset()
            asrSegStart = now
            lastPartialAt = now
            partials.append((now, now, ""))
        } else if now - lastPartialAt >= 0.5 && !raw.isEmpty {
            let pt = cleanPunct(punct.addPunct(text: raw.lowercased()))
            partials.append((now, asrSegStart, pt))
            if partials.count > 400 { partials.removeFirst(partials.count - 400) }
            lastPartialAt = now
            DispatchQueue.main.async { self.partialText = pt }
        }

        // Diarization every 15s over the last 18s window
        if now - lastDiarAt >= 15 && now >= 18 {
            lastDiarAt = now
            let win = Array(ring.suffix(16000 * 18))
            let winStart = now - Double(win.count) / 16000.0
            diarQueue.async { [weak self] in self?.runDiarization(win, winStart: winStart) }
        }
    }

    // MARK: Diarization + voiceprint
    private func runDiarization(_ window: [Float], winStart: Double) {
        guard let userEmb = userEmbedding else { return }
        let pyannote = sherpaOnnxOfflineSpeakerSegmentationPyannoteModelConfig(model: resPath("diar/model.int8.onnx"))
        let segCfg = sherpaOnnxOfflineSpeakerSegmentationModelConfig(pyannote: pyannote, numThreads: 1)
        let embCfg = sherpaOnnxSpeakerEmbeddingExtractorConfig(model: resPath("emb/3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx"), numThreads: 1)
        var cfg = sherpaOnnxOfflineSpeakerDiarizationConfig(
            segmentation: segCfg, embedding: embCfg,
            clustering: sherpaOnnxFastClusteringConfig(numClusters: 4, threshold: 0.5, computeConfidence: false),
            minDurationOn: 0.3, minDurationOff: 0.5
        )
        let wrapper = SherpaOnnxOfflineSpeakerDiarizationWrapper(config: &cfg)
        let segs = wrapper.process(samples: window)
        guard !segs.isEmpty else { return }
        // cluster embeddings
        var clusterVecs: [Int: [Float]] = [:]
        for s in segs {
            let a = max(0, Int(Float(s.start) * 16000))
            let b = min(window.count, Int(Float(s.end) * 16000))
            if b - a < 4800 { continue }
            if let v = embedding(of: Array(window[a..<b])) {
                if var acc = clusterVecs[s.speaker] {
                    for i in 0..<acc.count { acc[i] += v[i] }
                    clusterVecs[s.speaker] = acc
                } else {
                    clusterVecs[s.speaker] = v
                }
            }
        }
        var userClusters = Set<Int>()
        for (k, v) in clusterVecs {
            let sim = cosine(v, userEmb)
            if sim >= 0.45 { userClusters.insert(k) }
        }
        if userClusters.isEmpty, let best = clusterVecs.max(by: { cosine($0.value, userEmb) < cosine($1.value, userEmb) }) {
            if cosine(best.value, userEmb) >= 0.30 { userClusters.insert(best.key) }
        }
        let out = segs.map { s in DiarSeg(start: winStart + Double(s.start), end: winStart + Double(s.end), isUser: userClusters.contains(s.speaker)) }
        DispatchQueue.main.async {
            self.diarSegs.append(contentsOf: out)
            self.diarSegs.sort { $0.start < $1.start }
            let cutoff = winStart - 30
            self.diarSegs.removeAll { $0.end < cutoff }
            self.diarCount += 1
            // assign speakers to utterances
            for i in self.transcript.indices {
                var bestOv = 0.0
                var isU = false
                let u = self.transcript[i]
                for d in self.diarSegs {
                    let ov = min(u.end, d.end) - max(u.start, d.start)
                    if ov > bestOv { bestOv = ov; isU = d.isUser }
                }
                if bestOv > 0 {
                    self.transcript[i].speaker = isU ? "me" : "other"
                }
            }
        }
    }

    private func embedding(of samples: [Float]) -> [Float]? {
        guard embExtractor != nil else { return nil }
        var x = samples
        if x.count < 16000 {
            guard !x.isEmpty else { return nil }
            var tiled: [Float] = []
            while tiled.count < 16000 { tiled.append(contentsOf: x) }
            x = Array(tiled.prefix(16000))
        }
        if x.count > 64000 { x = Array(x.prefix(64000)) }
        let stream = embExtractor.createStream()
        stream.acceptWaveform(samples: x, sampleRate: 16000)
        stream.inputFinished()
        guard embExtractor.isReady(stream: stream) else { return nil }
        return embExtractor.compute(stream: stream)
    }

    // MARK: Text helpers
    private func cleanPunct(_ text: String) -> String {
        var t = text
        while t.contains(",,") { t = t.replacingOccurrences(of: ",,", with: ",") }
        t = t.replacingOccurrences(of: " ,", with: ",")
        t = t.replacingOccurrences(of: ",.", with: ".")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let words = t.split(separator: " ")
        guard words.count >= 2 else { return false }
        if t.contains("?") { return true }
        if t.range(of: "\\b(what|why|how|where|when|who|whom|whose|which)\\b", options: .regularExpression) != nil { return true }
        if t.range(of: "^(do|does|did|can|could|would|will|is|are|was|were|should|shall|have|has|am)\\b", options: .regularExpression) != nil { return true }
        if words.count >= 3, t.range(of: "\\b(right|okay|ok|yeah|really|huh)\\s*[.?,]*$", options: .regularExpression) != nil { return true }
        return false
    }

    private func splitSentences(_ segStart: Double, _ segEnd: Double, _ text: String) -> [(Double, Double, String, Bool)] {
        let pattern = "[^.?!]+[.?!]?"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var parts: [String] = []
        for m in matches {
            let p = cleanPunct(ns.substring(with: m.range))
            if p.rangeOfCharacter(from: .letters) != nil { parts.append(p) }
        }
        if parts.isEmpty { return [] }
        let total = parts.reduce(0) { $0 + max(1, $1.count) }
        let dur = max(0.05, segEnd - segStart)
        var cum = 0
        var out: [(Double, Double, String, Bool)] = []
        for (i, p) in parts.enumerated() {
            let a = segStart + dur * Double(cum) / Double(total)
            cum += max(1, p.count)
            let b = (i == parts.count - 1) ? segEnd : segStart + dur * Double(cum) / Double(total)
            out.append((a, b, p, isQuestion(p)))
        }
        return out
    }

    // MARK: Online LLM (translation + answers)
    private func requestHeaders() -> [String: String] {
        var h: [String: String] = [
            "Authorization": "Bearer \(apiToken)",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "WorkBuddy/5.13.2 WorkBuddy/5.13.2 CLI/2.185.0",
            "X-Product": "SaaS",
            "X-IDE-Type": "WorkBuddy",
            "X-IDE-Name": "WorkBuddy",
            "X-IDE-Version": "5.13.2",
            "X-Requested-With": "XMLHttpRequest",
            "X-Agent-Intent": "craft",
            "X-Agent-Purpose": "conversation",
            "X-Agent-Type": "main",
            "X-Domain": apiDomain,
            "X-Conversation-Message-ID": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            "X-Request-ID": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            "X-Conversation-ID": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            "X-Conversation-Request-ID": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            "X-Stainless-Retry-Count": "0",
            "X-Stainless-Timeout": "1200",
            "X-Stainless-Lang": "js",
            "X-Stainless-Package-Version": "7.39.0",
            "X-Stainless-OS": "iOS",
            "X-Stainless-Arch": "arm64",
            "X-Stainless-Runtime": "node",
            "X-Stainless-Runtime-Version": "v22.21.1",
        ]
        if !apiUserId.isEmpty { h["X-User-Id"] = apiUserId }
        return h
    }

    private func translate(_ id: UUID) {
        guard !translating.contains(id) else { return }
        guard let idx = transcript.firstIndex(where: { $0.id == id }) else { return }
        let src = transcript[idx].text
        guard !apiToken.isEmpty, !src.isEmpty else { return }
        translating.insert(id)
        let body: [String: Any] = [
            "model": modelName,
            "stream": false,
            "max_tokens": 800,
            "reasoning_effort": reasoningEffort,
            "messages": [
                ["role": "system", "content": "Translate the following English seminar sentence into natural simplified Chinese. Output ONLY the Chinese translation, nothing else."],
                ["role": "user", "content": src],
            ],
        ]
        sendJSON(body) { [weak self] text in
            guard let self else { return }
            DispatchQueue.main.async {
                if let i = self.transcript.firstIndex(where: { $0.id == id }) {
                    self.transcript[i].zh = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                self.translating.remove(id)
            }
        }
    }

    private func sendJSON(_ body: [String: Any], completion: @escaping (String) -> Void) {
        guard let url = URL(string: apiURL) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        for (k, v) in requestHeaders() { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let msg = choices.first?["message"] as? [String: Any],
                  let content = msg["content"] as? String else {
                completion("")
                return
            }
            completion(content)
        }.resume()
    }

    // MARK: Click -> candidates -> streaming answers
    func simulateClick() {
        clickAt(Double(totalSamples) / 16000.0)
    }

    func manualClick() {
        clickAt(Double(totalSamples) / 16000.0)
    }

    private func clickAt(_ now: Double) {
        clicksCount += 1
        var pool: [(Double, Double, String, Bool)] = []
        for u in transcript where u.availableAt <= now && u.end <= now + 0.05 && u.end >= now - 30 && u.end > u.start {
            pool.append((u.start, u.end, u.text, u.speaker == "me"))
        }
        // latest partial
        if let p = partials.last, p.t <= now, p.t > (pool.map { $0.1 }.max() ?? -1) {
            for s in splitSentences(p.segStart, p.t, p.text) {
                let isU = isUserByDiar(s.0, s.0 + 0.65 * (s.1 - s.0))
                pool.append((s.0, s.1, s.2, isU))
            }
        }
        var qs = pool.filter { isQuestion($0.2) && !$0.3 }.sorted { $0.1 > $1.1 }
        var picked: [(Double, Double, String, Bool)] = []
        for c in qs {
            var dup = false
            for e in picked {
                let ov = min(c.1, e.1) - max(c.0, e.0)
                let md = max(1e-3, min(c.1 - c.0, e.1 - e.0))
                if ov / md >= 0.5 || c.2.lowercased() == e.2.lowercased() { dup = true; break }
            }
            if !dup { picked.append(c) }
            if picked.count >= 3 { break }
        }
        var cands: [Candidate] = []
        for c in picked {
            var zh = ""
            if let u = transcript.first(where: { abs($0.start - c.0) < 0.6 && $0.text == c.2 }) { zh = u.zh }
            cands.append(Candidate(start: c.0, end: c.1, text: c.2, zh: zh, isUser: false))
        }
        DispatchQueue.main.async {
            self.candidates = cands
            self.selectedCandidate = 0
            self.answers = []
            self.answerRaw = ""
            self.log("点击 #\(self.clicksCount)：\(cands.count) 个候选")
            if let first = cands.first {
                if first.zh.isEmpty { self.translateCandidate(first) }
                self.requestAnswers(question: first.text)
            }
        }
    }

    private func isUserByDiar(_ a: Double, _ b: Double) -> Bool {
        var best = 0.0
        var isU = false
        for d in diarSegs {
            let ov = min(b, d.end) - max(a, d.start)
            if ov > best { best = ov; isU = d.isUser }
        }
        return isU
    }

    private func translateCandidate(_ c: Candidate) {
        guard !apiToken.isEmpty else { return }
        let body: [String: Any] = [
            "model": modelName, "stream": false, "max_tokens": 800, "reasoning_effort": reasoningEffort,
            "messages": [
                ["role": "system", "content": "Translate the following English seminar question into natural simplified Chinese. Output ONLY the Chinese translation."],
                ["role": "user", "content": c.text],
            ],
        ]
        sendJSON(body) { [weak self] text in
            guard let self else { return }
            DispatchQueue.main.async {
                if let i = self.candidates.firstIndex(where: { $0.id == c.id }) {
                    self.candidates[i].zh = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
    }

    func selectCandidate(_ idx: Int) {
        guard idx < candidates.count else { return }
        selectedCandidate = idx
        let c = candidates[idx]
        if c.zh.isEmpty { translateCandidate(c) }
        requestAnswers(question: c.text)
    }

    private func requestAnswers(question: String) {
        guard !apiToken.isEmpty else { log("未设置 API Token"); return }
        clickTask?.cancel()
        answers = []
        answerRaw = ""
        let sys = "You help an international student answer a seminar question out loud. Give EXACTLY 2 different spoken English answers. Each English answer MUST be at most 15 words, using simple conversational English. Under each English answer put its Chinese meaning on the next line. Output EXACTLY 4 lines and nothing else (no markdown, no numbering):\nEN: <english answer 1>\nZH: <中文意思1>\nEN: <english answer 2>\nZH: <中文意思2>"
        let body: [String: Any] = [
            "model": modelName, "stream": true, "max_tokens": 1500, "temperature": 0.3, "reasoning_effort": reasoningEffort,
            "messages": [["role": "system", "content": sys], ["role": "user", "content": "Question: \(question)"]],
        ]
        guard let url = URL(string: apiURL) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        for (k, v) in requestHeaders() { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        clickTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (bytes, _) = try await URLSession.shared.bytes(for: req)
                var buf = ""
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    guard line.hasPrefix("data:") else { continue }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { break }
                    guard let d = payload.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                          let choices = obj["choices"] as? [[String: Any]],
                          let delta = choices.first?["delta"] as? [String: Any],
                          let c = delta["content"] as? String else { continue }
                    buf += c
                    await MainActor.run {
                        self.answerRaw = buf
                        self.parseAnswers(buf)
                    }
                }
            } catch {
                self.log("回答请求失败: \(error.localizedDescription)")
            }
        }
    }

    private func parseAnswers(_ raw: String) {
        var en: [String] = []
        var zh: [String] = []
        for ln in raw.split(separator: "\n") {
            let s = ln.trimmingCharacters(in: .whitespaces)
            let up = s.uppercased()
            if up.hasPrefix("EN:") { en.append(String(s.dropFirst(3)).trimmingCharacters(in: .whitespaces)) }
            else if up.hasPrefix("ZH:") { zh.append(String(s.dropFirst(3)).trimmingCharacters(in: .whitespaces)) }
        }
        var lines: [AnswerLine] = []
        for i in 0..<max(en.count, zh.count) {
            lines.append(AnswerLine(en: i < en.count ? en[i] : "", zh: i < zh.count ? zh[i] : ""))
        }
        answers = lines
    }

    // MARK: Telemetry
    private func refreshBattery() {
        let level = UIDevice.current.batteryLevel
        batteryPercent = level < 0 ? -1 : Int(round(level * 100))
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermalText = "nominal"
        case .fair: thermalText = "fair"
        case .serious: thermalText = "serious"
        case .critical: thermalText = "critical"
        @unknown default: thermalText = "unknown"
        }
    }

    private func tickTelemetry() {
        refreshBattery()
        if let st = startDate { elapsedSec = Int(Date().timeIntervalSince(st)) }
        let mem = memoryFootprintMB()
        let row = TelemetryRow(t: Double(elapsedSec), battery: Double(batteryPercent), thermal: thermalText, utts: transcript.count, clicks: clicksCount, memMB: mem)
        telemetry.append(row)
        if telemetry.count % 6 == 0 { saveTelemetry() }
    }

    private func saveTelemetry() {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = docs.appendingPathComponent("telemetry.json")
        if let data = try? JSONEncoder().encode(telemetry) { try? data.write(to: url) }
    }

    func telemetryURL() -> URL? {
        saveTelemetry()
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("telemetry.json")
    }
}

func memoryFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
    let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    if kerr == KERN_SUCCESS { return Double(info.phys_footprint) / 1048576.0 }
    return 0
}

func cosine(_ a: [Float], _ b: [Float]) -> Float {
    guard a.count == b.count, !a.isEmpty else { return 0 }
    var dot: Float = 0, na: Float = 0, nb: Float = 0
    for i in 0..<a.count {
        dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i]
    }
    return dot / (sqrt(na) * sqrt(nb) + 1e-9)
}
