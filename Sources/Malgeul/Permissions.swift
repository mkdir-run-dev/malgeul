import AppKit
import ApplicationServices
import AVFoundation

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }

    /// Swift 에 노출되지 않는 CGPreflightListenOnlyAccessGlobalEvents 를 런타임에서 찾아 부른다.
    private static let listenOnlyAllowed: () -> Bool = {
        guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "CGPreflightListenOnlyAccessGlobalEvents") else {
            return { false }
        }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Bool).self)
    }()

    static var inputMonitoring: Bool { listenOnlyAllowed() }

    /// Cmd+V 처럼 키 이벤트를 다른 앱으로 보낼 수 있는지.
    static var canPostEvents: Bool { CGPreflightPostEventAccess() }

    static var microphoneStatus: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    static var microphone: Bool { microphoneStatus == .authorized }
    static var microphoneUndetermined: Bool { microphoneStatus == .notDetermined }

    /// 받아쓰기를 시작하는 데 꼭 필요한 권한. 비어 있으면 모두 있다.
    /// 단축키 탭은 듣기 전용이 아니라서 손쉬운 사용만으로 된다. 입력 모니터링은 메뉴에서 따로 안내한다.
    static func missing() -> [String] {
        var names: [String] = []
        if !accessibility {
            names.append("손쉬운 사용")
        }
        if !microphone {
            names.append("마이크")
        }
        return names
    }

    static func summary() -> String {
        let microphone = switch microphoneStatus {
        case .authorized: "허용됨"
        case .notDetermined: "아직 묻지 않음"
        case .denied: "거부됨"
        case .restricted: "제한됨"
        @unknown default: "알 수 없음"
        }
        return "손쉬운 사용 \(accessibility ? "허용됨" : "없음") · 입력 모니터링 \(inputMonitoring ? "허용됨" : "없음") · 마이크 \(microphone)"
    }

    /// 앱을 손쉬운 사용 목록에 올리고 시스템 안내를 띄운 뒤 설정 패널을 연다.
    static func requestAccessibility() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        openAccessibility()
    }

    /// 시스템 확인 창을 띄우지 않고 마이크 권한이 아직 결정되지 않았을 때만 요청한다. 답이 끝나면 answered 가 불린다.
    static func requestMicrophone(answered: @escaping () -> Void = {}) {
        guard microphoneUndetermined else {
            answered()
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in answered() }
    }

    static func openAccessibility() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openInputMonitoring() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    static func openMicrophone() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    private static func open(_ spec: String) {
        guard let url = URL(string: spec) else { return }
        NSWorkspace.shared.open(url)
    }
}
