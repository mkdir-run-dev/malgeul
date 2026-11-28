import AppKit
import AVFoundation
import Observation
import UniformTypeIdentifiers

extension Notification.Name {
    /// 로그인 세션이 잠기고 풀릴 때 시스템이 뿌리는 분산 알림.
    static let screenIsLocked = Notification.Name("com.apple.screenIsLocked")
    static let screenIsUnlocked = Notification.Name("com.apple.screenIsUnlocked")
}

/// 앱의 흐름을 잡는다. UI 는 메인 스레드에서만, 받아쓰기와 붙여넣기는 작업 큐에서 한 번에 하나씩 한다.
@MainActor
final class AppController {
    static let shared = AppController()

    /// 모델이 지금 무엇을 하고 있는지. 올림·내림 요청은 이 상태와 비교해 한 번만 실행된다.
    enum ModelState {
        case unloaded
        case loading(String)
        case loaded(String)
        case unloading
    }

    static let standbyText = "대기 중 · 잠금·잠자기로 모델을 내렸습니다. 해제하면 다시 올립니다."
    static let loadingText = "모델을 올리는 중"
    // 녹음이 끝난 뒤 엔진을 이 시간만큼 열어 둔다. 그 사이에 다시 누르면 엔진을 그대로 쓴다.
    static let engineHoldSeconds = 1.0

    private let model = AppModel.shared
    // 받아쓰기 작업 큐와 오디오 탭 스레드에서도 쓰는 객체. 각자 자체 잠금으로 보호한다.
    nonisolated(unsafe) private let engine = WhisperEngine()
    nonisolated(unsafe) private let capture = AudioCapture()
    nonisolated(unsafe) private let recorder = Recorder()
    private let hud: HudPanel
    private let work = DispatchQueue(label: "com.bagjongyeon.malgeul.work")
    private var monitor: HotkeyMonitor?
    // 치환표. 받아쓰기 스레드가 읽는 동안 메인 스레드가 새 표로 바꿔 끼우므로 잠금으로 보호한다.
    private let replacerLock = NSLock()
    nonisolated(unsafe) private var storedReplacer: Replacer?
    // 마지막으로 읽은 치환표 파일의 지문(수정 시각 + 크기 + inode).
    private var replaceSignature: String?
    private var replaceAnnounced = false
    private let replaceStore = ReplaceStore(folder: Paths.replaceFolder)
    // 직전에 읽은 치환표의 원문. 파일이 바뀌면 이 내용(바뀌기 전)을 백업한다.
    private var replaceText: Data?
    // 경고가 시작될 때의 규칙 수. 경고가 풀릴 때까지 이 수와 비교한다.
    private var replaceWarningBase: Int?
    private var backupFolderStamp = ""
    private var noticeTimer: Timer?

    private nonisolated var replacer: Replacer? {
        get {
            replacerLock.lock()
            defer { replacerLock.unlock() }
            return storedReplacer
        }
        set {
            replacerLock.lock()
            storedReplacer = newValue
            replacerLock.unlock()
        }
    }
    private var active: Utterance?
    // 받아쓰기나 붙여넣기가 진행 중인 발화. 잠금·잠자기가 오면 취소한다.
    private var inFlight: Utterance?
    private var tick: Timer?
    private var poll: Timer?
    // 녹음이 끝난 뒤 엔진을 닫는 타이머.
    private var engineStop: Timer?
    private var hudGeneration = 0
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var lastPermissionSummary = ""
    private var tapFailureLogged = false
    private var isAppRunning = false

    private(set) var modelState: ModelState = .unloaded
    // 켜 두어야 하는 모델 경로. nil 은 잠금·잠자기처럼 모델을 들고 있으면 안 되는 상태다.
    private var wantedModelPath: String?
    // 올리다 실패한 경로. 메뉴에서 다시 고르기 전에는 저절로 재시도하지 않는다.
    private var failedPath: String?
    private var unloadReason = ""
    // 실제로 시작한 올림·내림 횟수. 중복 신호가 무시됐는지 보는 데 쓴다.
    private(set) var loadStarts = 0
    private(set) var unloadStarts = 0

