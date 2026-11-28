import AppKit

/// 클립보드의 모든 타입을 백업 → 텍스트 복사 → Cmd+V → 복원한다. 메인 스레드 밖에서 부른다.
enum Paster {
    typealias Snapshot = [[NSPasteboard.PasteboardType: Data]]

    static let settleSeconds: TimeInterval = 0.05
    static let restoreSeconds: TimeInterval = 0.3

    static func snapshot() -> Snapshot {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    entry[type] = data
                }
            }
            return entry
        }
    }

    static func restore(_ items: Snapshot) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(items.map { entry in
            let item = NSPasteboardItem()
            for (type, data) in entry {
                item.setData(data, forType: type)
            }
            return item
        })
    }

    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    static func pressCommandV() {
        post(keyCode: 55, down: true, command: true)
        post(keyCode: 9, down: true, command: true)
        post(keyCode: 9, down: false, command: true)
        post(keyCode: 55, down: false, command: false)
    }

    /// pressPaste 로 실제 키를 보낸다(테스트에서는 빈 함수를 넘긴다).
    static func paste(_ text: String, pressPaste: () -> Void = pressCommandV) {
        let backup = snapshot()
        copy(text)
        Thread.sleep(forTimeInterval: settleSeconds)
        pressPaste()
        // 붙여넣는 앱이 클립보드를 읽기 전에 복원하면 안 된다
        Thread.sleep(forTimeInterval: restoreSeconds)
        restore(backup)
    }

    private static func post(keyCode: CGKeyCode, down: Bool, command: Bool) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down) else { return }
        if command {
            event.flags = .maskCommand
        }
        event.post(tap: .cgSessionEventTap)
    }
}
