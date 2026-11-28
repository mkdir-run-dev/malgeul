import Foundation

/// 단축키를 누른 동안 들어온 샘플을 모은다. append 는 오디오 스레드, end 는 메인 스레드에서 부른다. 상태는 모두 잠금 안에서 바뀐다.
final class Utterance: @unchecked Sendable {
    /// end() 뒤에도 IO 버퍼에 남아 있던 마지막 소리를 이 시간까지 받는다.
    static let graceSeconds = 0.04

    /// 단축키를 누른 뒤 첫 오디오 청크가 도착하기까지 걸린 시간(밀리초). 오디오 스레드에서 한 번만 불린다.
    private let onFirstChunk: ((Double) -> Void)?
    let startedAt = Date()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var endedAt: Date?
    private var cancelled = false
    private var rawPeak: [Float] = []
    private var rawTotal: [Float] = []
    private var convertedTotal: Float = 0
    private var convertedPeak: Float = 0
    private var buffers = 0
    private var emptyConversions = 0

    init(onFirstChunk: ((Double) -> Void)? = nil) {
        self.onFirstChunk = onFirstChunk
    }

    func append(_ chunk: [Float], rawLevels: [Float]) {
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        if let endedAt, Date() > endedAt.addingTimeInterval(Utterance.graceSeconds) {
            lock.unlock()
            return
        }
        if chunk.isEmpty {
            emptyConversions += 1
            lock.unlock()
            return
        }
        let first = samples.isEmpty
        samples.append(contentsOf: chunk)
        let delay = first ? Date().timeIntervalSince(startedAt) * 1000 : 0
        // 오디오 요약(발화당 한 줄)용.
        let level = Rejection.rms(chunk)
        convertedTotal += level
        convertedPeak = max(convertedPeak, level)
        if rawPeak.isEmpty, !rawLevels.isEmpty {
            rawPeak = Array(repeating: 0, count: rawLevels.count)
            rawTotal = Array(repeating: 0, count: rawLevels.count)
        }
        for (channel, value) in rawLevels.enumerated() where channel < rawPeak.count {
            rawTotal[channel] += value
            rawPeak[channel] = max(rawPeak[channel], value)
        }
        buffers += 1
        lock.unlock()
        if first {
            onFirstChunk?(delay)
        }
    }

    /// 받은 청크 수.
    var chunkCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return buffers
    }

    /// 이 발화의 오디오 요약: 채널 수, 채널별 원본 RMS(평균·최대), 변환 후 RMS(평균·최대).
    func audioSummary() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard buffers > 0 else {
            return "버퍼 없음 · 빈 변환 \(emptyConversions)개"
        }
        let raw = rawPeak.isEmpty
            ? "-"
            : rawPeak.indices.map { String(format: "ch%d 평균 %.5f 최대 %.5f", $0, rawTotal[$0] / Float(buffers), rawPeak[$0]) }.joined(separator: ", ")
        return String(format: "원본 %dch RMS %@ · 변환 후 RMS 평균 %.5f 최대 %.5f · 버퍼 %d개 · 빈 변환 %d개", rawPeak.count, raw, convertedTotal / Float(buffers), convertedPeak, buffers, emptyConversions)
    }

    func end() {
        lock.lock()
        defer { lock.unlock() }
        if endedAt == nil {
            endedAt = Date()
        }
    }

    /// 잠금·잠자기처럼 이 발화를 버려야 할 때. 모으기를 멈추고, 받아쓰는 중이면 붙여넣지 않는다.
    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    var elapsed: TimeInterval {
        Date().timeIntervalSince(startedAt)
    }

    var sampleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return samples.count
    }

    func take() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }
}

/// 지금 녹음 중인 발화 하나를 가리킨다.
final class Recorder {
    private let lock = NSLock()
    private var current: Utterance?
    private var levelValue: Float = 0

    /// 마지막 청크의 RMS. 스피너 속도와 레벨 바에 쓴다.
    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        return levelValue
    }

    func begin(onFirstChunk: ((Double) -> Void)? = nil) -> Utterance {
        lock.lock()
        defer { lock.unlock() }
        let utterance = Utterance(onFirstChunk: onFirstChunk)
        current = utterance
        levelValue = 0
        return utterance
    }

    /// 녹음을 끝내고 발화를 돌려준다. 이미 끝낸 상태면 nil 이다.
    func end() -> Utterance? {
        lock.lock()
        defer { lock.unlock() }
        guard let utterance = current else { return nil }
        utterance.end()
        current = nil
        return utterance
    }

    func append(_ chunk: [Float], level: Float, rawLevels: [Float]) {
        lock.lock()
        let utterance = current
        if utterance != nil {
            levelValue = level
        }
        lock.unlock()
        utterance?.append(chunk, rawLevels: rawLevels)
    }
}

/// Python 판 reject_reason / is_hallucination 과 같은 버림 기준.
enum Rejection {
    static let sampleRate = 16000.0
    static let minSeconds = 0.4
    static let silenceRMS: Float = 0.004
    static let hallucinationMaxSeconds = 1.0
    static let hallucinationMaxRMS: Float = 0.02
    static let hallucinations: Set<String> = [
        "감사합니다",
        "시청해주셔서감사합니다",
        "구독과좋아요부탁드립니다",
        "감사합니다구독과좋아요부탁드립니다",
        "thanksforwatching",
        "thankyouforwatching",
    ]

    static func rms(_ samples: [Float]) -> Float {
        guard let base = samples.withUnsafeBufferPointer({ $0.baseAddress }) else { return 0 }
        return rms(base, count: samples.count)
    }

    /// 오디오 버퍼처럼 포인터로 주어진 샘플의 RMS.
    static func rms(_ samples: UnsafePointer<Float>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var total = 0.0
        for index in 0 ..< count {
            let value = Double(samples[index])
            total += value * value
        }
        return Float((total / Double(count)).squareRoot())
    }

    static func seconds(_ samples: [Float]) -> Double {
        Double(samples.count) / sampleRate
    }

    /// 디코드 전에 버려야 하면 이유를 돌려준다.
    static func preReason(seconds: Double, rms: Float) -> String? {
        if seconds < minSeconds {
            return "너무 짧음"
        }
        if rms < silenceRMS {
            return "무음"
        }
        return nil
    }

    /// 짧고 소리가 작은 녹음이 환각 문구 하나로만 나왔으면 true. 애매하면 살린다.
    static func isHallucination(_ text: String, seconds: Double, rms: Float) -> Bool {
        if seconds > hallucinationMaxSeconds || rms >= hallucinationMaxRMS {
            return false
        }
        return hallucinations.contains(normalized(text))
    }

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "[\\W_]+", with: "", options: .regularExpression).lowercased()
    }
}