    private init() {
        hud = HudPanel(model: model)
        model.onHotkeyChange = { [weak self] hotkey in
            self?.monitor?.update(keyCode: hotkey.keyCode)
            Log.info("녹음 단축키를 \(hotkey.rawValue)(으)로 바꿈")
        }
        model.onModelChange = { [weak self] path in
            self?.setModel(path, reason: "모델 설정")
        }
        capture.onChunk = { [weak self] chunk, level, rawLevels in
            self?.recorder.append(chunk, level: level, rawLevels: rawLevels)
        }
        capture.onEvent = { [weak self] message in
            self?.micEvent(message)
        }
    }

    /// 마이크 쪽에서 온 안내(백그라운드). 녹음 중이면 HUD 에 짧게 보여 준다.
    private nonisolated func micEvent(_ message: String) {
        Task { @MainActor [weak self] in
            Log.info("마이크 알림: \(message)")
            guard let self, self.active != nil else { return }
            self.model.hudNote = message
            self.hud.noteChanged()
        }
    }

    func start() {
        isAppRunning = true
        Paths.ensureModelFolder()
        loadReplacer()
        snapshotReplaceTable()
        refreshBackups(force: true)
        model.modelFiles = Paths.modelFiles()
        Log.info("말글 시작 · \(Bundle.main.bundlePath) · 단축키 \(model.hotkey.rawValue) · 모델 \(model.modelPath) · whisper.cpp \(WhisperEngine.version)")
        // 장치는 엔진을 열지 않고 조회만 한다. 엔진은 단축키를 누를 때 열린다.
        if let wanted = AudioCapture.preferredInput() {
            Log.info("우선 입력 장치: \(wanted.text) · UID \(wanted.uid) · AudioDeviceID \(wanted.identifier.map(String.init) ?? "변환 실패")")
        }
        observers = makeObservers()
        poll = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        setModel(model.modelPath, reason: "앱 시작")
    }

    func stop() {
        isAppRunning = false
        for (center, token) in observers {
            center.removeObserver(token)
        }
        poll?.invalidate()
        poll = nil
        cancelDictation()
        monitor?.stop()
        monitor = nil
        capture.stop()
        engine.unload()
        modelState = .unloaded
        Log.info("말글 종료")
    }

