import AppKit
import ApplicationServices
import AVFoundation
import ServiceManagement

/// 개발용 명령행 모드. 앱을 띄우지 않고 끝난다.
enum CLI {
    private static let usage = """
    사용법: 말글 <모드> [옵션]
      --wav-sim <wav>... [--model <path>] [--no-replace]   Cmd+V 없이 wav를 받아쓰고 지연을 잰다
      --status                                                    권한·장치·모델 상태를 출력한다
      --device-check [--apply]                                     마이크를 열지 않고 장치 목록과 UID → AudioDeviceID 변환을 본다(--apply 면 엔진 없이 입력 노드에 지정해 다시 읽는다)
      --open-latency                                               단축키를 누를 때와 같은 경로로 마이크를 열고 첫 버퍼까지의 시간을 25회 잰다
      --record-check                                               같은 경로로 약 3초 받아 변환 전 채널별 RMS 와 변환 후 RMS 를 출력한다(저장 안 함)
      --recover-sim                                                USB 뽑기처럼 버퍼 0 → 재구성 → 재시도를 흉내 낸다(장치는 건드리지 않음)
      --rate-check                                                 C300 샘플레이트를 48000→96000→48000 로 바꾸며 재구성을 본다(끝에 원복)
      --set-rate <Hz>                                              C300 샘플레이트를 직접 바꾼다(원복용)
      --sleep-sim [--model <path>] [--cycles <N>] [--switch <path>]   실제 잠금 없이 잠금·해제와 같은 함수로 모델을 내렸다 올리며 메모리를 잰다(--cycles 면 올림·내림을 N번 더 반복하고, --switch 면 끝에 그 모델로 바꿨다가 원래 모델로 돌아온다)
      --convert-check                                             마이크를 열지 않고 48kHz·44.1kHz 입력이 16kHz mono 로 바뀌는지 본다
      --replace-selftest                                          치환표 백업·상한·되돌리기를 임시 폴더로 검사한다(실제 폴더는 건드리지 않음)
      --caret-check [--app <번들 ID>] [--show-hud]                캐럿 위치를 출력한다(--app 면 그 앱을 앞으로 가져오지 않고 찾고, --show-hud 면 HUD 도 1.5초 보인다)
      --clipboard-check                                          클립보드 모든 타입 백업·복원을 확인한다(Cmd+V 없음)
      --paste-check                                              창을 하나 띄우고 실제 Cmd+V 로 붙는지 확인한다
      (앱을 --timing 으로 시작: 단축키 → 첫 버퍼 시간을 로그에 남긴다)
    """

    /// 명령행 인자가 테스트 모드면 돌리고 true 를 돌려준다(앱은 시작하지 않는다).
    @MainActor
    static func runIfNeeded() -> Bool {
        let arguments = Array(CommandLine.arguments.dropFirst())
        // 앱을 --timing 으로 시작하면 단축키 → 첫 버퍼 시간을 로그에 남긴다. 이 인자만 있으면 명령행 모드가 아니다.
        Log.timingEnabled = arguments.contains("--timing")
        guard let mode = arguments.first, mode.hasPrefix("--"), mode != "--timing" else { return false }
        // 테스트 모드는 앱 로그에 남기지 않고 독 아이콘도 보이지 않는다.
        Log.fileLogging = false
        NSApp?.setActivationPolicy(.accessory)
        switch mode {
        case "--wav-sim":
            wavSim(arguments)
        case "--status":
            status()
        case "--device-check":
            deviceCheck(arguments)
        case "--open-latency":
            openLatency()
        case "--record-check":
            recordCheck()
        case "--recover-sim":
            recoverSim()
        case "--rate-check":
            rateCheck()
        case "--set-rate":
            setRate(arguments)
        case "--sleep-sim":
            sleepSim(arguments)
        case "--convert-check":
            convertCheck()
        case "--replace-selftest":
            replaceSelftest()
        case "--caret-check":
            caretCheck(arguments)
        case "--clipboard-check":
            clipboardCheck()
        case "--paste-check":
            pasteCheck()
        default:
            print(usage)
            exit(2)
        }
        return true
    }

    // MARK: --wav-sim

    /// Python whisper-cpp 판의 결과. 파일명을 키로 한다.
    private static let baseline: [String: (text: String, seconds: Double)] = [
        "mixed_ko_en.wav": ("오늘 PR 리뷰하고 main 브랜치에 merge.", 0.63),
        "code_async.wav": ("이 function async로 바꾸고 test 돌려줘.", 0.62),
        "code_github_push.wav": ("GitHub에 push하기 전에 lint 확인해.", 0.62),
    ]

