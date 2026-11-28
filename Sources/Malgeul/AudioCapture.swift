import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation

/// 어떤 포맷이든 16kHz mono float32 로 바꾼다. 변환기는 오디오 탭 스레드에서만 쓴다.
final class Mono16kConverter {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let converter: AVAudioConverter?
    private let source: AVAudioFormat

    init?(source: AVAudioFormat) {
        self.source = source
        // AVAudioConverter 는 채널을 섞지 않고 채널 0 만 쓴다. 여러 채널이면 먼저 평균으로 모노를 만들어 넘긴다.
        if source == Self.format {
            converter = nil
        } else if source.channelCount == 1 {
            guard let made = AVAudioConverter(from: source, to: Self.format) else { return nil }
            converter = made
        } else {
            guard let mono = Self.monoFormat(rate: source.sampleRate), let made = AVAudioConverter(from: mono, to: Self.format) else { return nil }
            converter = made
        }
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard let converter else { return Self.floats(buffer) }
        let ratio = Self.format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return [] }
        guard let mono = Self.mixed(buffer, channels: Int(source.channelCount)) else { return [] }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return mono
        }
        if status == .error {
            Log.error("오디오 변환 실패: \(error?.localizedDescription ?? "알 수 없음")")
            return []
        }
        return Self.floats(output)
    }

    private static func monoFormat(rate: Double) -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
    }

    /// 채널이 여러 개이면 평균으로 모노 버퍼를 만든다. 한쪽 채널에만 소리가 있어도 살아남는다.
    private static func mixed(_ buffer: AVAudioPCMBuffer, channels: Int) -> AVAudioPCMBuffer? {
        guard channels > 1 else { return buffer }
        guard let input = buffer.floatChannelData, let mono = AVAudioPCMBuffer(pcmFormat: monoFormat(rate: buffer.format.sampleRate)!, frameCapacity: max(buffer.frameLength, 1)) else {
            return nil
        }
        mono.frameLength = buffer.frameLength
        let output = mono.floatChannelData![0]
        let scale = 1 / Float(channels)
        for index in 0 ..< Int(buffer.frameLength) {
            var total: Float = 0
            for channel in 0 ..< channels {
                total += input[channel][index]
            }
            output[index] = total * scale
        }
        return mono
    }

    /// 변환기에 남아 있는 마지막 샘플을 받아낸다.
    func flush() -> [Float] {
        guard let converter else { return [] }
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: 4096) else { return [] }
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            outStatus.pointee = .endOfStream
            return nil
        }
        return status == .error ? [] : Self.floats(output)
    }

    static func floats(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}

/// AVCaptureSession 오디오로 입력을 받아 16kHz mono 청크로 넘긴다.
/// AVAudioEngine 은 기본 입력 장치에 먼저 묶인 뒤 장치를 바꾸는 방식이라, 기본 입력과 C300 의 포맷(주파수·채널)이 다르면
/// 시작이 실패하거나 버퍼가 오지 않았다. AVCaptureSession 은 장치를 직접 지정해 그 영향을 받지 않는다.
/// 캡처는 단축키를 누른 때에만 열고, 한 번 열 때마다 새로 만든다. 장치 상태가 바뀌거나 버퍼가 안 오면 버리고 다시 만든다.
/// 시작과 닫기는 별도 스레드에서 하므로 오디오가 느려도 메인 스레드는 멈추지 않는다.
final class AudioCapture {
    /// 쓰고 있거나 쓰게 될 입력 장치.
    struct Input: Equatable {
        enum Reason {
            case c300
            case missingC300
            case selectFailed
        }

        // AVCaptureDevice.uniqueID
        let uid: String
        let name: String
        let reason: Reason

        /// C300 이 아닌 다른 장치로 녹음할 때만 쓰는 안내. C300 이면 nil.
        var fallbackText: String? {
            switch reason {
            case .c300: nil
            case .missingC300: "C300 없음 → \(name)로 녹음"
            case .selectFailed: "C300 지정 실패 → \(name)로 녹음"
            }
        }

