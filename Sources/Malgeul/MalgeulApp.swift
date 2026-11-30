import AppKit
import SwiftUI

@main
struct MalgeulApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // 명령행 인자가 테스트 모드(--wav-sim 등)면 거기서 끝낸다.
        if CLI.runIfNeeded() {
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.menu)
    }
}

/// 메뉴바 아이콘. 준비됨이면 앱 표(template image), 그 밖에는 상태 기호(로딩·오류·대기)만 쓴다.
struct MenuBarLabel: View {
    var body: some View {
        let phase = AppModel.shared.phase
        if phase == .ready, let image = MenuBarIcon.image {
            Image(nsImage: image)
        } else {
            Image(systemName: AppModel.shared.statusSymbol)
        }
    }
}

enum MenuBarIcon {
    /// 번들에 들어 있는 menubar-A2-dot.svg 를 메뉴바 크기의 template image 로 만든다. 없으면 nil.
    static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "menubar-A2-dot", withExtension: "svg"),
              let loaded = NSImage(contentsOf: url) else { return nil }
        loaded.size = NSSize(width: 18, height: 18)
        loaded.isTemplate = true
        return loaded
    }()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppController.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppController.shared.stop()
    }
}

struct MenuContent: View {
    @Bindable private var model = AppModel.shared

    var body: some View {
        Text(model.statusDetail)
        // 준비됨 문구에는 장치 안내가 이미 들어 있다. 그 밖의 상태에서는 따로 보여 준다.
        if model.phase != .ready {
            Text("입력 장치: \(model.inputDeviceText)")
        }
        Divider()
        permissionItems
        Divider()
        Picker("녹음 단축키", selection: $model.hotkey) {
            ForEach(Hotkey.allCases) { hotkey in
                Text(hotkey.rawValue).tag(hotkey)
            }
        }
        if model.modelMissing {
            // 자동으로 내려받지 않는다. 어디에 무엇을 둬야 하는지 알려 주기만 한다.
            Text("모델이 없습니다. 모델 폴더에 \(Paths.defaultModelName) 파일을 넣어 주세요.")
            Text("모델은 Hugging Face(batiai/batisay-ko-turbo)에서 구할 수 있습니다.")
            Text("모델 폴더: \((Paths.modelFolder.path as NSString).abbreviatingWithTildeInPath)")
        }
        // 모델은 이 서브메뉴 하나로 다룬다. 목록은 메뉴를 열 때마다 다시 읽는다(AppController.refresh).
        Menu("모델") {
            if !model.modelMissing {
                ForEach(model.modelFiles, id: \.self) { url in
                    ModelItem(title: url.lastPathComponent, path: url.path)
                }
                // 모델 폴더 밖에 있는 모델이 설정돼 있어도 체크 표시가 풀리지 않게 한다.
                if !model.modelPath.isEmpty, !model.modelFiles.contains(where: { $0.path == model.modelPath }) {
                    ModelItem(title: model.modelName, path: model.modelPath)
                }
                Divider()
            }
            Button("모델 폴더 열기…") {
                Paths.openModelFolder()
            }
        }
        Menu("치환표") {
            if let warning = model.replaceWarning {
                Text(warning)
            } else if let count = model.replaceRuleCount {
                Text("규칙 \(count)개 · \(model.replaceFileName)")
            } else {
                Text("치환표 없음")
            }
            Button("편집…") {
                AppController.shared.editReplaceTable()
            }
            .disabled(model.replaceRuleCount == nil)
            Button("다시 읽기") {
                AppController.shared.reloadReplacer()
            }
            Menu("백업에서 되돌리기") {
                ForEach(model.replaceBackups) { backup in
                    Button(backup.title) {
                        AppController.shared.restoreReplaceTable(backup)
                    }
                }
                if model.replaceBackups.isEmpty {
                    Text("백업 없음")
                }
            }
            .disabled(model.replaceBackups.isEmpty)
            Button("치환표 폴더 열기…") {
                AppController.shared.revealReplaceTable()
            }
        }
        Divider()
        Toggle("로그인 시 자동 실행", isOn: Binding(
            get: { model.loginItemEnabled },
            set: { enabled in
                do {
                    try model.setLoginItem(enabled)
                } catch {
                    Log.error("로그인 항목 변경 실패: \(error.localizedDescription)")
                    model.statusDetail = "로그인 항목 변경 실패: \(error.localizedDescription)"
                }
            }
        ))
        Divider()
        Button("종료") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    /// 없는 권한만 보인다. 입력 모니터링은 필수는 아니지만 브리프대로 없으면 안내한다.
    @ViewBuilder
    private var permissionItems: some View {
        if !Permissions.accessibility {
            Button("손쉬운 사용 허용하기") {
                Permissions.requestAccessibility()
            }
        }
        if !Permissions.inputMonitoring {
            Button("입력 모니터링 설정 열기") {
                Permissions.openInputMonitoring()
            }
        }
        if Permissions.microphoneUndetermined {
            Button("마이크 권한 요청") {
                Permissions.requestMicrophone {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        AppController.shared.refresh()
                    }
                }
            }
        } else if !Permissions.microphone {
            Button("마이크 설정 열기") {
                Permissions.openMicrophone()
            }
        }
    }
}

/// '모델' 서브메뉴의 한 항목. 지금 쓰는 모델에 체크가 붙고, 누르면 그 모델로 바꿔 다시 올린다.
/// Picker 를 쓰면 메뉴에 머리말과 구분선이 더 생겨 체크 항목으로 직접 그린다.
struct ModelItem: View {
    @Bindable private var model = AppModel.shared
    let title: String
    let path: String

    var body: some View {
        Toggle(title, isOn: Binding(
            get: { model.modelPath == path },
            set: { chosen in
                // 이미 쓰고 있는 모델을 다시 누른 것은 끄는 게 아니라 그대로 두는 것으로 본다.
                if chosen, model.modelPath != path {
                    model.modelPath = path
                }
            }
        ))
    }
}