    @MainActor
    private static func wavSim(_ arguments: [String]) {
        var paths: [String] = []
        var modelPath = AppModel.shared.modelPath
        var useReplace = true
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--model":
                index += 1
                if index < arguments.count {
                    modelPath = arguments[index]
                }
            case "--no-replace":
                useReplace = false
            default:
                paths.append(arguments[index])
            }
            index += 1
        }
        guard !paths.isEmpty else {
            print(usage)
            exit(2)
        }
        let replacer: Replacer?
        if useReplace, let table = Paths.replaceTable() {
            do {
                replacer = try Replacer(path: table.path)
            } catch {
                print("replace.tsv 읽기 실패: \(error.localizedDescription)")
                exit(1)
            }
        } else {
            replacer = nil
        }
        let engine = WhisperEngine()
        func finish(_ code: Int32) -> Never {
            engine.unload()
            exit(code)
        }
        let loadStarted = Date()
        do {
            try engine.load(path: modelPath)
        } catch {
            print(error.localizedDescription)
            finish(1)
        }
        let realModel = URL(fileURLWithPath: modelPath).resolvingSymlinksInPath().path
        print("[whisper] 모델 로드 \(formatted(Date().timeIntervalSince(loadStarted)))초(첫 디코드 예열 \(formatted(engine.warmupSeconds))초 포함), \(modelPath)\(realModel == modelPath ? "" : " (링크 → \(realModel))"), whisper.cpp \(WhisperEngine.version), 스레드 \(WhisperEngine.threadCount)")
        if let replacer {
            print("[replace] \(replacer.rules.count)개 규칙, \(Paths.replaceTable()?.path ?? "-")")
        } else if useReplace {
            print("[replace] 치환 파일 없음: 치환 없이 받아쓴다")
        }
        var rows: [(String, String, String, String, String, String, String)] = []
        for path in paths {
            let samples: [Float]
            do {
                samples = try loadMono16k(absoluteURL(path))
            } catch {
                let failure = error as NSError
                print("wav 읽기 실패 \(path): \(failure.domain) \(failure.code) \(failure.localizedDescription) \(failure.userInfo)")
                finish(1)
            }
            let seconds = Rejection.seconds(samples)
            let rms = Rejection.rms(samples)
            if let reason = Rejection.preReason(seconds: seconds, rms: rms) {
                print("[버림] \(reason) (녹음 \(formatted(seconds))초, RMS \(String(format: "%.4f", rms)))")
                rows.append((path, formatted(seconds), "-", "-", "-", "-", "-"))
                continue
            }
            let started = Date()
            guard let raw = try? engine.transcribe(samples) else {
                print("받아쓰기 실패: \(path)")
                finish(1)
            }
            let elapsed = Date().timeIntervalSince(started)
            let replaced = replacer?.apply(raw) ?? raw
            let name = URL(fileURLWithPath: path).lastPathComponent
            let expected = baseline[name]
            var match = "-"
            if let expected {
                match = replaced == expected.text ? "일치" : "다름"
            }
            rows.append((name, formatted(seconds), formatted(elapsed), raw, replaced, expected.map { formatted($0.seconds) } ?? "-", match))
        }
        print("| wav | 오디오(초) | 디코드(초) | 원문 | replace 후 | Python 기준 디코드(초) | 텍스트 대조 |")
        print("|---|---|---|---|---|---|---|")
        for row in rows {
            print("| " + [row.0, row.1, row.2, row.3, row.4, row.5, row.6].joined(separator: " | ") + " |")
        }
        finish(0)
    }

    /// 상대 경로는 현재 작업 폴더 기준의 절대 파일 URL 로 바꾼다.
    private static func absoluteURL(_ path: String) -> URL {
        URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
            .standardizedFileURL
    }

    @MainActor
    private static func loadMono16k(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let converter = Mono16kConverter(source: file.processingFormat) else {
            throw AudioCapture.Failure.unsupportedFormat
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else {
            throw AudioCapture.Failure.unsupportedFormat
        }
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) * Mono16kConverter.format.sampleRate / file.processingFormat.sampleRate) + 4096)
        // 파일 끝을 넘어 읽지 않는다.
        while file.framePosition < file.length {
            let wanted = AVAudioFrameCount(min(Int64(8192), file.length - file.framePosition))
            try file.read(into: buffer, frameCount: wanted)
            guard buffer.frameLength > 0 else { break }
            samples += converter.convert(buffer)
        }
        samples += converter.flush()
        return samples
    }

    private static func formatted(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    /// --option 값. 없으면 nil.
    private static func optionValue(_ option: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: option), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    // MARK: --status

    @MainActor
    private static func status() {
        print("말글 · 번들 ID \(Bundle.main.bundleIdentifier ?? "(번들 밖 실행)") · 실행 파일 \(Bundle.main.bundlePath)")
        print("whisper.cpp \(WhisperEngine.version)")
        print("권한: \(Permissions.summary())")
        print("이벤트: 다른 앱으로 보내기 \(Permissions.canPostEvents ? "허용됨" : "없음") · 활성 CGEventTap 생성 \(activeTapCreatable() ? "됨" : "실패")")
        let preferred = AudioCapture.preferredInput()
        print("입력 장치(* 은 지금 쓰게 될 장치, C300 이 있으면 그것, 없으면 기본 입력):")
        for device in AudioCapture.inputDevices() {
            let identifier = AudioDevices.inputIdentifier(forUID: device.uniqueID).map(String.init) ?? "변환 실패"
            print("  \(device.uniqueID == preferred?.uid ? "*" : " ") \(device.localizedName) · UID \(device.uniqueID) → AudioDeviceID \(identifier)")
        }
        if let preferred {
            print("지금 쓰게 될 입력: \(preferred.text) · AudioDeviceID \(preferred.identifier.map(String.init) ?? "변환 실패")")
        }
        let modelPath = AppModel.shared.modelPath
        let realModel = URL(fileURLWithPath: modelPath).resolvingSymlinksInPath().path
        print("모델 폴더: \(Paths.modelFolder.path)")
        print("레거시 폴백: \(Paths.legacyModels.path)")
        print("모델 목록: \(Paths.modelFiles().map(\.lastPathComponent).joined(separator: ", "))")
        print("현재 모델: \(modelPath)\(realModel == modelPath ? "" : " (링크 → \(realModel))")")
        print("현재 단축키 설정: \(AppModel.shared.hotkey.rawValue)")
        print("replace.tsv: \(Paths.replaceTable()?.path ?? "없음(치환 없이 동작)")")
        print("로그인 항목: \(loginItemText())")
        exit(0)
    }

    /// 활성 탭이 지금 권한으로 만들어지는지 만들어 보고 바로 지운다.
    private static func activeTapCreatable() -> Bool {
        let monitor = HotkeyMonitor(keyCode: Hotkey.f2.keyCode)
        let created = monitor.start { _ in }
        monitor.stop()
        return created
    }

    // MARK: --sleep-sim

    /// 실제로 화면을 잠그거나 잠자게 하지 않는다. 잠금/willSleep 과 해제/didWake 가 쓰는 것과 같은 함수로
    /// 모델을 내렸다 올리면서 이 프로세스의 메모리를 잰다. GUI 앱과는 별도 프로세스로 돈다.
    @MainActor
    private static func sleepSim(_ arguments: [String]) {
        let controller = AppController.shared
        let modelPath = optionValue("--model", in: arguments) ?? AppModel.shared.modelPath
        let cycles = Int(optionValue("--cycles", in: arguments) ?? "0") ?? 0
        let switchTo = optionValue("--switch", in: arguments)
        var rows: [(String, String, String, String, String)] = []
        var failure = ""

        func measure(_ stage: String) -> Bool {
            guard settle() else {
                failure = "\(stage): 모델 상태가 \(stateName(controller.modelState)) 에서 멈췄다"
                return false
            }
            let used = memory()
            rows.append((stage, stateName(controller.modelState), megabytes(used.rss), megabytes(used.footprint), AppModel.shared.statusSymbol))
            return true
        }

        func step(_ stage: String, _ signals: () -> Void) -> Bool {
            guard failure.isEmpty else { return false }
            signals()
            return measure(stage)
        }

        // 1. 모델 로드 + 예열
        _ = step("로드 후") {
            controller.setModel(modelPath, reason: "시작")
        }
        // 2. 언로드. 잠금과 시스템 잠자기가 거의 동시에 오듯 신호를 두 번 보낸다.
        _ = step("언로드 직후") {
            controller.unloadForLockOrSleep(reason: "잠금 시뮬레이션")
            controller.unloadForLockOrSleep(reason: "잠금 시뮬레이션(중복)")
        }
        if failure.isEmpty {
            // 반환된 메모리가 숫자에 잡히기를 기다린다.
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            _ = measure("언로드 후(1초 뒤)")
        }
        // 3. 리로드 + 예열. 해제와 깨어남이 거의 동시에 오듯 신호를 두 번 보낸다.
        _ = step("리로드 후") {
            controller.reloadForUnlockOrWake(reason: "잠금 해제 시뮬레이션")
            controller.reloadForUnlockOrWake(reason: "잠금 해제 시뮬레이션(중복)")
        }
        // 4. 내리는 중에 깨어남이 오면: 내린 뒤 올라야 한다.
        _ = step("내리는 중 올림 신호") {
            controller.unloadForLockOrSleep(reason: "시뮬레이션: 시스템 잠자기")
            controller.reloadForUnlockOrWake(reason: "시뮬레이션: 시스템 깨어남")
        }
        // 5. 올리는 중에 잠금이 오면: 올림이 끝난 뒤 바로 내려야 한다.
        _ = step("5단계 준비(내림)") {
            controller.unloadForLockOrSleep(reason: "시뮬레이션: 내리고 시작")
        }
        _ = step("올리는 중 내림 신호") {
            controller.setModel(modelPath, reason: "시뮬레이션: 올림")
            controller.unloadForLockOrSleep(reason: "시뮬레이션: 올리는 중 잠금")
        }
        // 6. 올림·내림을 더 반복한다. 잠금 해제 때마다 이 경로를 거치므로 반복할수록 메모리가 자라면 누수다.
        if failure.isEmpty, cycles > 0 {
            for cycle in 1 ... cycles {
                _ = step("반복 \(cycle) 올림") {
                    controller.setModel(modelPath, reason: "시뮬레이션: 반복")
                }
                _ = step("반복 \(cycle) 내림") {
                    controller.unloadForLockOrSleep(reason: "시뮬레이션: 반복")
                }
                // 내린 뒤 1초 남짓은 GPU 쪽 메모리(약 70MB)가 아직 풀리지 않아 값이 두 가지로 나온다. 풀린 뒤 잰다.
                RunLoop.main.run(until: Date().addingTimeInterval(2.0))
                _ = measure("반복 \(cycle) 내림 2초 뒤")
            }
        }
        // 7. 메뉴에서 모델을 바꾸는 경로. 올라 있는 상태에서 다른 모델로 바꿨다가 원래 모델로 돌아온다. 바꾼 모델 하나만 올라 있어야 한다.
        if failure.isEmpty, let switchTo {
            _ = step("다른 모델로 바꿈") {
                controller.setModel(switchTo, reason: "시뮬레이션: 모델 바꿈")
            }
            _ = step("원래 모델로 돌아옴") {
                controller.setModel(modelPath, reason: "시뮬레이션: 모델 되돌림")
            }
        }

        print("모델 \(URL(fileURLWithPath: modelPath).lastPathComponent) · 메모리 단위 MB(RSS=resident_size, footprint=phys_footprint)")
        print("| 단계 | 모델 상태 | RSS(MB) | footprint(MB) | 메뉴바 아이콘 |")
        print("|---|---|---|---|---|")
        for row in rows {
            print("| \(row.0) | \(row.1) | \(row.2) | \(row.3) | \(row.4) |")
        }
        // 모델을 바꾸는 것은 내림 없이 올림만 한다.
        let extraLoads = cycles + (switchTo == nil ? 0 : 2)
        let expectedUnloads = 4 + cycles
        print("멱등: 올림 신호 \(5 + extraLoads)회 → 올림 실행 \(controller.loadStarts)회(기대 \(4 + extraLoads)) · 내림 신호 \(5 + cycles)회 → 내림 실행 \(controller.unloadStarts)회(기대 \(expectedUnloads))")
        if !failure.isEmpty {
            print(failure)
        }
        let passed = failure.isEmpty && controller.loadStarts == 4 + extraLoads && controller.unloadStarts == expectedUnloads
        controller.stop()
        exit(passed ? 0 : 1)
    }

    private static func stateName(_ state: AppController.ModelState) -> String {
        switch state {
        case .unloaded: "unloaded"
        case .loading: "loading"
        case .loaded: "loaded"
        case .unloading: "unloading"
        }
    }

    /// 모델 상태가 loaded 나 unloaded 로 가라앉을 때까지 메인 런루프를 돌린다(명령행 모드 전용).
    @MainActor
    private static func settle(_ timeout: TimeInterval = 180) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !AppController.shared.isModelSettled, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return AppController.shared.isModelSettled
    }

    /// task_info 로 재는 이 프로세스의 상주 메모리. RSS 는 resident_size, footprint 는 phys_footprint 다.
    private static func memory() -> (rss: Double, footprint: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.resident_size) / 1_048_576, Double(info.phys_footprint) / 1_048_576)
    }

    private static func megabytes(_ value: Double) -> String {
        String(format: "%.0f", value)
    }

    // MARK: --device-check

    /// 마이크를 열지 않는다(엔진을 시작하지 않는다). 장치 목록과 UID → AudioDeviceID 변환을 확인하고,
    /// --apply 면 이미 마이크 권한이 있을 때만 입력 노드에 실제로 지정해 다시 읽는다. 시스템 기본 입력은 바꾸지 않는다.
    @MainActor
    private static func deviceCheck(_ arguments: [String]) {
        func converted(_ camera: AVCaptureDevice) -> String {
            AudioDevices.inputIdentifier(forUID: camera.uniqueID).map(String.init) ?? "변환 실패"
        }

        let cameras = AudioCapture.inputDevices()
        let devices = AudioDevices.all()
        print("AVCapture 입력 장치(\(cameras.count)):")
        for camera in cameras {
            print("  - \(camera.localizedName) · UID \(camera.uniqueID) → AudioDeviceID \(converted(camera))")
        }
        print("CoreAudio 장치(\(devices.count)):")
        for device in devices {
            print("  - AudioDeviceID \(device.identifier) · \(device.name) · \(device.hasInput ? "입력 있음" : "입력 없음") · UID \(device.uid)")
        }
        let c300 = cameras.first { AudioCapture.isC300($0) }
        print("C300: \(c300.map { "있음 · UID \($0.uniqueID)" } ?? "없음")")
        if let wanted = AudioCapture.preferredInput() {
            print("지금 쓰게 될 입력: \(wanted.text) · UID \(wanted.uid) → AudioDeviceID \(wanted.identifier.map(String.init) ?? "변환 실패")")
        }
        let streamCam = cameras.first { $0.localizedName.contains("StreamCam") }
        if c300 == nil, let streamCam {
            print("StreamCam 변환(C300 이 없을 때): UID \(streamCam.uniqueID) → AudioDeviceID \(converted(streamCam))")
        }
        guard arguments.contains("--apply") else { exit(0) }
        guard Permissions.microphone else {
            print("지정 검사는 건너뛴다: 마이크 권한이 없어 대화상자가 뜰 수 있다. 변환·ID 조회만 확인했다")
            exit(0)
        }
        // 엔진은 시작하지 않는다. 우리 입력 노드에 장치를 지정하고 다시 읽기만 한다.
        var targets: [(step: String, device: AVCaptureDevice)] = []
        if let c300, let fallback = AVCaptureDevice.default(for: .audio), fallback.uniqueID != c300.uniqueID {
            targets = [
                ("C300 지정", c300),
                ("C300 빠짐 시뮬레이션 → 기본 입력", fallback),
                ("C300 복귀 시뮬레이션 → 재지정", c300),
            ]
        } else if c300 == nil, let streamCam {
            targets = [("StreamCam 지정(C300 없음)", streamCam)]
        }
        let node = AVAudioEngine().inputNode
        for target in targets {
            do {
                let selection = try AudioCapture.select(target.device, on: node)
                let format = node.inputFormat(forBus: 0)
                let appliedName = selection.applied.map { AudioDevices.device(identifier: $0).name } ?? "-"
                let matched = selection.applied == selection.identifier ? "일치" : "불일치"
                print("\(target.step): \(target.device.localizedName) · UID \(target.device.uniqueID) → AudioDeviceID \(selection.identifier) · 다시 읽음 \(selection.applied.map(String.init) ?? "실패")(\(matched)) · 읽은 장치 \(appliedName) · 입력 노드 포맷 \(Int(format.sampleRate))Hz \(format.channelCount)ch")
            } catch {
                print("\(target.step): 실패 - \(error.localizedDescription)")
            }
        }
        exit(0)
    }

    // MARK: --open-latency

    /// 첫 오디오 청크가 도착한 시각을 오디오 스레드에서 기록한다.
    private final class FirstChunk {
        private let lock = NSLock()
        private var arrival: Date?

        var at: Date? {
            lock.lock()
            defer { lock.unlock() }
            return arrival
        }

        func mark() {
            lock.lock()
            if arrival == nil {
                arrival = Date()
            }
            lock.unlock()
        }
    }

    /// 단축키를 누를 때와 같은 경로(전용 큐에서 엔진 시작)로 마이크를 열고 첫 오디오 버퍼까지 걸리는 시간을 잰다.
    /// C300 을 지정하고 25회 잰다. 재사용 경로가 아니라 식은 뒤 다시 열기이므로 매 회 1초 이상 완전히 닫아 둔다.
    /// 열리지 않으면(권한 없음, CoreAudio 대기) 짧게 기다린 뒤 이 프로세스만 끝낸다. GUI 앱은 건드리지 않는다.
    @MainActor
    private static func openLatency() {
        guard Permissions.microphone else {
            print("측정 못 함: 이 프로세스에 마이크 권한이 없다")
            exit(1)
        }
        guard let wanted = AudioCapture.preferredInput() else {
            print("측정 못 함: 입력 장치가 없다")
            exit(1)
        }
        let rounds = 25
        print("엔진 열기 지연 · 장치 \(wanted.text) · UID \(wanted.uid) · AudioDeviceID \(wanted.identifier.map(String.init) ?? "변환 실패")")
        print("\(rounds)회 · 매 회 1초 이상 닫음 · 단위 ms(열기 요청 → 첫 오디오 버퍼)")
        let capture = AudioCapture()
        var samples: [Double] = []
        for round in 1 ... rounds {
            let box = FirstChunk()
            capture.onChunk = { _, _, _ in box.mark() }
            let requested = Date()
            capture.open()
            // 메인 스레드는 멈추지 않고 런루프만 돈다. 엔진 열기는 오디오 큐에서 한다.
            let deadline = requested.addingTimeInterval(10)
            while box.at == nil, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            guard let arrived = box.at else {
                print("\(round)회: 10초가 지나도 첫 버퍼가 오지 않았다. 엔진 열기가 inputNode/AUHAL 의 CoreAudio 응답을 기다리며 멈춘 것으로 보인다. 측정을 여기서 멈춘다(지금까지 \(samples.count)회).")
                exit(1)
            }
            samples.append(arrived.timeIntervalSince(requested) * 1000)
            print("  \(round)회: 첫 버퍼 \(Int(samples[round - 1])) ms(엔진 시작 \(Int(capture.openSeconds * 1000)) ms)")
            capture.stop()
            let closed = Date().addingTimeInterval(5)
            while capture.isRunning, Date() < closed {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        }
        let sorted = samples.sorted()
        let middle = sorted.count / 2
        let median = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
        print("| 열기 지연(ms) | 값 |")
        print("|---|---|")
        print("| 회차 | \(samples.count) |")
        print("| 중앙값 | \(Int(median)) |")
        print("| 최대 | \(Int(sorted.last ?? 0)) |")
        print("| 최소 | \(Int(sorted.first ?? 0)) |")
        exit(0)
    }

    // MARK: --record-check

    /// 백그라운드에서 온 안내를 모은다.
    private final class Notes {
        private let lock = NSLock()
        private var items: [String] = []

        var all: [String] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }

        func add(_ text: String) {
            lock.lock()
            items.append(text)
            lock.unlock()
        }

        func reset() {
            lock.lock()
            items.removeAll()
            lock.unlock()
        }
    }

    /// 마이크 검사 공통 도구: 캡처와 발화 기록, 안내 모음.
    @MainActor
    private final class MicRig {
        let capture = AudioCapture()
        private let recorder = Recorder()
        let notes = Notes()
        private(set) var failed = false

        init() {
            capture.onChunk = { [recorder] chunk, level, rawLevels in
                recorder.append(chunk, level: level, rawLevels: rawLevels)
            }
            capture.onEvent = { [weak self] message in
                self?.notes.add(message)
            }
        }

        /// 엔진이 최소 minimumOpens 번 열리고, 호출한 뒤 버퍼가 하나라도 더 올 때까지 기다린다.
        func waitBuffers(minimumOpens: Int, timeout: TimeInterval) -> Bool {
            let start = capture.statistics.buffers
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                let stats = capture.statistics
                if stats.opens >= minimumOpens, stats.buffers > start {
                    return true
                }
            }
            return false
        }

        /// 1초 받아 표의 한 줄을 만든다. extra 는 함께 적을 값이다.
        func measure(_ label: String, extra: String) -> (String, String, String, String) {
            let utterance = recorder.begin()
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            _ = recorder.end()
            let rms = Rejection.rms(utterance.take())
            let ok = utterance.chunkCount > 0 && rms > 0
            if !ok {
                markFailed()
            }
            return (label, extra, "\(utterance.chunkCount)개 · RMS \(String(format: "%.5f", rms))", ok ? "정상" : "무음")
        }

        func fail(_ label: String, detail: String) -> (String, String, String, String) {
            markFailed()
            return (label, "-", "-", "실패(\(detail))")
        }

        func markFailed() {
            failed = true
        }
    }

    /// 실제 앱과 같은 경로로 마이크를 열어 첫 버퍼부터 약 3초 받면서, 변환 전 채널별 RMS 와 변환 후 RMS 를 출력한다.
    /// 저장하지 않는다. 열리지 않으면(권한 없음, CoreAudio 대기) 10초 뒤 이 프로세스만 끝낸다.
    @MainActor
    private static func recordCheck() {
        guard Permissions.microphone else {
            print("측정 못 함: 이 프로세스에 마이크 권한이 없다")
            exit(1)
        }
        guard AudioCapture.preferredInputDevice() != nil, let wanted = AudioCapture.preferredInput() else {
            print("측정 못 함: 입력 장치가 없다")
            exit(1)
        }
        let controls = wanted.identifier.map { " · 입력 상태: " + AudioDevices.inputControls(identifier: $0) } ?? ""
        print("장치: \(wanted.text) · UID \(wanted.uid) · AudioDeviceID \(wanted.identifier.map(String.init) ?? "변환 실패")\(controls)")
        let capture = AudioCapture()
        let recorder = Recorder()
        capture.onChunk = { chunk, level, rawLevels in
            recorder.append(chunk, level: level, rawLevels: rawLevels)
        }
        let notes = Notes()
        capture.onEvent = { notes.add($0) }
        let first = FirstChunk()
        let utterance = recorder.begin { _ in first.mark() }
        let requested = Date()
        capture.open()
        // 메인 스레드는 멈추지 않는다. 엔진 열기는 별도 스레드에서 한다.
        let deadline = requested.addingTimeInterval(15)
        while first.at == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        guard let opened = first.at else {
            print("버퍼가 오지 않았다 · 엔진 \(capture.statistics.opens)개 시도 · 알림: \(notes.all)")
            exit(1)
        }
        let nodeRate = Int(capture.sampleRate)
        RunLoop.main.run(until: opened.addingTimeInterval(3.0))
        _ = recorder.end()
        capture.stop()
        let samples = utterance.take()
        print("열기 요청 → 첫 버퍼 \(Int(opened.timeIntervalSince(requested) * 1000)) ms · 엔진 시작 \(Int(capture.openSeconds * 1000)) ms · 노드 \(nodeRate) Hz · 녹음 \(formatted(Rejection.seconds(samples)))초")
        print("[오디오] \(utterance.audioSummary())")
        print("변환 후 전체 RMS: \(String(format: "%.5f", Rejection.rms(samples)))")
        print("알림: \(notes.all)")
        exit(samples.isEmpty ? 1 : 0)
    }

    // MARK: --recover-sim

    /// USB 뽑기처럼 "열렸는데 버퍼가 0" 인 상태를 흉내 낸다. 실제 장치는 건드리지 않는다.
    /// 1) 1·2번 엔진은 버퍼가 안 오게 하고 재구성 → 재시도 → 복구되는지
    /// 2) 열린 채로 엔진 구성 변경 알림을 흉내 내면 재구성되는지
    /// 3) 모든 엔진이 버퍼를 안 줄 때 재시도 끝에 '마이크 응답 없음' 안내가 나오는지
    /// 4) 그 뒤 다시 요청하면 정상으로 돌아오는지
    @MainActor
    private static func recoverSim() {
        guard Permissions.microphone else {
            print("측정 못 함: 이 프로세스에 마이크 권한이 없다")
            exit(1)
        }
        guard let wanted = AudioCapture.preferredInput() else {
            print("측정 못 함: 입력 장치가 없다")
            exit(1)
        }
        print("복구 시뮬레이션 · 장치 \(wanted.text)")
        let rig = MicRig()
        var rows: [(String, String, String, String)] = []
        let capture = rig.capture

        // 1) 1·2번 엔진은 버퍼가 안 오는 것처럼 한다. 재구성과 재시도를 거쳐 3번 엔진에서 소리가 와야 한다.
        capture.simulatedSilenceBelow = 3
        capture.open()
        rows.append(rig.waitBuffers(minimumOpens: 3, timeout: 15)
            ? rig.measure("버퍼 0 → 재구성 → 재시도", extra: "캡처 \(capture.statistics.opens)번째")
            : rig.fail("버퍼 0 → 재구성 → 재시도", detail: "캡처 \(capture.statistics.opens)번째까지 버퍼 없음"))
        // 2) 열린 채로 엔진 구성 변경 알림(USB 다시 꽂기와 비슷)을 흉내 낸다. 엔진이 새로 열리고 소리가 이어져야 한다.
        capture.simulatedSilenceBelow = 0
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let before = capture.statistics.opens
        capture.simulate(.engine)
        rows.append(rig.waitBuffers(minimumOpens: before + 1, timeout: 10)
            ? rig.measure("엔진 구성 변경 알림", extra: "캡처 \(capture.statistics.opens)번째")
            : rig.fail("엔진 구성 변경 알림", detail: "재구성 뒤 버퍼 없음"))
        // 3) 모든 엔진이 버퍼를 안 줄 때: 재시도 끝에 안내가 나와야 한다.
        capture.stop()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        capture.simulatedSilenceBelow = 1000
        rig.notes.reset()
        capture.open()
        let limit = Date().addingTimeInterval(12)
        while !rig.notes.all.contains(where: { $0.contains("마이크 응답 없음") }), Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let warned = rig.notes.all.contains { $0.contains("마이크 응답 없음") }
        if !warned {
            rig.markFailed()
        }
        rows.append(("모든 엔진 버퍼 0", "캡처 \(capture.statistics.opens)번", "-", warned ? "'마이크 응답 없음' 안내 나옴" : "안내 없음"))
        // 4) 그 뒤 다시 요청하면 정상으로 돌아와야 한다.
        capture.simulatedSilenceBelow = 0
        capture.stop()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let again = capture.statistics.opens
        capture.open()
        rows.append(rig.waitBuffers(minimumOpens: again + 1, timeout: 10)
            ? rig.measure("실패 뒤 다시 요청", extra: "캡처 \(capture.statistics.opens)번째")
            : rig.fail("실패 뒤 다시 요청", detail: "버퍼 없음"))
        capture.stop()

        print("| 단계 | 메모 | 1초 받은 것 | 판정 |")
        print("|---|---|---|---|")
        for row in rows {
            print("| \(row.0) | \(row.1) | \(row.2) | \(row.3) |")
        }
        print("안내: \(rig.notes.all)")
        exit(rig.failed ? 1 : 0)
    }

    // MARK: --rate-check

    /// C300 의 샘플레이트를 실제로 원래 값 → 96000 → 원래 값 으로 바꾸면서, 열려 있는 엔진이 재구성되고 소리가 이어지는지 본다.
    /// C300 하나의 샘플레이트만 바꾸고, 어떤 일이 있어도 원래 값으로 돌려 놓는다.
    @MainActor
    private static func rateCheck() {
        guard Permissions.microphone else {
            print("측정 못 함: 이 프로세스에 마이크 권한이 없다")
            exit(1)
        }
        guard let device = AudioCapture.inputDevices().first(where: AudioCapture.isC300),
              let identifier = AudioDevices.inputIdentifier(forUID: device.uniqueID),
              let original = AudioDevices.nominalSampleRate(identifier) else {
            print("C300 이 없거나 샘플레이트를 읽지 못해 시험을 하지 않는다")
            exit(1)
        }
        print("C300 · AudioDeviceID \(identifier) · 원래 샘플레이트 \(Int(original)) Hz")
        let rig = MicRig()
        let capture = rig.capture
        var rows: [(String, String, String, String)] = []

        // 1) 원래 샘플레이트로 연다.
        capture.open()
        rows.append(rig.waitBuffers(minimumOpens: 1, timeout: 15)
            ? rig.measure("원래(\(Int(original)) Hz)", extra: "\(Int(capture.sampleRate)) Hz")
            : rig.fail("원래(\(Int(original)) Hz)", detail: "버퍼 없음"))
        // 2) 열린 채로 다른 값으로, 다시 원래 값으로 바꾼다. 재구성 로그가 찍히고 소리가 이어져야 한다.
        let other = original == 96000 ? 48000.0 : 96000.0
        for target in [other, original] {
            let before = capture.statistics.opens
            let status = AudioDevices.setNominalSampleRate(identifier, target)
            let applied = AudioDevices.waitNominalSampleRate(identifier, target, timeout: 5)
            let rebuilt = rig.waitBuffers(minimumOpens: before + 1, timeout: 10)
            rows.append(rebuilt
                ? rig.measure("\(Int(target)) Hz 로 변경", extra: "\(Int(capture.sampleRate)) Hz")
                : rig.fail("\(Int(target)) Hz 로 변경", detail: "설정 \(status == noErr ? "됨" : "실패 \(status)") · 적용 \(applied ? "됨" : "안 됨") · 재구성 뒤 버퍼 없음"))
        }
        // 3) 닫았다가 다시 열면(다음 녹음) 바뀐 포맷으로 정상이어야 한다.
        capture.stop()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let again = capture.statistics.opens
        capture.open()
        rows.append(rig.waitBuffers(minimumOpens: again + 1, timeout: 10)
            ? rig.measure("다음 녹음(닫았다가 다시 열기)", extra: "\(Int(capture.sampleRate)) Hz")
            : rig.fail("다음 녹음(닫았다가 다시 열기)", detail: "버퍼 없음"))
        capture.stop()

        // 원복. 어떤 경로로 왔든 원래 값으로 돌려 놓고 확인한다.
        let status = AudioDevices.setNominalSampleRate(identifier, original)
        let restored = AudioDevices.waitNominalSampleRate(identifier, original, timeout: 5)
        let finalRate = AudioDevices.nominalSampleRate(identifier) ?? 0
        Log.info("샘플레이트 원복: \(Int(original)) Hz 요청 \(status == noErr ? "성공" : "실패(\(status))") · 확인 \(Int(finalRate)) Hz")
        print("| 단계 | 노드 샘플레이트 | 1초 받은 것 | 판정 |")
        print("|---|---|---|---|")
        for row in rows {
            print("| \(row.0) | \(row.1) | \(row.2) | \(row.3) |")
        }
        print("원복: \(Int(original)) Hz 설정 \(status == noErr ? "요청됨" : "실패(\(status))") · 적용 \(restored ? "됨" : "안 됨") · 최종 확인 \(Int(finalRate)) Hz")
        print("알림: \(rig.notes.all)")
        exit(rig.failed || Int(finalRate) != Int(original) ? 1 : 0)
    }

    /// C300 의 샘플레이트를 직접 바꾼다(시험이 중간에 죽었을 때 원복용). 사용법: --set-rate 48000
    @MainActor
    private static func setRate(_ arguments: [String]) {
        guard let text = optionValue("--set-rate", in: arguments), let rate = Double(text) else {
            print("사용법: --set-rate <Hz>")
            exit(2)
        }
        guard let device = AudioCapture.inputDevices().first(where: AudioCapture.isC300),
              let identifier = AudioDevices.inputIdentifier(forUID: device.uniqueID) else {
            print("C300 이 없다")
            exit(1)
        }
        let before = AudioDevices.nominalSampleRate(identifier) ?? 0
        let status = AudioDevices.setNominalSampleRate(identifier, rate)
        let applied = AudioDevices.waitNominalSampleRate(identifier, rate, timeout: 5)
        print("C300 AudioDeviceID \(identifier) · \(Int(before)) Hz → \(Int(rate)) Hz · 설정 \(status == noErr ? "성공" : "실패(\(status))") · 적용 \(applied ? "됨" : "안 됨") · 확인 \(Int(AudioDevices.nominalSampleRate(identifier) ?? 0)) Hz · 입력 스트림 \(AudioDevices.inputStreamDescription(identifier))")
        exit(applied ? 0 : 1)
    }

    // MARK: --replace-selftest

    /// 치환표 백업·상한·되돌리기를 프로젝트 build 안의 임시 폴더로 검사한다. 실제 치환표 폴더는 건드리지 않는다.
    @MainActor
    private static func replaceSelftest() {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/replace-selftest", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        let store = ReplaceStore(folder: root.appendingPathComponent("replace", isDirectory: true))
        // 초 단위로 맞춘다. 백업 이름은 초까지만 적는다.
        let base = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        var rows: [(String, String, String)] = []
        var failed = false

        func check(_ name: String, _ ok: Bool, detail: String = "") {
            failed = failed || !ok
            rows.append((name, ok ? "통과" : "실패", detail))
        }

        func url(_ name: String?) -> URL? {
            name.map { store.backupFolder.appendingPathComponent($0) }
        }

        func contents(_ name: String?) -> Data? {
            url(name).flatMap { try? Data(contentsOf: $0) }
        }

        func contents(_ backup: ReplaceStore.Backup?) -> Data? {
            backup.flatMap { try? Data(contentsOf: $0.url) }
        }

        let contentA = Data("# 첫 내용\n가\t나\n다\t라\n".utf8)
        let contentB = Data("가\t나\n다\t라\n마\t바\n".utf8)

        // 1) 백업 생성
        let first = store.backup(contentA, now: base)
        check("백업 생성", first.map { $0.hasPrefix("replace-") && $0.hasSuffix(".tsv") } == true && contents(first) == contentA && store.backups(limit: Int.max).count == 1, detail: first ?? "만들지 못했다")
        // 2) 가장 최근 백업과 내용이 같으면 저장하지 않는다
        let skipped = store.backup(contentA, now: base.addingTimeInterval(5))
        check("같은 내용 백업 생략", skipped == nil && store.backups(limit: Int.max).count == 1)
        // 3) 같은 초에 두 개가 생기면 -2 로 구분한다
        let second = store.backup(contentB, now: base)
        check("같은 초 이름 구분", second == first.map { $0.replacingOccurrences(of: ".tsv", with: "-2.tsv") } && store.backups(limit: Int.max).count == 2, detail: second ?? "만들지 못했다")
        // 4) 31개가 되면 가장 오래된 것부터 지워 30개만 남는다
        for index in 0 ..< 29 {
            store.backup(Data("규칙 \(index)\n".utf8) + contentA, now: base.addingTimeInterval(Double(60 * (index + 1))))
        }
        let all = store.backups(limit: Int.max)
        let oldestGone = !FileManager.default.fileExists(atPath: url(first)?.path ?? "/")
        check("상한 30개(31개 → 30개)", all.count == 30 && oldestGone && all.last?.url.lastPathComponent == second, detail: "남은 백업 \(all.count)개")
        // 5) 하루 스냅샷: 그날 백업이 이미 있으면 건너뛰고, 다음 날은 만든다
        let sameDay = store.snapshotIfNeeded(Data("그날 다른 내용".utf8), now: base.addingTimeInterval(3600))
        check("하루 1개 스냅샷(같은 날 생략)", !sameDay && store.backups(limit: Int.max).count == 30)
        let nextDay = base.addingTimeInterval(86400)
        let tomorrow = Data("다음 날 내용".utf8)
        let latest = store.backups(limit: 1).first
        check("다음 날 스냅샷", store.snapshotIfNeeded(tomorrow, now: nextDay) && latest?.date != nextDay && store.backups(limit: 1).first?.date == nextDay, detail: store.backups(limit: 1).first?.title ?? "-")
        // 6) 목록은 최근 것부터
        let ten = store.backups(limit: 10)
        check("목록은 최근 10개", ten.count == 10 && ten.first?.date == nextDay && ten.first?.ruleCount == 0)
        // 7) 되돌리기: 현재 파일을 먼저 백업하고 백업 내용으로 원자적으로 덮어쓴다
        do {
            let current = Data("지금 파일\n".utf8)
            try ReplaceStore.writeAtomically(current, to: store.file)
            // 규칙 2개짜리 백업(시험 4 에서 만든 것) 가운데 최신 것을 고른다.
            guard let target = store.backups(limit: Int.max).first(where: { $0.ruleCount == 2 }), let targetContent = contents(target) else {
                throw CocoaError(.fileNoSuchFile)
            }
            // 시험용 백업들이 미래 시각이므로, 되돌릴 때 만드는 백업은 그보다 뒤의 시각으로 둔다.
            let later = nextDay.addingTimeInterval(3600)
            let restored = try store.restore(target, to: store.file, current: Data(contentsOf: store.file), now: later)
            let after = store.backups(limit: 1).first
            check("되돌리기", restored == targetContent && (try? Data(contentsOf: store.file)) == targetContent, detail: target.title)
            check("되돌릴 때 현재 내용을 먼저 백업", after.flatMap { contents($0) } == current, detail: after?.title ?? "-")
            try store.restore(target, to: store.file, current: Data(contentsOf: store.file), now: later.addingTimeInterval(60))
            check("되돌릴 때 내용이 같으면 백업 생략", store.backups(limit: 1).first?.url == after?.url)
            check("항목 제목(시각 · 규칙 수)", target.title.hasSuffix(" · 규칙 2개") && target.title.count == "00-00 00:00:00 · 규칙 0개".count, detail: target.title)
        } catch {
            check("되돌리기", false, detail: error.localizedDescription)
        }

        print("임시 폴더: \(root.path)")
        print("| 검사 | 결과 | 메모 |")
        print("|---|---|---|")
        for row in rows {
            print("| \(row.0) | \(row.1) | \(row.2) |")
        }
        try? FileManager.default.removeItem(at: root)
        exit(failed ? 1 : 0)
    }

    // MARK: --convert-check

    /// 장치에서 오는 것 같은 넓은 포맷을 1024프레임 청크로 넣었을 때 16kHz mono 로 제대로 바뀌는지 본다. 입력은 440Hz 사인파 1초.
    @MainActor
    private static func convertCheck() {
        var failed = false
        print("| 입력 포맷 | 청크 수 | 16k 샘플 수(기대 약 16000) | 최대 주파수(기대 440Hz) | 진폭(입력 0.5) | 판정 |")
        print("|---|---|---|---|---|---|")
        for (rate, channels, rightOnly) in [(48000.0, 2, false), (48000.0, 2, true), (44100.0, 1, false), (16000.0, 1, false)] {
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: false),
                  let converter = Mono16kConverter(source: format),
                  let second = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate)) else {
                print("| \(Int(rate))Hz \(channels)ch | - | - | - | - | 버퍼 실패 |")
                failed = true
                continue
            }
            second.frameLength = AVAudioFrameCount(rate)
            for channel in 0 ..< channels {
                let samples = second.floatChannelData![channel]
                for index in 0 ..< Int(rate) {
                    // rightOnly 이면 채널 0 은 무음으로 두고, 변환기가 오른쪽 채널을 섞는지 본다.
                    samples[index] = rightOnly && channel == 0 ? 0 : Float(0.5 * sin(2 * Double.pi * 440 * Double(index) / rate))
                }
            }
            var output: [Float] = []
            var offset = 0
            var chunks = 0
            while offset < Int(rate) {
                let count = min(1024, Int(rate) - offset)
                guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                    break
                }
                chunk.frameLength = AVAudioFrameCount(count)
                for channel in 0 ..< channels {
                    chunk.floatChannelData![channel].update(from: second.floatChannelData![channel] + offset, count: count)
                }
                output += converter.convert(chunk)
                offset += count
                chunks += 1
            }
            output += converter.flush()
            let tone = strongestTone(output)
            // 스테레오를 모노로 섞으면 채널마다 절반씩 들어간다. 오른쪽만 소리여도 절반(0.25)이 나와야 한다.
            let amplitudeOK = rightOnly ? (0.2 ... 0.3).contains(tone.amplitude) : channels == 2 ? (0.3 ... 0.6).contains(tone.amplitude) : (0.4 ... 0.6).contains(tone.amplitude)
            let ok = abs(output.count - 16000) <= 200 && abs(tone.hertz - 440) <= 2 && amplitudeOK
            failed = failed || !ok
            print("| \(Int(rate))Hz \(channels)ch\(rightOnly ? "(오른쪽만)" : "") | \(chunks) | \(output.count) | \(Int(tone.hertz)) | \(String(format: "%.3f", tone.amplitude)) | \(ok ? "양호" : "이상") |")
        }
        exit(failed ? 1 : 0)
    }

    /// 400~480Hz 사이에서 가장 센 주파수와 그 진폭. 가장자리 효과를 피하려고 가운데 0.8초만 본다.
    private static func strongestTone(_ samples: [Float]) -> (hertz: Double, amplitude: Float) {
        let start = min(1600, samples.count / 2)
        let end = max(start, samples.count - start)
        let window = Array(samples[start ..< end])
        guard !window.isEmpty else { return (0, 0) }
        var best = (hertz: 0.0, amplitude: 0.0)
        for hertz in 400 ... 480 {
            let coefficient = 2 * cos(2 * Double.pi * Double(hertz) / Rejection.sampleRate)
            var current = 0.0
            var previous = 0.0
            var older = 0.0
            for sample in window {
                current = Double(sample) + coefficient * previous - older
                older = previous
                previous = current
            }
            let power = previous * previous + older * older - coefficient * previous * older
            let amplitude = 2 * power.squareRoot() / Double(window.count)
            if amplitude > best.amplitude {
                best = (Double(hertz), amplitude)
            }
        }
        return (best.hertz, Float(best.amplitude))
    }

    private static func loginItemText() -> String {
        switch SMAppService.mainApp.status {
        case .enabled: "켜짐"
        case .notRegistered: "꺼짐"
        case .requiresApproval: "승인 필요"
        case .notFound: "등록 안 됨"
        @unknown default: "알 수 없음"
        }
    }

    // MARK: --caret-check

    @MainActor
    private static func caretCheck(_ arguments: [String]) {
        let location: CaretLocator.Location?
        if let identifier = optionValue("--app", in: arguments) {
            // 그 앱을 앞으로 가져오지 않고 그 앱 안에서 찾는다.
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first else {
                print("실행 중인 앱이 없다: \(identifier)")
                exit(1)
            }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            let before = CaretLocator.textElementCount(in: root)
            location = CaretLocator.locate(inApp: root, app: app)
            let rightAfter = CaretLocator.textElementCount(in: root)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            print("대상 앱: \(identifier) pid \(app.processIdentifier) · 앞에 있음: \(app.isActive ? "예" : "아니요") · Chromium 계열: \(CaretLocator.isChromium(app) ? "예" : "아니요") · 글자 요소 수: 접근성 켜기 전 \(before) → 켠 직후 \(rightAfter) → 0.5초 뒤 \(CaretLocator.textElementCount(in: root))")
            if let focused = CaretLocator.element(kAXFocusedUIElementAttribute, of: root) {
                let frame = CaretLocator.frame(of: focused)
                let inside = frame.map { $0.contains(location?.rect ?? .zero) } ?? false
                print("포커스 요소: 역할 \(CaretLocator.role(of: focused)) · 프레임 \(frame.map(AppController.describe) ?? "-") · 캐럿이 그 안: \(inside ? "예" : "아니요")")
            } else {
                print("포커스 요소: 없음")
            }
        } else {
            location = CaretLocator.locate()
        }
        guard let location else {
            print("캐럿 위치를 찾지 못했다 (손쉬운 사용 신뢰: \(Permissions.accessibility ? "허용됨" : "없음"))")
            exit(1)
        }
        print("캐럿 위치(AX 좌표, 화면 왼쪽 위 원점): \(AppController.describe(location.rect)) · 찾은 방법: \(location.how)")
        let frontmost = NSWorkspace.shared.frontmostApplication
        print("앞에 있는 앱: \(frontmost?.bundleIdentifier ?? "-") / \(frontmost?.localizedName ?? "-")")
        if arguments.contains("--show-hud") {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let model = AppModel.shared
            let hud = HudPanel(model: model)
            let before = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            model.hudState = .recording
            model.remainingSeconds = 27
            model.hudLevel = 0.12
            hud.show(caret: location)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let frame = hud.frame
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let expectedX = location.rect.maxX + 8
            let expectedY = primaryHeight - location.rect.midY - frame.height / 2
            print("HUD 표시: 보임 \(hud.isVisible) · 키 윈도 \(hud.isKeyWindow) · 프레임(AppKit 좌표) \(AppController.describe(frame)) · 기대 원점 x \(Int(expectedX)) y \(Int(expectedY))(캐럿 오른쪽 8pt, 세로 가운데)")
            model.hudState = .decoding
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            model.hudState = .idle
            hud.hide()
            let after = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            print("포커스 유지: \(before == after ? "예" : "아니요") (\(before ?? "-") → \(after ?? "-")) · HUD 숨김 뒤 보임 \(hud.isVisible)")
        }
        exit(0)
    }

    // MARK: --clipboard-check

    /// 실제 Cmd+V 는 보내지 않고, 클립보드의 모든 타입이 보존되는지만 본다.
    @MainActor
    private static func clipboardCheck() {
        let original = Paster.snapshot()
        let rtf = "{\\rtf1\\ansi\\ansicpg1251\\cocoartf2761\n{\\fonttbl}\\colortbl;\\red255\\green0\\blue0;}\n\\pard\\sa150 테스트}"
        let samples: [(NSPasteboard.PasteboardType, Data)] = [
            (.string, Data("원래 텍스트".utf8)),
            (.rtf, Data(rtf.utf8)),
            (NSPasteboard.PasteboardType("com.bagjongyeon.malgeul.check"), Data([1, 2, 3, 4])),
        ]
        Paster.restore([Dictionary(uniqueKeysWithValues: samples)])
        var copiedText = ""
        Paster.paste("임시 텍스트", pressPaste: {
            copiedText = NSPasteboard.general.string(forType: .string) ?? ""
        })
        let items = NSPasteboard.general.pasteboardItems ?? []
        var ok = copiedText == "임시 텍스트"
        for (type, data) in samples {
            let restored = items.first { $0.data(forType: type) == data } != nil
            ok = ok && restored
            print("복원 \(type.rawValue): \(restored ? "됨" : "안 됨") (\(data.count)바이트)")
        }
        print("붙여넣기 직전 클립보드가 임시 텍스트였나: \(copiedText == "임시 텍스트" ? "예" : "아니요") (\(copiedText))")
        Paster.restore(original)
        print("원래 클립보드로 되돌림: \(Paster.snapshot() == original ? "됨" : "항목 수만 확인")")
        exit(ok ? 0 : 1)
    }

    // MARK: --paste-check

    /// 자기 창에 실제 Cmd+V 로 붙는지 본다. 다른 앱은 건드리지 않는다.
    @MainActor
    private static func pasteCheck() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 200, y: 400, width: 440, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "말글 붙여넣기 확인"
        let field = NSTextField(frame: NSRect(x: 20, y: 40, width: 400, height: 28))
        field.placeholderString = "여기에 붙어야 한다"
        window.contentView?.addSubview(field)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        app.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            DispatchQueue.global().async {
                Paster.paste("붙여넣기 확인 123")
                DispatchQueue.main.async {
                    let text = field.stringValue
                    print("창에 붙은 텍스트: \(text.isEmpty ? "(없음)" : text)")
                    print("붙여넣기 \(text == "붙여넣기 확인 123" ? "성공" : "실패")")
                    exit(text == "붙여넣기 확인 123" ? 0 : 1)
                }
            }
        }
        app.run()
    }
}
