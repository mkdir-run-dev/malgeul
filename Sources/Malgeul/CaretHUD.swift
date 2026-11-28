import AppKit
import ApplicationServices
import SwiftUI

/// 지금 텍스트 캐럿이 있는 곳을 찾는다. 좌표는 AX 기준(화면 왼쪽 위가 원점)이다.
enum CaretLocator {
    struct Location {
        let rect: CGRect
        let how: String
    }

    // 접근성을 이미 켠 앱(프로세스 ID). 한 번 켜면 다시 켜지 않는다.
    nonisolated(unsafe) private static var accessibilityEnabled = Set<pid_t>()

    /// 캐럿 → 포커스 요소 → 포커스 창 순으로 찾고, 다 실패하면 nil(마우스 근처로).
    /// 앞에 있는 앱이 Electron·Chrome 류이면 캐럿을 못 찾았을 때 그 앱의 접근성을 켜고 한 번 더 찾는다.
    static func locate() -> Location? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()
        let first = locate(focused: element(kAXFocusedUIElementAttribute, of: system), window: element(kAXFocusedWindowAttribute, of: system))
        guard first?.how != "caret", let app = NSWorkspace.shared.frontmostApplication else { return first }
        return locate(inApp: AXUIElementCreateApplication(app.processIdentifier), app: app, fallback: first)
    }

    /// 그 앱을 앞으로 가져오지 않고 그 앱 안에서 같은 순서로 찾는다. Chromium 계열이면 접근성을 켠 뒤 다시 찾는다.
    static func locate(inApp appElement: AXUIElement, app: NSRunningApplication?, fallback: Location? = nil) -> Location? {
        guard AXIsProcessTrusted() else { return nil }
        let before = search(appElement)
        if before?.how == "caret" {
            return before
        }
        guard let app, isChromium(app), enableAccessibility(app, in: appElement) else { return before ?? fallback }
        var after = search(appElement)
        // 트리가 만들어지는 데 시간이 걸릴 수 있어 조금 기다렸다가 다시 찾는다.
        for _ in 0 ..< 4 where after?.how != "caret" {
            Thread.sleep(forTimeInterval: 0.05)
            after = search(appElement)
        }
        Log.info("캐럿 찾기: 접근성을 켠 뒤 결과 \(after?.how ?? "실패")")
        return after ?? before ?? fallback
    }

    private static func search(_ appElement: AXUIElement) -> Location? {
        locate(focused: element(kAXFocusedUIElementAttribute, of: appElement), window: element(kAXFocusedWindowAttribute, of: appElement) ?? element(kAXMainWindowAttribute, of: appElement))
    }

    /// Electron·Chrome 류인지. 이름에 표시가 없는 Electron 앱이 많아 번들 안의 프레임워크로 본다.
    static func isChromium(_ app: NSRunningApplication) -> Bool {
        let text = "\(app.bundleIdentifier ?? "") \(app.localizedName ?? "")".lowercased()
        if text.contains("electron") || text.contains("chromium") || text.contains("chrome") {
            return true
        }
        let frameworks = app.bundleURL?.appendingPathComponent("Contents/Frameworks").path ?? ""
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks)) ?? []
        return names.contains { $0.hasPrefix("Electron Framework") || $0.hasPrefix("Chromium Embedded Framework") || $0.hasPrefix("Google Chrome Framework") }
    }

    /// Chromium 계열은 요청해야 접근성 트리를 만든다. AXManualAccessibility 를 우선 쓰고, 실패하면 AXEnhancedUserInterface 를 켠다.
    /// 켰으면 true. 이미 켠 앱이거나 실패하면 false.
    private static func enableAccessibility(_ app: NSRunningApplication, in appElement: AXUIElement) -> Bool {
        guard !accessibilityEnabled.contains(app.processIdentifier) else { return false }
        accessibilityEnabled.insert(app.processIdentifier)
        let name = "\(app.localizedName ?? "-")(\(app.bundleIdentifier ?? "-"))"
        Log.info("캐럿 찾기: \(name)은(는) Chromium 계열이라 캐럿 위치를 주지 않는다. 접근성을 켠다")
        var status = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        Log.info("캐럿 찾기: AXManualAccessibility \(status == .success ? "켬" : "실패(\(status.rawValue))")")
        if status != .success {
            status = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            Log.info("캐럿 찾기: AXEnhancedUserInterface \(status == .success ? "켬" : "실패(\(status.rawValue))")")
        }
        guard status == .success else { return false }
        // 트리가 만들어질 때까지 잠깐 기다린다.
        Thread.sleep(forTimeInterval: 0.08)
        return true
    }

    /// 글자를 입력하는 요소(글자 영역·입력란·웹 영역)의 수. 접근성이 켜졌는지 보는 데 쓴다.
    static func textElementCount(in appElement: AXUIElement) -> Int {
        var count = 0
        var visited = 0
        var queue = [appElement]
        while !queue.isEmpty, visited < 1500 {
            let current = queue.removeLast()
            visited += 1
            if ["AXTextArea", "AXTextField", "AXWebArea"].contains(role(of: current)) {
                count += 1
            }
            if let value = attribute(kAXChildrenAttribute, of: current), CFGetTypeID(value) == CFArrayGetTypeID() {
                queue.append(contentsOf: (unsafeBitCast(value, to: NSArray.self) as [AnyObject]).map { unsafeBitCast($0, to: AXUIElement.self) })
            }
        }
        return count
    }

    private static func locate(focused: AXUIElement?, window: AXUIElement?) -> Location? {
        if let focused {
            if let caret = caretBounds(of: focused) {
                return Location(rect: caret, how: "caret")
            }
            if let frame = frame(of: focused), frame.width > 0, frame.height > 0 {
                return Location(rect: CGRect(x: frame.minX + 2, y: frame.minY + 2, width: 2, height: min(frame.height, 18)), how: "focus element")
            }
        }
        guard let window, let frame = frame(of: window), frame.width > 0, frame.height > 0 else { return nil }
        return Location(rect: CGRect(x: frame.minX + 16, y: frame.maxY - 48, width: 2, height: 18), how: "focus window")
    }

    static func element(_ name: String, of parent: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, of: parent), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    static func role(of element: AXUIElement) -> String {
        guard let value = attribute(kAXRoleAttribute, of: element), CFGetTypeID(value) == CFStringGetTypeID() else { return "-" }
        return unsafeBitCast(value, to: NSString.self) as String
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func isAXValue(_ value: CFTypeRef) -> Bool {
        CFGetTypeID(value) == AXValueGetTypeID()
    }

    private static func caretBounds(of element: AXUIElement) -> CGRect? {
        guard let rangeValue = attribute(kAXSelectedTextRangeAttribute, of: element), isAXValue(rangeValue) else {
            return nil
        }
        var boundsValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeValue, &boundsValue) == .success,
              let boundsValue, isAXValue(boundsValue) else {
            return nil
        }
        let bounds = unsafeBitCast(boundsValue, to: AXValue.self)
        switch AXValueGetType(bounds) {
        case .cgPoint:
            var point = CGPoint.zero
            AXValueGetValue(bounds, .cgPoint, &point)
            return CGRect(x: point.x, y: point.y - 9, width: 2, height: 18)
        case .cgRect:
            var rect = CGRect.zero
            AXValueGetValue(bounds, .cgRect, &rect)
            guard rect.width > 0, rect.height > 0 else { return nil }
            return rect
        default:
            return nil
        }
    }

    /// AX 좌표(화면 왼쪽 위가 원점)로 된 요소의 프레임.
    static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue = attribute(kAXPositionAttribute, of: element), isAXValue(positionValue),
              let sizeValue = attribute(kAXSizeAttribute, of: element), isAXValue(sizeValue) else {
            return nil
        }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(unsafeBitCast(positionValue, to: AXValue.self), .cgPoint, &position)
        AXValueGetValue(unsafeBitCast(sizeValue, to: AXValue.self), .cgSize, &size)
        return CGRect(origin: position, size: size)
    }
}