    private func makeObservers() -> [(center: NotificationCenter, token: NSObjectProtocol)] {
        let center = NotificationCenter.default
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        func add(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) -> (NotificationCenter, NSObjectProtocol) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    handler()
                }
            }
            return (center, token)
        }
        // SwiftUI MenuBarExtra(.menu) 는 시작할 때 미리 메뉴를 구성하므로 onAppear 로는 열림을 알 수 없다. 실제 추적으로 잰다.
        // 잠금·시스템 잠자기일 때만 모델을 내리고, 잠금 해제·깨어남일 때만 다시 올린다.
        // 화면만 꺼지거나 켜질 때는 모델을 건드리지 않는다.
        return [
            add(center, NSMenu.didBeginTrackingNotification) { [weak self] in
                Log.info("메뉴 열림")
                self?.refresh()
            },
            add(center, NSMenu.didEndTrackingNotification) {
                Log.info("메뉴 닫힘")
            },
            add(distributed, .screenIsLocked) { [weak self] in
                self?.unloadForLockOrSleep(reason: "화면 잠김")
            },
            add(distributed, .screenIsUnlocked) { [weak self] in
                self?.reloadForUnlockOrWake(reason: "화면 잠금 해제")
            },
            add(workspace, NSWorkspace.willSleepNotification) { [weak self] in
                self?.unloadForLockOrSleep(reason: "시스템 잠자기")
            },
            add(workspace, NSWorkspace.didWakeNotification) { [weak self] in
                self?.reloadForUnlockOrWake(reason: "시스템 깨어남")
            },
            add(workspace, NSWorkspace.screensDidSleepNotification) {
                Log.info("화면 꺼짐: 모델은 그대로 둔다")
            },
            add(workspace, NSWorkspace.screensDidWakeNotification) { [weak self] in
                Log.info("화면 켜짐: 모델은 그대로 두고 단축키 탭만 다시 살핀다")
                self?.reconnectServices()
            },
        ]
    }

    /// 권한과 모델 상태를 다시 보고 필요한 것을 켠다. 메뉴를 열 때도 불린다.
    func refresh() {
        model.modelFiles = Paths.modelFiles()
        model.missingPermissions = Permissions.missing()
        let summary = Permissions.summary()
        if summary != lastPermissionSummary {
            lastPermissionSummary = summary
            Log.info("권한: \(summary)")
        }
        startServicesIfNeeded()
        updateStatus()
        // 치환표 파일이 바뀌었으면 여기서(2초마다, 메뉴를 열 때) 다시 읽는다.
        loadReplacer()
        refreshBackups()
    }

    // MARK: 모델 올림·내림

    var isModelSettled: Bool {
        switch modelState {
        case .loaded, .unloaded: true
        case .loading, .unloading: false
        }
    }

    /// 이 경로의 모델을 올려 둔다. 앱 시작과 메뉴에서 모델을 골랐을 때 쓴다.
    func setModel(_ path: String, reason: String) {
        wantedModelPath = path
        failedPath = nil
        reconcileModel(reason: reason)
    }

    /// 화면 잠김(com.apple.screenIsLocked)과 시스템 잠자기(willSleepNotification)가 왔을 때의 경로다.
    /// 이미 내려 있으면 아무것도 하지 않는다. --sleep-sim 이 같은 함수를 부른다.
    func unloadForLockOrSleep(reason: String) {
        unloadReason = reason
        wantedModelPath = nil
        reconcileModel(reason: reason)
    }

    /// 화면 잠금 해제(screenIsUnlocked)와 시스템 깨어남(didWakeNotification)이 왔을 때의 경로다.
    /// 이미 올라와 있거나 올리는 중이면 모델은 건드리지 않는다. --sleep-sim 이 같은 함수를 부른다.
    func reloadForUnlockOrWake(reason: String) {
        wantedModelPath = model.modelPath
        failedPath = nil
        reconcileModel(reason: reason)
        reconnectServices()
    }

    /// 모델 상태를 "켜 두어야 할 경로"에 맞춘다. 신호가 오거나 올림·내림이 끝날 때마다 불려서 요청이 한 번만 실행되게 한다.
    private func reconcileModel(reason: String) {
        switch modelState {
        case .unloaded:
            if let path = wantedModelPath, path != failedPath {
                beginLoad(path, reason: reason)
            }
        case .loaded(let path):
            if wantedModelPath == nil {
                beginUnload()
            } else if let wanted = wantedModelPath, wanted != path {
                beginLoad(wanted, reason: reason)
            } else if !reason.isEmpty {
                Log.info("\(reason): 모델이 이미 올라와 있어 그대로 둔다")
            }
        case .loading:
            if !reason.isEmpty {
                Log.info("\(reason): 모델을 올리는 중이라 \(wantedModelPath == nil ? "끝난 뒤 바로 내린다" : "건너뛴다")")
            }
        case .unloading:
            if !reason.isEmpty {
                Log.info("\(reason): 모델을 내리는 중이라 \(wantedModelPath == nil ? "건너뛴다" : "끝난 뒤 올린다")")
            }
        }
    }

    private func beginLoad(_ path: String, reason: String) {
        loadStarts += 1
        modelState = .loading(path)
        // 심볼릭 링크면 실제 파일도 함께 적는다.
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        Log.info("모델 올림 시작(\(reason.isEmpty ? "내림 뒤 이어서" : reason)): \(path)\(real == path ? "" : " (링크 → \(real))")")
        updateStatus()
        engine.load(path: path) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success:
                    self.modelState = .loaded(path)
                    self.failedPath = nil
                case .failure(let error):
                    self.modelState = .unloaded
                    self.failedPath = path
                    Log.error("모델 올리기 실패: \(error.localizedDescription)")
                }
                self.reconcileModel(reason: "")
                self.refresh()
            }
        }
    }

    /// 녹음을 취소하고 마이크를 끈 뒤, 큐에서 whisper_free 한다. 끝나는 동안 아이콘은 대기 상태다.
    private func beginUnload() {
        unloadStarts += 1
        modelState = .unloading
        Log.info("모델 내림(\(unloadReason)): 받아쓰기 취소·마이크 닫기·whisper_free")
        cancelDictation()
        capture.stop()
        updateStatus()
        engine.unload { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.modelState = .unloaded
                Log.info("모델을 내렸다")
                self.reconcileModel(reason: "")
                self.refresh()
            }
        }
    }

    /// 진행 중인 받아쓰기를 버린다. 녹음 중이면 모으기를 멈추고, 받아쓰는 중이면 붙여넣지 않는다. HUD 도 숨긴다.
    private func cancelDictation() {
        let wasRunning = active != nil || inFlight != nil
        active?.cancel()
        inFlight?.cancel()
        _ = recorder.end()
        active = nil
        inFlight = nil
        stopTick()
        engineStop?.invalidate()
        engineStop = nil
        model.hudState = .idle
        model.hudNote = nil
        hud.hide()
        if wasRunning {
            Log.info("진행 중인 받아쓰기를 취소했다")
        }
    }

    // MARK: 단축키 탭

    // 마이크는 여기서 열지 않는다. 단축키를 누를 때 열린다.
    private func startServicesIfNeeded() {
        guard isAppRunning, model.missingPermissions.isEmpty else { return }
        startHotkeyIfNeeded()
    }

    // 탭은 모델이 없어도 켠다. 단축키를 삼켜 다른 앱으로 넘기지 않고, 모델이 없으면 받아쓰기를 시작하지 않는다.
    private func startHotkeyIfNeeded() {
        guard monitor == nil else { return }
        let candidate = HotkeyMonitor(keyCode: model.hotkey.keyCode)
        // 탭은 메인 런 루프에서 돌므로 여기서 바로 메인 액터 코드를 부른다.
        let created = candidate.start { [weak self] down in
            MainActor.assumeIsolated {
                self?.hotkeyHandler(down: down)
            }
        }
        if created {
            monitor = candidate
            Log.info("단축키 감시 시작")
        } else if !tapFailureLogged {
            tapFailureLogged = true
            Log.error("CGEventTap 생성 실패: 손쉬운 사용·입력 모니터링 권한을 확인하세요")
        }
    }

    /// 잠자기·잠금에서 돌아올 때 단축키 탭을 다시 살핀다. 마이크는 단축키를 누를 때 열리므로 여기서 열지 않는다.
    private func reconnectServices() {
        guard isAppRunning, model.missingPermissions.isEmpty else { return }
        if let monitor, !monitor.reactivate() {
            self.monitor = nil
        }
        startHotkeyIfNeeded()
    }

    private func updateStatus() {
        let device = capture.currentInput
        model.inputDeviceText = device?.text ?? "입력 장치 없음"
        model.inputDeviceIsFallback = device?.fallbackText != nil
        model.modelMissing = model.modelPath.isEmpty || !FileManager.default.fileExists(atPath: model.modelPath)
        if !model.missingPermissions.isEmpty {
            if case .loaded = modelState {
                model.phase = .error
            }
            model.statusDetail = "권한 필요: " + model.missingPermissions.joined(separator: ", ")
            return
        }
        switch modelState {
        case .loading:
            model.phase = .loading
            model.statusDetail = AppController.loadingText
        case .unloading:
            model.phase = .standby
            model.statusDetail = AppController.standbyText
        case .unloaded:
            if model.modelMissing {
                model.phase = .error
                model.statusDetail = "모델이 없습니다. 모델 폴더에 \(Paths.defaultModelName) 을(를) 넣어 주세요."
            } else if failedPath != nil {
                model.phase = .error
                model.statusDetail = "모델을 올리지 못했습니다: \(failedPath ?? ""). 메뉴에서 모델을 다시 골라주세요."
            } else if wantedModelPath != nil {
                model.phase = .loading
                model.statusDetail = AppController.loadingText
            } else {
                model.phase = .standby
                model.statusDetail = AppController.standbyText
            }
        case .loaded:
            // 명령행 모드는 탭을 시작하지 않는다.
            if isAppRunning && monitor == nil {
                model.phase = .error
                model.statusDetail = "준비 실패: 단축키 감시를 시작하지 못했다. 입력 모니터링 권한을 켜거나 로그를 확인하세요."
            } else {
                model.phase = .ready
                let deviceText = model.inputDeviceIsFallback ? model.inputDeviceText : "장치 \(model.inputDeviceText)"
                model.statusDetail = "준비됨 · 단축키 \(model.hotkey.rawValue) · \(deviceText) · 모델 \(model.modelName)"
            }
        }
    }

    /// 치환표를 읽는다. force 가 아니면 파일 지문(수정 시각·크기·inode)이 바뀌었을 때만 다시 읽는다.
    /// 에디터가 파일을 통째로 바꿔 끼워도(inode 변경) 따라간다. 파일을 읽지 못하면 이전 표를 그대로 쓴다.
    /// 파일이 바뀌었으면 바뀌기 전 내용을 백업 폴더에 남긴다.
    private func loadReplacer(force: Bool = false) {
        guard let table = Paths.replaceTable() else {
            if model.replaceRuleCount != nil || !replaceAnnounced {
                Log.info("치환표 없음: 치환 없이 동작한다")
            }
            replacer = nil
            replaceSignature = nil
            replaceAnnounced = true
            replaceText = nil
            model.replaceRuleCount = nil
            return
        }
        let signature = Self.fileSignature(table)
        if !force, signature == replaceSignature {
            return
        }
        // 읽지 못해도 같은 지문으로는 다시 시도하지 않는다(2초마다 같은 오류가 남지 않게).
        replaceSignature = signature
        replaceAnnounced = true
        do {
            let data = try Data(contentsOf: table)
            let loaded = Replacer(text: String(decoding: data, as: UTF8.self))
            let first = replaceText == nil
            let previousCount = model.replaceRuleCount
            // 바뀌기 전 내용을 백업한다. 앱이 꺼진 사이 바뀐 것은 이전 내용을 모르니 시작 스냅샷으로 대신한다.
            if let previous = replaceText, previous != data, let name = replaceStore.backup(previous) {
                Log.info("치환표 백업: backups/\(name)")
            }
            replaceText = data
            replacer = loaded
            model.replaceRuleCount = loaded.rules.count
            model.replaceFileName = table.lastPathComponent
            Log.info(first ? "치환 파일: \(table.path) · \(loaded.rules.count)개 규칙" : "치환표 다시 읽음: \(loaded.rules.count)개")
            checkReplaceWarning(count: loaded.rules.count, previous: previousCount)
        } catch {
            Log.error("치환표 읽기 실패(이전 표를 유지): \(error.localizedDescription)")
        }
    }

    /// 앱 시작 때 하루 한 번 현재 치환표의 스냅샷을 남긴다.
    private func snapshotReplaceTable() {
        guard let text = replaceText, replaceStore.snapshotIfNeeded(text) else { return }
        Log.info("치환표 시작 스냅샷을 저장했다")
    }

    /// 유효 규칙이 0개이거나 기준의 절반 미만이면 경고한다. 기준은 직전 규칙 수이고, 경고 중이면 경고가 시작될 때의 수다.
    /// 기준이 4개 미만이면 절반 기준을 적용하지 않는다. 자동으로 되돌리지 않는다.
    private func checkReplaceWarning(count: Int, previous: Int?) {
        let base = replaceWarningBase ?? previous
        let tooFew: Bool = {
            guard let base, base >= 4 else { return false }
            return count * 2 < base
        }()
        if count > 0, !tooFew {
            if replaceWarningBase != nil {
                Log.warn("치환표 경고 해제: 규칙 \(count)개")
            }
            replaceWarningBase = nil
            model.replaceWarning = nil
            return
        }
        let from = base ?? 0
        let text = count == 0 ? "⚠ 치환표 규칙이 0개입니다" : "⚠ 규칙이 \(from)개에서 \(count)개로 줄었습니다"
        if replaceWarningBase == nil {
            Log.warn("치환표 경고: 규칙이 \(from)개에서 \(count)개로 줄었습니다 (\(model.replaceFileName))")
        }
        replaceWarningBase = base
        model.replaceWarning = text
        showReplaceWarning(text)
    }

    /// 경고를 HUD 에 짧게 보인다. 녹음 중이면 마이크 실패 안내처럼 녹음과 함께 보인다.
    private func showReplaceWarning(_ text: String) {
        model.hudNote = text
        if active != nil || hud.isVisible {
            hud.noteChanged()
            return
        }
        hud.show(caret: nil)
        noticeTimer?.invalidate()
        noticeTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.active == nil else { return }
                self.model.hudNote = nil
                self.hud.hide()
            }
        }
    }

    /// 백업 목록(메뉴의 '백업에서 되돌리기')을 최신으로 맞춘다. 백업 폴더가 바뀌었을 때만 다시 읽는다.
    private func refreshBackups(force: Bool = false) {
        let stamp = Self.fileSignature(replaceStore.backupFolder)
        guard force || stamp != backupFolderStamp else { return }
        backupFolderStamp = stamp
        model.replaceBackups = replaceStore.backups(limit: 10)
    }

    /// 파일이 바뀌었는지 보는 지문. 수정 시각 + 크기 + inode.
    private static func fileSignature(_ url: URL) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "없음" }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.int64Value ?? 0
        return "\(inode)-\(size)-\(modified)"
    }

    // MARK: 치환표 메뉴

    /// '치환표 > 다시 읽기'.
    func reloadReplacer() {
        loadReplacer(force: true)
    }

    /// '치환표 > 편집…': 쓰고 있는 치환표 파일을 텍스트 편집기로 연다.
    /// .tsv 의 기본 앱은 표 계산 앱일 수 있어(저장 형식이 깨질 수 있다) 쓰지 않는다.
    /// public.plain-text 의 기본 앱을 쓰고, 없거나 표 계산·문서 앱이면 TextEdit 으로 연다.
    func editReplaceTable() {
        guard let table = Paths.replaceTable() else { return }
        let workspace = NSWorkspace.shared
        let textEdit = workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
        let plainTextApp = workspace.urlForApplication(toOpen: .plainText)
        let app: URL?
        let lookup: String
        switch plainTextApp {
        case nil:
            (app, lookup) = (textEdit, "없음 → TextEdit")
        case .some(let found) where Bundle(url: found)?.bundleIdentifier != "com.apple.TextEdit" && Self.isDocumentApp(found, workspace: workspace):
            (app, lookup) = (textEdit, "\(found.lastPathComponent) 은 표 계산·문서 앱 → TextEdit")
        case .some(let found):
            (app, lookup) = (found, found.lastPathComponent)
        }
        guard let app else {
            Log.error("치환표 편집 실패: 텍스트 편집기(TextEdit)를 찾지 못했다 · \(table.path)")
            return
        }
        Log.info("치환표 편집: \(app.lastPathComponent) · \(table.path) (plain-text 기본 앱: \(lookup))")
        Task { @MainActor in
            do {
                _ = try await workspace.open([table], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                Log.error("치환표 편집 실패(\(app.lastPathComponent)): \(error.localizedDescription)")
            }
        }
    }

    /// 표 계산·문서 앱인가: 스프레드시트나 문서 파일의 기본 앱이다. 치환표를 다른 저장 형식으로 덮어쓸 수 있어 피한다.
    /// Numbers 는 public.plain-text 도 연다고 선언하므로 선언만으로는 가려지지 않는다.
    private static func isDocumentApp(_ app: URL, workspace: NSWorkspace) -> Bool {
        let path = app.standardizedFileURL.path
        return ["numbers", "xlsx", "pages", "docx"].contains { ext in
            UTType(filenameExtension: ext).flatMap { workspace.urlForApplication(toOpen: $0) }?.standardizedFileURL.path == path
        }
    }

    /// '치환표 > 백업에서 되돌리기'. 지금 파일을 먼저 백업한 뒤 그 백업 내용으로 원자적으로 덮어쓰고 다시 읽는다.
    func restoreReplaceTable(_ backup: ReplaceStore.Backup) {
        guard let table = Paths.replaceTable() else { return }
        do {
            try replaceStore.restore(backup, to: table, current: Data(contentsOf: table))
            Log.info("치환표 되돌림: \(backup.title) → \(table.lastPathComponent)")
            loadReplacer(force: true)
            refreshBackups(force: true)
        } catch {
            Log.error("치환표 되돌림 실패: \(error.localizedDescription)")
        }
    }

    /// '치환표 > 치환표 폴더 열기…': 치환표 폴더를 Finder 에서 연다.
    func revealReplaceTable() {
        try? FileManager.default.createDirectory(at: replaceStore.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(replaceStore.folder)
    }

    // MARK: 받아쓰기

    private func hotkeyHandler(down: Bool) {
        // 모델이 올라와 준비된 때만 녹음을 시작한다. 올리는 중이나 대기 중인 단축키는 삼켜서 무시한다.
        guard case .ready = model.phase else { return }
        if down {
            beginRecording()
        } else {
            endRecording()
        }
    }

    private func beginRecording() {
        guard active == nil else { return }
        // 녹음이 끝난 뒤 1초 동안은 엔진을 열어 둔다. 그 사이에 다시 누르면 타이머를 취소하고 엔진을 그대로 쓴다.
        engineStop?.invalidate()
        engineStop = nil
        let reused = capture.isRunning
        active = recorder.begin { milliseconds in
            Log.timing(String(format: "단축키 → 첫 버퍼 %.0f ms(%@)", milliseconds, reused ? "엔진 재사용" : "엔진 새로 열기"))
        }
        model.hudState = .recording
        model.hudLevel = 0
        model.remainingSeconds = Int(AppModel.maxRecordingSeconds)
        showHud()
        // C300 이 아닌 장치로 녹음 중일 때만 HUD 에 알린다.
        model.hudNote = capture.currentInput?.fallbackText
        tick = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recordingTick()
            }
        }
        // 엔진은 메인 스레드를 막지 않게 오디오 큐에서 연다.
        capture.open()
        Log.info("녹음 시작")
    }

    /// 녹음이 끝난 뒤 엔진을 열어 둘 시간이 지나면 닫는다.
    private func scheduleEngineStop() {
        engineStop?.invalidate()
        engineStop = Timer.scheduledTimer(withTimeInterval: AppController.engineHoldSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.engineStop = nil
                // 그 사이에 다시 녹음이 시작됐으면 닫지 않는다.
                guard self.active == nil else { return }
                self.capture.stop()
            }
        }
    }

    private func recordingTick() {
        guard let utterance = active else {
            stopTick()
            return
        }
        let elapsed = utterance.elapsed
        model.remainingSeconds = max(0, Int(ceil(AppModel.maxRecordingSeconds - elapsed)))
        model.hudLevel = recorder.level
        if elapsed >= AppModel.maxRecordingSeconds {
            Log.info(String(format: "녹음 %.0f초 상한으로 자동 종료", AppModel.maxRecordingSeconds))
            endRecording()
        }
    }

    private func endRecording() {
        // 30초 자동 종료 뒤에 뗀 키는 여기서 무시된다.
        guard let utterance = recorder.end() else { return }
        active = nil
        inFlight = utterance
        stopTick()
        model.hudState = .decoding
        // 1초 뒤 엔진을 닫는다. 그 전에 다시 누르면 타이머가 취소되고 엔진을 그대로 쓴다.
        scheduleEngineStop()
        work.async { [weak self] in
            self?.transcribe(utterance)
        }
    }

    private nonisolated func transcribe(_ utterance: Utterance) {
        Thread.sleep(forTimeInterval: Utterance.graceSeconds)
        let samples = utterance.take()
        guard !utterance.isCancelled else {
            Log.info("받아쓰기를 버렸다(잠금·잠자기)")
            finishOnMain(utterance: utterance, error: false)
            return
        }
        let seconds = Rejection.seconds(samples)
        let rms = Rejection.rms(samples)
        // 발화당 한 줄: 어느 채널이 무음이었는지, 변환이 비었는지 가린다.
        Log.info("[오디오] \(utterance.audioSummary())")
        if samples.isEmpty, !capture.isRunning {
            Log.error("마이크에서 샘플이 하나도 오지 않았다(엔진이 열리지 않았다)")
        }
        if let reason = Rejection.preReason(seconds: seconds, rms: rms) {
            Log.info(String(format: "[버림] %@ (녹음 %.2f초, RMS %.4f)", reason, seconds, rms))
            finishOnMain(utterance: utterance, error: false)
            return
        }
        let started = Date()
        let raw: String
        do {
            raw = try engine.transcribe(samples)
        } catch {
            Log.error("받아쓰기 실패: \(error.localizedDescription)")
            finishOnMain(utterance: utterance, error: true)
            return
        }
        let elapsed = Date().timeIntervalSince(started)
        if Rejection.isHallucination(raw, seconds: seconds, rms: rms) {
            Log.info(String(format: "[버림] 환각 문구 \"%@\" (녹음 %.2f초, RMS %.4f)", raw, seconds, rms))
            finishOnMain(utterance: utterance, error: false)
            return
        }
        // 디코드하는 동안 잠금·잠자기가 왔으면 붙여넣지 않는다.
        guard !utterance.isCancelled else {
            Log.info("받아쓰기를 버렸다(잠금·잠자기)")
            finishOnMain(utterance: utterance, error: false)
            return
        }
        let text = replacer?.apply(raw) ?? raw
        Log.info(String(format: "[녹음 %.2f초 | 디코드 %.3f초] %@", seconds, elapsed, text))
        if !text.isEmpty {
            Paster.paste(text)
            Log.info("붙여넣기 완료")
        }
        finishOnMain(utterance: utterance, error: false)
    }

    private nonisolated func finishOnMain(utterance: Utterance, error: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.inFlight === utterance {
                self.inFlight = nil
            }
            if error {
                self.model.statusDetail = "받아쓰기에 실패했습니다. 다음 발화에서 다시 시도합니다."
            }
            // 먼저 끝난 발화의 결과라도 지금 녹음 중이면 표시를 그대로 둔다.
            guard self.active == nil else { return }
            self.model.hudState = .idle
            self.model.hudNote = nil
            self.hud.hide()
        }
    }

    /// 캐럿 위치 찾기는 백그라운드에서 한다. 0.15초 안에 안 나오면 먼저 마우스 근처에 띄운다.
    private func showHud() {
        hudGeneration += 1
        let generation = hudGeneration
        DispatchQueue.global(qos: .userInitiated).async {
            let location = CaretLocator.locate()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.hudGeneration == generation, case .recording = self.model.hudState else { return }
                    self.hud.show(caret: location)
                    Log.info("HUD 위치: \(location?.how ?? "mouse") \(location.map { AppController.describe($0.rect) } ?? "") · 앞 앱 \(self.frontAppText)")
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            MainActor.assumeIsolated {
                guard self.hudGeneration == generation, !self.hud.isVisible, case .recording = self.model.hudState else { return }
                self.hud.show(caret: nil)
                Log.info("HUD 위치: mouse(캐럿 위치를 0.15초 안에 못 찾음) · 앞 앱 \(self.frontAppText)")
            }
        }
    }

    private var frontAppText: String {
        let app = NSWorkspace.shared.frontmostApplication
        return "\(app?.localizedName ?? "-")(\(app?.bundleIdentifier ?? "-"))"
    }

    private func stopTick() {
        tick?.invalidate()
        tick = nil
    }

    nonisolated static func describe(_ rect: CGRect) -> String {
        String(format: "x=%.0f y=%.0f w=%.0f h=%.0f", rect.minX, rect.minY, rect.width, rect.height)
    }
}
