import AppKit
import Observation
import ServiceManagement

enum AppPhase {
    case loading
    case ready
    case error
    /// 잠금·잠자기 때문에 모델을 내려 둔 상태. 로딩이 아니다.
    case standby
}

enum HudState {
    case idle
    case recording
    case decoding
}

@MainActor
@Observable
final class AppModel {
    static let maxRecordingSeconds = 30.0

    var phase: AppPhase = .loading
    var statusDetail = "준비 중"
    var missingPermissions: [String] = []
    var modelFiles: [URL] = []
    /// '치환표' 메뉴에 보이는 규칙 수와 파일 이름. nil 은 치환표가 없다는 뜻이다.
    var replaceRuleCount: Int?
    var replaceFileName = ""
    /// 치환표 규칙이 크게 줄었을 때의 경고 문구. 정상 읽기나 되돌리기 뒤에 사라진다.
    var replaceWarning: String?
    /// '백업에서 되돌리기' 에 보일 최근 백업.
    var replaceBackups: [ReplaceStore.Backup] = []
    /// 쓸 모델 파일이 없다. 메뉴에 안내를 보여 준다.
    var modelMissing = false
    var hudState: HudState = .idle
    var hudLevel: Float = 0
    var remainingSeconds = Int(maxRecordingSeconds)
    /// 메뉴에 보이는 입력 장치 안내와, C300 이 아닐 때 true.
    var inputDeviceText = ""
    var inputDeviceIsFallback = false
    /// C300 이 아닌 장치로 녹음 중일 때만 HUD 에 작게 보이는 안내.
    var hudNote: String?

    var hotkey: Hotkey {
        didSet {
            UserDefaults.standard.set(hotkey.rawValue, forKey: "hotkey")
            onHotkeyChange?(hotkey)
        }
    }

    var modelPath: String {
        didSet {
            UserDefaults.standard.set(modelPath, forKey: "modelPath")
            onModelChange?(modelPath)
        }
    }

    @ObservationIgnored var onHotkeyChange: (@MainActor (Hotkey) -> Void)?
    @ObservationIgnored var onModelChange: (@MainActor (String) -> Void)?

    static let shared = AppModel()

    private init() {
        AppModel.migrateSettings()
        hotkey = Hotkey(rawValue: UserDefaults.standard.string(forKey: "hotkey") ?? "") ?? .default
        modelPath = AppModel.initialModelPath()
    }

    /// 예전 이름(Dictate, com.bagjongyeon.Dictate)의 설정을 새 번들 ID 로 옮긴다. 새 도메인에 없는 값만 가져온다.
    private static func migrateSettings() {
        let current = UserDefaults.standard
        guard let old = UserDefaults(suiteName: "com.bagjongyeon.Dictate") else { return }
        for key in ["hotkey", "modelPath", "replaceTablePath"] where current.object(forKey: key) == nil {
            if let value = old.object(forKey: key) {
                current.set(value, forKey: key)
            }
        }
    }

    /// 메뉴에서 고른 경로 → 모델 폴더의 기본 모델 → 레거시 폴더 순서(Paths 참고).
    private static func initialModelPath() -> String {
        Paths.defaultModelPath() ?? ""
    }

    /// 메뉴바 아이콘: 준비됨 / 로딩 / 오류 / 대기(모델을 내려 둔 상태)만 구분한다.
    var statusSymbol: String {
        switch phase {
        case .ready: "checkmark.circle.fill"
        case .loading: "hourglass"
        case .standby: "moon.zzz.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    var modelName: String {
        URL(fileURLWithPath: modelPath).lastPathComponent
    }

    var loginItemEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLoginItem(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