/// 캐럿 옆에 뜨는 작은 녹음 표시. 포커스를 빼앗지 않고 마우스도 통과시킨다.
final class HudPanel: NSPanel {
    // 두 상태(녹음·받아쓰는 중)가 같은 크기에 들어가게 한다. 창이 내용에 맞춰 저절로 커지지 않는다.
    // 대체 장치 안내가 있으면 그 한 줄만큼 크다.
    static let compact = NSSize(width: 136, height: 34)
    static let withNote = NSSize(width: 200, height: 60)

    private let model: AppModel
    private var size: NSSize { model.hudNote == nil ? HudPanel.compact : HudPanel.withNote }

    init(model: AppModel) {
        self.model = model
        super.init(contentRect: NSRect(origin: .zero, size: HudPanel.compact), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let hosting = NSHostingView(rootView: HudView(model: model))
        hosting.frame = NSRect(origin: .zero, size: HudPanel.compact)
        contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// caret 이 nil 이면 마우스 근처에 띄운다.
    func show(caret: CaretLocator.Location?) {
        setFrame(NSRect(origin: frame.origin, size: size), display: false)
        contentView?.frame = NSRect(origin: .zero, size: size)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let origin: CGPoint
        if let caret {
            let center = CGPoint(x: caret.rect.midX, y: primaryHeight - caret.rect.midY)
            let visible = (NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.screens.first)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var x = caret.rect.maxX + 8
            if x + size.width > visible.maxX {
                x = caret.rect.minX - size.width - 8
            }
            let y = center.y - size.height / 2
            origin = CGPoint(
                x: min(max(x, visible.minX), visible.maxX - size.width),
                y: min(max(y, visible.minY), visible.maxY - size.height)
            )
        } else {
            // 커서를 가리지 않도록 커서 아래 오른쪽에 둔다. 아래가 화면 밖이면 위로 올린다.
            let mouse = NSEvent.mouseLocation
            let visible = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.screens.first)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let x = min(max(mouse.x + 16, visible.minX), visible.maxX - size.width)
            let below = mouse.y - size.height - 14
            let y = below >= visible.minY ? below : min(mouse.y + 14, visible.maxY - size.height)
            origin = CGPoint(x: x, y: y)
        }
        setFrameOrigin(origin)
        orderFrontRegardless()
    }

    /// HUD 가 떠 있는 동안 안내 글이 바뀌면 창 크기를 다시 맞춘다.
    func noteChanged() {
        guard isVisible else { return }
        setFrame(NSRect(origin: frame.origin, size: size), display: true)
        contentView?.frame = NSRect(origin: .zero, size: size)
    }

    func hide() {
        orderOut(nil)
    }
}

struct HudView: View {
    @Bindable var model: AppModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: model.hudState == .idle)) { context in
            let size = model.hudNote == nil ? HudPanel.compact : HudPanel.withNote
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    switch model.hudState {
                    case .recording:
                        Spinner(date: context.date, level: model.hudLevel)
                        Text("\(model.remainingSeconds)")
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                        LevelBar(level: model.hudLevel)
                    case .decoding:
                        Image(systemName: "pencil.and.list.clipboard")
                            .opacity(0.35 + 0.65 * Self.pulse(context.date))
                        Text("받아쓰는 중")
                            .font(.system(size: 12, weight: .medium))
                    case .idle:
                        EmptyView()
                    }
                }
                if let note = model.hudNote {
                    Text(note)
                        .font(.system(size: 9))
                        .lineLimit(2)
                        .opacity(0.75)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }

    static func pulse(_ date: Date) -> Double {
        0.5 + 0.5 * sin(date.timeIntervalSinceReferenceDate * 6)
    }
}

/// 반원이 도는 스피너. 말소리가 클수록 빨리 돈다.
struct Spinner: View {
    let date: Date
    let level: Float

    var body: some View {
        let loudness = min(1, max(0, Double(level) / 0.05))
        let secondsPerFrame = 0.25 - 0.17 * loudness
        let frame = Int(date.timeIntervalSinceReferenceDate / secondsPerFrame) % 4
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: 0.5)
                .stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(Double(frame) * 90))
        }
        .frame(width: 14, height: 14)
    }
}

/// 마지막 청크의 소리 크기. -60 dBFS 에서 0, -10 dBFS 에서 가득 찬다.
struct LevelBar: View {
    let level: Float

    var body: some View {
        let fraction = min(1, max(0, (20 * log10(max(Double(level), 1e-6)) + 60) / 50))
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.18))
            Capsule().fill(.white).frame(width: max(3, 56 * fraction))
        }
        .frame(width: 56, height: 5)
    }
}