        /// 메뉴에 보이는 장치 안내. C300 이면 이름만, 아니면 어느 장치로 녹음하는지.
        var text: String {
            fallbackText ?? name
        }

        /// 이 장치의 CoreAudio ID. UID 로 찾지 못하면 nil.
        var identifier: AudioDeviceID? {
            AudioDevices.inputIdentifier(forUID: uid)
        }
    }

    /// 입력 노드에 장치를 지정한 결과(명령행 검사 --device-check --apply 만 쓴다).
    struct Selection {
        let identifier: AudioDeviceID
        // 지정 뒤 같은 프로퍼티를 다시 읽은 값. 읽기에 실패하면 nil.
        let applied: AudioDeviceID?
    }

    enum Failure: LocalizedError {
        case unsupportedFormat
        case noAudioUnit
        case noInputDevice
        case captureNotRunning
        case unknownDevice(String)
        case selectDevice(Int32)

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat:
                "입력 장치 포맷을 16kHz mono 로 바꿀 수 없습니다"
            case .noAudioUnit:
                "입력 노드의 AudioUnit 을 가져오지 못했습니다"
            case .noInputDevice:
                "입력 장치가 없습니다"
            case .captureNotRunning:
                "마이크 캡처를 시작하지 못했습니다"
            case .unknownDevice(let uid):
                "UID 를 CoreAudio 입력 장치로 찾지 못했습니다 (\(uid))"
            case .selectDevice(let status):
                "입력 장치를 지정하지 못했습니다 (OSStatus \(status))"
            }
        }
    }

    /// 캡처를 다시 만드는 계기.
    struct Change {
        enum Kind {
            case engine
            case deviceList
            case defaultInput
            case sampleRate
            case alive
        }

        let kind: Kind
        let text: String
    }

    static let c300Name = "MATA STUDIO C300"
    /// 캡처 하나를 시작하고 기다리는 최대 시간. 지나면 그 캡처는 버리고 다시 시도한다.
    static let startTimeout: TimeInterval = 5
    /// 열다가 실패하거나 시간이 초과됐을 때의 최대 시도 횟수. 장치가 샘플레이트를 바꾸는 동안은 시작이 실패할 수 있어 여유를 둔다.
    static let maxStartAttempts = 6
    /// 연 뒤 이 시간 안에 버퍼가 하나도 안 오면 그 캡처는 못 쓴 것으로 보고 새로 만든다. 재시도마다 0.3초씩 더 기다린다.
    static let firstBufferTimeout: TimeInterval = 0.5
    static let maxBufferRetries = 3
    /// 재시도가 모두 실패했을 때 HUD 에 보이는 안내.
    static let micUnresponsiveText = "마이크 응답 없음 — C300 다시 꽂기"
    // 캡처를 방금 열면 CoreAudio 가 저절로 장치 알림을 보낸다. 이 시간 안의 알림은 오탐으로 본다.
    private static let settleSeconds = 0.6

    /// 캡처 버퍼를 앱으로 넘기는 대리자.
    private final class SampleSink: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
        weak var owner: AudioCapture?
        weak var session: Session?

        func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
            guard let session else { return }
            owner?.deliver(sampleBuffer, from: session)
        }
    }

    /// 한 번 열 때마다 새로 만드는 캡처. 닫으면 다시는 쓰지 않는다.
    private final class Session {
        let capture = AVCaptureSession()
        let input: Input
        let device: AVCaptureDevice
        // 감시용 CoreAudio 장치. 못 찾으면 nil.
        let deviceID: AudioDeviceID?
        let index: Int
        let installedAt = Date()
        var sampleRate: Double = 0
        var openSeconds: TimeInterval = 0
        // AudioCapture.lock 으로 보호한다.
        var buffers = 0

        private let output = AVCaptureAudioDataOutput()
        private let sink = SampleSink()
        private let sampleQueue = DispatchQueue(label: "com.bagjongyeon.malgeul.audio.samples")
        private let lock = NSLock()
        private var closed = false
        private var observers: [NSObjectProtocol] = []
        private var systemListeners: [(address: AudioObjectPropertyAddress, block: AudioPropertyListenerBlock)] = []
        private var deviceListeners: [(address: AudioObjectPropertyAddress, block: AudioPropertyListenerBlock)] = []
        private let events = DispatchQueue(label: "com.bagjongyeon.malgeul.audio.events")

        init(input: Input, device: AVCaptureDevice, deviceID: AudioDeviceID?, index: Int, owner: AudioCapture) {
            self.input = input
            self.device = device
            self.deviceID = deviceID
            self.index = index
            sink.owner = owner
            sink.session = self
        }

        var isRunning: Bool {
            capture.isRunning
        }

        func start() throws {
            let deviceInput = try AVCaptureDeviceInput(device: device)
            capture.beginConfiguration()
            capture.addInput(deviceInput)
            output.setSampleBufferDelegate(sink, queue: sampleQueue)
            capture.addOutput(output)
            capture.commitConfiguration()
            capture.startRunning()
            sampleRate = deviceID.flatMap { AudioDevices.nominalSampleRate($0) } ?? 0
            guard capture.isRunning else { throw Failure.captureNotRunning }
        }

        func close() {
            lock.lock()
            let first = !closed
            closed = true
            let notifications = observers
            let system = systemListeners
            let own = deviceListeners
            observers = []
            systemListeners = []
            deviceListeners = []
            lock.unlock()
            guard first else { return }
            notifications.forEach(NotificationCenter.default.removeObserver)
            for (address, block) in system {
                var query = address
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &query, events, block)
            }
            if let deviceID {
                for (address, block) in own {
                    var query = address
                    AudioObjectRemovePropertyListenerBlock(deviceID, &query, events, block)
                }
            }
            output.setSampleBufferDelegate(nil, queue: nil)
            capture.stopRunning()
            capture.beginConfiguration()
            capture.inputs.forEach(capture.removeInput)
            capture.outputs.forEach(capture.removeOutput)
            capture.commitConfiguration()
        }

        /// 캡처 오류·중단, 장치 연결 끊김, 장치 목록, 기본 입력, 선택 장치의 샘플레이트와 alive 를 감시한다.
        func startWatching(_ report: @escaping (Change) -> Void) {
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: .AVCaptureSessionRuntimeError, object: capture, queue: nil) { note in
                let code = (note.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.code ?? 0
                report(Change(kind: .engine, text: "캡처 세션 오류(\(code))"))
            })
            observers.append(center.addObserver(forName: .AVCaptureSessionWasInterrupted, object: capture, queue: nil) { _ in
                report(Change(kind: .engine, text: "캡처 세션 중단"))
            })
            observers.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { _ in
                report(Change(kind: .alive, text: "장치 연결 끊김"))
            })
            addSystem(kAudioHardwarePropertyDevices) {
                report(Change(kind: .deviceList, text: "장치 목록 변경"))
            }
            addSystem(kAudioHardwarePropertyDefaultInputDevice) {
                report(Change(kind: .defaultInput, text: "기본 입력 변경"))
            }
            guard let deviceID else { return }
            addDevice(deviceID, kAudioDevicePropertyNominalSampleRate) { [weak self] in
                let rate = AudioDevices.nominalSampleRate(deviceID) ?? 0
                report(Change(kind: .sampleRate, text: "샘플레이트 변경 \(Int(self?.sampleRate ?? 0))→\(Int(rate))"))
            }
            addDevice(deviceID, kAudioDevicePropertyDeviceIsAlive) {
                let alive = AudioDevices.isAlive(deviceID)
                report(Change(kind: .alive, text: alive ? "장치 복귀(alive 1)" : "장치 응답 없음(alive 0)"))
            }
        }

        private func addSystem(_ selector: AudioObjectPropertySelector, _ handler: @escaping () -> Void) {
            let address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var query = address
            let block: AudioPropertyListenerBlock = { _, _ in
                handler()
            }
            guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &query, events, block) == noErr else { return }
            systemListeners.append((address, block))
        }

        private func addDevice(_ deviceID: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ handler: @escaping () -> Void) {
            let address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var query = address
            let block: AudioPropertyListenerBlock = { _, _ in
                handler()
            }
            guard AudioObjectAddPropertyListenerBlock(deviceID, &query, events, block) == noErr else { return }
            deviceListeners.append((address, block))
        }
    }

    /// 한 번의 시작 시도 결과를 스레드 사이에서 넘기는 상자.
    private enum Outcome {
        case success(Session)
        case failure(String)
    }

    private final class Attempt {
        private let lock = NSLock()
        private let finished = DispatchSemaphore(value: 0)
        private var stored: Outcome?
        // 기다리는 쪽이 포기했다.
        private var abandoned = false

        /// 시작 스레드가 결과를 넣는다. 이미 포기된 상태면 false(세션은 호출한 쪽이 닫는다).
        func complete(_ result: Outcome) -> Bool {
            lock.lock()
            let givenUp = abandoned
            if !givenUp {
                stored = result
            }
            lock.unlock()
            finished.signal()
            return !givenUp
        }

        /// 최대 timeout 까지 기다린다. 시간 안에 결과가 없으면 nil.
        func take(timeout: TimeInterval) -> Outcome? {
            guard finished.wait(timeout: .now() + timeout) == .success else {
                lock.lock()
                abandoned = true
                lock.unlock()
                return nil
            }
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    private let lock = NSLock()
    private let coordinator = DispatchQueue(label: "com.bagjongyeon.malgeul.audio", qos: .userInitiated)
    private let timers = DispatchQueue(label: "com.bagjongyeon.malgeul.audio.timers")
    // 열어 달라는 요청(wanted)과 실제 상태(session) 를 따로 둔다.
    private var wanted = false
    private var session: Session?
    private var coordinating = false
    // 버퍼 0 으로 다시 만든 횟수와 시작을 시도한 횟수. 열기 요청마다 0 부터 시작한다.
    private var bufferRetries = 0
    private var startAttempts = 0
    private var attemptsInFlight = 0
    // stop 이나 재구성으로 진행 중인 시작이 무의미해졌음을 알린다.
    private var generation = 0
    private(set) var openCount = 0
    private(set) var bufferCount = 0
    private var chosen: Input?
    private var lastOpen: TimeInterval = 0
    private var converter: Mono16kConverter?
    private var converterFormat: AVAudioFormat?
    // 검사용: 번호가 이 값보다 작은 캡처는 열려도 버퍼가 안 오는 것처럼 만든다.
    var simulatedSilenceBelow = 0

    /// 오디오 스레드에서 부른다: 16kHz mono 청크, 그 청크의 RMS, 변환 전 채널별 RMS(float 버퍼가 아니면 빈 배열).
    /// 변환이 빈 결과를 낸 때도 빈 청크로 부른다.
    var onChunk: (([Float], Float, [Float]) -> Void)?

    /// 캡처를 다시 만들었거나 끝내 열지 못했을 때의 안내. 백그라운드에서 불린다.
    var onEvent: ((String) -> Void)?

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return session != nil
    }

    /// 마지막으로 열 때 실제로 쓴 장치.
    var input: Input? {
        lock.lock()
        defer { lock.unlock() }
        return chosen
    }

    /// 마지막으로 캡처를 여는 데 걸린 시간(초).
    var openSeconds: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return lastOpen
    }

    /// 지금 열려 있는 캡처의 입력 샘플레이트. 닫혀 있으면 0.
    var sampleRate: Double {
        lock.lock()
        defer { lock.unlock() }
        return session?.sampleRate ?? 0
    }

    /// 쓰고 있는 장치. 열려 있지 않으면 다음에 열면 쓰게 될 장치.
    var currentInput: Input? {
        isRunning ? input : Self.preferredInput()
    }

    static func isC300(_ device: AVCaptureDevice) -> Bool {
        device.localizedName.uppercased().contains(c300Name)
    }

    /// 입력 장치 후보.
    static func inputDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices
            .filter { !$0.formats.isEmpty }
    }

    /// 켜 두어야 하는 입력 장치. 장치명에 MATA STUDIO C300 이 있으면 그것, 없으면 기본 입력.
    static func preferredInputDevice() -> AVCaptureDevice? {
        inputDevices().first { isC300($0) } ?? AVCaptureDevice.default(for: .audio)
    }

    static func describe(_ device: AVCaptureDevice) -> Input {
        Input(uid: device.uniqueID, name: device.localizedName, reason: isC300(device) ? .c300 : .missingC300)
    }

    static func preferredInput() -> Input? {
        preferredInputDevice().map(describe)
    }

    /// UID 문자열을 AudioDeviceID 로 바꿔 입력 노드에 지정한다. 명령행 검사(--device-check --apply)만 쓴다. ID 는 캐시하지 않는다.
    static func select(_ device: AVCaptureDevice, on node: AVAudioInputNode) throws -> Selection {
        guard let unit = node.audioUnit else { throw Failure.noAudioUnit }
        guard let identifier = AudioDevices.inputIdentifier(forUID: device.uniqueID) else {
            throw Failure.unknownDevice(device.uniqueID)
        }
        var value = identifier
        let status = AudioUnitSetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &value, UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else { throw Failure.selectDevice(status) }
        // 같은 프로퍼티를 다시 읽어 지정이 됐는지 본다.
        var applied: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let read = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &applied, &size)
        return Selection(identifier: identifier, applied: read == noErr ? applied : nil)
    }

    /// 캡처를 연다. 이미 열려 있거나 여는 중이면 그대로 둔다. 호출한 스레드는 기다리지 않는다.
    func open() {
        lock.lock()
        let fresh = !wanted
        wanted = true
        if fresh {
            bufferRetries = 0
            startAttempts = 0
        }
        lock.unlock()
        scheduleLoop()
    }

    /// 캡처를 닫는다. 닫는 데 시간이 걸려도 호출한 스레드(메인)는 기다리지 않는다.
    func stop() {
        lock.lock()
        wanted = false
        lock.unlock()
        discardSession()
    }

    /// 지금 열려 있는 캡처를 버리고 새로 만든다. 녹음 중에 들어온 소리는 발화에 그대로 남는다.
    func rebuild(reason: String) {
        Log.info("재구성 사유: \(reason)")
        discardSession()
        scheduleLoop()
    }

    /// 지금까지 몇 개의 캡처를 열었고 버퍼가 몇 개 왔는지.
    var statistics: (opens: Int, buffers: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (openCount, bufferCount)
    }

    /// 검사용: 장치 변화 알림을 흉내 낸다. 실제 장치는 건드리지 않는다.
    func simulate(_ kind: Change.Kind) {
        let texts: [Change.Kind: String] = [
            .engine: "캡처 세션 오류(시뮬레이션)",
            .deviceList: "장치 목록 변경(시뮬레이션)",
            .defaultInput: "기본 입력 변경(시뮬레이션)",
            .sampleRate: "샘플레이트 변경(시뮬레이션)",
            .alive: "장치 응답 없음(시뮬레이션)",
        ]
        lock.lock()
        let source = session
        lock.unlock()
        guard let source else { return }
        handleChange(from: source, Change(kind: kind, text: texts[kind] ?? ""))
    }

    // 코디네이터 큐. 열어 달라는 요청이 있는 동안 새 캡처를 세운다. 여기서 기다리는 동안 메인 스레드는 멈추지 않는다.
    private func coordinate() {
        while true {
            lock.lock()
            let shouldOpen = wanted && session == nil
            let attempt = startAttempts + 1
            lock.unlock()
            guard shouldOpen else {
                finishCoordinating()
                return
            }
            lock.lock()
            startAttempts = attempt
            lock.unlock()
            guard let built = startSession(attempt: attempt) else {
                if attempt >= Self.maxStartAttempts {
                    lock.lock()
                    wanted = false
                    lock.unlock()
                    finishCoordinating()
                    Log.error("캡처 시작 \(attempt)회 실패")
                    onEvent?("마이크를 열지 못했습니다 (\(attempt)회 시도)")
                    return
                }
                // 장치가 바뀌는 중일 수 있으니 조금씩 더 기다렸다가 다시 시도한다(0.25 → 0.5 → 1 → 2 → 2 초).
                Thread.sleep(forTimeInterval: min(0.25 * pow(2, Double(attempt - 1)), 2.0))
                continue
            }
            lock.lock()
            let keep = wanted
            if keep {
                session = built
                chosen = built.input
                lastOpen = built.openSeconds
                openCount += 1
            }
            lock.unlock()
            guard keep else {
                built.close()
                finishCoordinating()
                return
            }
            built.startWatching { [weak self, weak built] change in
                guard let built else { return }
                self?.handleChange(from: built, change)
            }
            Log.info(String(format: "마이크 열림 %.0f ms: %@, %d Hz (캡처 #%d)", lastOpen * 1000, built.input.text, Int(built.sampleRate), built.index))
            finishCoordinating()
            watchFirstBuffer(built)
            return
        }
    }

    private func finishCoordinating() {
        lock.lock()
        coordinating = false
        lock.unlock()
        // 끝내기 직전에 새 요청이 들어왔으면 다시 돈다.
        scheduleLoop()
    }

    // 코디네이터가 쓰고 있지 않고 열어야 할 것이 있으면 하나 띄운다.
    private func scheduleLoop() {
        lock.lock()
        let idle = !coordinating
        let needed = wanted && session == nil
        if idle, needed {
            coordinating = true
        }
        lock.unlock()
        guard idle, needed else { return }
        coordinator.async { [self] in
            coordinate()
        }
    }

    /// 별도 스레드에서 새 캡처를 시작하고 최대 startTimeout 까지 기다린다. 메인 스레드도, 시간이 지난 뒤의 코디네이터도 멈춰 있지 않다.
    private func startSession(attempt: Int) -> Session? {
        lock.lock()
        let myGeneration = generation
        let tooMany = attemptsInFlight >= Self.maxStartAttempts
        if !tooMany {
            attemptsInFlight += 1
        }
        lock.unlock()
        guard !tooMany else {
            Log.error("앞선 캡처 시작이 아직 멈춰 있어 새로 시작하지 않는다")
            return nil
        }
        let box = Attempt()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var result: Outcome
            do {
                result = .success(try makeSession(index: attempt))
            } catch {
                result = .failure(error.localizedDescription)
            }
            lock.lock()
            attemptsInFlight -= 1
            let stale = myGeneration != generation
            lock.unlock()
            // 시작하는 동안 멈추거나 재구성해야 해서 결과가 무의미해지면 바로 닫는다.
            if stale, case .success(let built) = result {
                built.close()
                result = .failure("시작하는 동안 장치가 바뀌어 결과를 버렸다")
            }
            if !box.complete(result), case .success(let built) = result {
                built.close()
            }
        }
        guard let result = box.take(timeout: Self.startTimeout) else {
            Log.error("캡처 시작 시간 초과(\(Int(Self.startTimeout))초) · 시도 \(attempt)/\(Self.maxStartAttempts)")
            return nil
        }
        switch result {
        case .success(let built):
            return built
        case .failure(let message):
            Log.error("캡처 시작 실패(시도 \(attempt)/\(Self.maxStartAttempts)): \(message)")
            return nil
        }
    }

    // 별도 스레드에서만. 쓸 장치를 UID 로 다시 찾아 새 캡처를 만들고 시작한다.
    private func makeSession(index: Int) throws -> Session {
        let began = Date()
        guard let device = Self.preferredInputDevice() else { throw Failure.noInputDevice }
        let picked = Self.describe(device)
        // 감시용 CoreAudio ID. 매번 UID 로 새로 얻는다.
        let deviceID = AudioDevices.inputIdentifier(forUID: device.uniqueID)
        let session = Session(input: picked, device: device, deviceID: deviceID, index: index, owner: self)
        try session.start()
        session.openSeconds = Date().timeIntervalSince(began)
        Log.info("입력 장치: \(device.localizedName) · UID \(device.uniqueID) · AudioDeviceID \(deviceID.map(String.init) ?? "없음")")
        return session
    }

    // 캡처 스레드.
    private func deliver(_ sampleBuffer: CMSampleBuffer, from source: Session) {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { return }
        let asbd = asbdPointer.pointee
        let frames = Int(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, asbd.mChannelsPerFrame > 0 else { return }
        lock.lock()
        guard session === source else {
            lock.unlock()
            return
        }
        // 검사용: 번호가 낮은 캡처는 버퍼가 아예 안 오는 것처럼 한다(세지도 않는다).
        guard source.index >= simulatedSilenceBelow else {
            lock.unlock()
            return
        }
        source.buffers += 1
        bufferCount += 1
        // 버퍼의 포맷이 바뀌면(96k/48k/24k, 채널 수) 변환기를 그 포맷에 맞춰 새로 만든다.
        if let format = Self.floatFormat(rate: asbd.mSampleRate, channels: asbd.mChannelsPerFrame), format != converterFormat {
            converterFormat = format
            converter = Mono16kConverter(source: format)
            source.sampleRate = asbd.mSampleRate
            Log.info(String(format: "오디오 포맷(버퍼): %d Hz %d ch · %d비트 %@", Int(asbd.mSampleRate), asbd.mChannelsPerFrame, asbd.mBitsPerChannel, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 ? "float" : "int"))
        }
        let format = converterFormat
        let converter = self.converter
        lock.unlock()
        guard let format, let converter,
              let buffer = Self.pcmBuffer(sampleBuffer, asbd: asbd, frames: frames, format: format), let channels = buffer.floatChannelData else { return }
        // 변환 전 채널별 RMS. 어느 채널이 무음인지 가리는 데 쓴다.
        var raw: [Float] = []
        for channel in 0 ..< Int(format.channelCount) {
            raw.append(Rejection.rms(channels[channel], count: frames))
        }
        let chunk = converter.convert(buffer)
        onChunk?(chunk, chunk.isEmpty ? 0 : Rejection.rms(chunk), raw)
    }

    private static func floatFormat(rate: Double, channels: UInt32) -> AVAudioFormat? {
        guard rate > 0, channels > 0 else { return nil }
        return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: false)
    }

    /// 캡처 버퍼(묶음·분리, int·float)를 float32 분리형 버퍼로 옮긴다.
    private static func pcmBuffer(_ sampleBuffer: CMSampleBuffer, asbd: AudioStreamBasicDescription, frames: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let channels = Int(asbd.mChannelsPerFrame)
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let sampleBytes: Int
        switch (isFloat, asbd.mBitsPerChannel) {
        case (true, 32): sampleBytes = 4
        case (true, 64): sampleBytes = 8
        case (false, 8): sampleBytes = 1
        case (false, 16): sampleBytes = 2
        case (false, 32): sampleBytes = 4
        default:
            Log.error("지원하지 않는 입력 포맷: \(asbd.mBitsPerChannel)비트 float \(isFloat)")
            return nil
        }
        let alignment = kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment
        var listSize = 0
        var block: CMBlockBuffer?
        let needed = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: &listSize, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: alignment, blockBufferOut: &block
        )
        guard needed == noErr, listSize > 0 else { return nil }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: 16)
        defer { memory.deallocate() }
        let list = memory.assumingMemoryBound(to: AudioBufferList.self)
        let filled = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: listSize,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: alignment, blockBufferOut: &block
        )
        guard filled == noErr,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let output = buffer.floatChannelData else { return nil }
        let audioBuffers = UnsafeMutableAudioBufferListPointer(list)
        let separated = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        func read(_ pointer: UnsafeRawPointer) -> Float {
            switch (sampleBytes, isFloat) {
            case (4, true): pointer.loadUnaligned(as: Float32.self)
            case (8, true): Float(pointer.loadUnaligned(as: Double.self))
            case (2, false): Float(pointer.loadUnaligned(as: Int16.self)) / 32768
            case (4, false): Float(pointer.loadUnaligned(as: Int32.self)) / 2147483648
            default: (Float(pointer.loadUnaligned(as: UInt8.self)) - 128) / 128
            }
        }
        for channel in 0 ..< channels {
            guard channel < Int(format.channelCount) else { break }
            let origin: UnsafeRawPointer
            let stride: Int
            if separated {
                guard channel < audioBuffers.count, let data = audioBuffers[channel].mData else { continue }
                origin = UnsafeRawPointer(data)
                stride = sampleBytes
            } else {
                guard audioBuffers.count > 0, let data = audioBuffers[0].mData else { continue }
                origin = UnsafeRawPointer(data) + channel * sampleBytes
                stride = sampleBytes * channels
            }
            let destination = output[channel]
            for frame in 0 ..< frames {
                destination[frame] = read(origin + frame * stride)
            }
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        return buffer
    }

    // 연 뒤 일정 시간 안에 버퍼가 하나도 안 오면 그 캡처는 못 쓴 것으로 보고 새로 만든다. 재시도마다 0.3초씩 더 기다린다.
    private func watchFirstBuffer(_ source: Session) {
        lock.lock()
        let attempt = bufferRetries
        lock.unlock()
        let timeout = Self.firstBufferTimeout + 0.3 * Double(attempt)
        timers.asyncAfter(deadline: .now() + timeout) { [self] in
            lock.lock()
            let current = session === source
            let count = source.buffers
            lock.unlock()
            guard current else { return }
            if count > 0 {
                if attempt > 0 {
                    Log.info("마이크 복구됨: 재시도 \(attempt)회 뒤 버퍼 도착")
                    lock.lock()
                    bufferRetries = 0
                    lock.unlock()
                }
                return
            }
            guard attempt < Self.maxBufferRetries else {
                Log.error("재시도 \(attempt)/\(Self.maxBufferRetries) 모두 실패: 마이크에서 버퍼가 오지 않는다")
                discardSession()
                lock.lock()
                wanted = false
                lock.unlock()
                onEvent?(Self.micUnresponsiveText)
                return
            }
            lock.lock()
            bufferRetries = attempt + 1
            lock.unlock()
            rebuild(reason: "연 뒤 \(Int(timeout * 1000))ms 안에 버퍼 0 · 재시도 \(attempt + 1)/\(Self.maxBufferRetries)")
        }
    }

    // 장치 변화 알림. 코디네이터 큐에서 한 번에 하나씩 처리한다.
    private func handleChange(from source: Session, _ change: Change) {
        coordinator.async { [self] in
            lock.lock()
            let current = session === source
            lock.unlock()
            guard current else { return }
            let settled = Date().timeIntervalSince(source.installedAt) >= Self.settleSeconds
            switch change.kind {
            case .engine, .deviceList, .defaultInput:
                // 방금 열 때 저절로 오는 알림은 건너뛴다.
                guard settled else { return }
            case .sampleRate, .alive:
                break
            }
            if change.kind == .deviceList || change.kind == .defaultInput {
                // 쓸 장치가 그대로고 살아 있으면 다시 만들지 않는다.
                let alive = source.deviceID.map { AudioDevices.isAlive($0) } ?? source.isRunning
                let same = AudioDevices.inputIdentifier(forUID: source.input.uid) == source.deviceID
                let preferred = Self.preferredInput()
                if alive, same, preferred?.uid == source.input.uid {
                    Log.info("\(change.text) · 쓸 장치(\(source.input.text))이(가) 그대로라 캡처를 유지한다")
                    return
                }
                if let preferred, preferred.uid != source.input.uid {
                    rebuild(reason: "쓸 장치 변경 \(source.input.text) → \(preferred.text)")
                    return
                }
            }
            rebuild(reason: change.text)
        }
    }

    // 지금 열려 있는 캡처를 치운다. 진행 중인 시작이 있으면 그것도 무의미해진다. 닫기는 다른 스레드에서 한다.
    private func discardSession() {
        lock.lock()
        generation += 1
        let old = session
        session = nil
        lock.unlock()
        if let old {
            DispatchQueue.global(qos: .userInitiated).async {
                old.close()
            }
        }
    }
}
