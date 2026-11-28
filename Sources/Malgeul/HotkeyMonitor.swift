import CoreGraphics
import Foundation

/// CGEventTap 으로 단축키의 누름/뗌을 받는다. 그 키만 삼켜서 다른 앱으로 넘어가지 않게 한다.
final class HotkeyMonitor {
    typealias Handler = (_ down: Bool) -> Void

    private let lock = NSLock()
    private var keyCode: Int
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var handler: Handler?

    init(keyCode: Int) {
        self.keyCode = keyCode
    }

    func update(keyCode: Int) {
        lock.lock()
        self.keyCode = keyCode
        lock.unlock()
    }

    /// 권한이 없으면 false 를 돌려준다.
    func start(handler: @escaping Handler) -> Bool {
        stop()
        self.handler = handler
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            return monitor.process(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    /// 잠자기·잠금에서 돌아온 뒤 탭이 꺼져 있으면 다시 켠다. 탭이 죽었으면 새로 만든다.
    func reactivate() -> Bool {
        if let tap, CFMachPortIsValid(tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }
        guard let handler else { return false }
        return start(handler: handler)
    }

    func stop() {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            self.source = nil
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            self.tap = nil
        }
    }

    /// 메인 런 루프에서 불린다. nil 을 돌려주면 이벤트를 삼킨다.
    private func process(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        lock.lock()
        let keyCode = self.keyCode
        lock.unlock()
        guard type == .keyDown || type == .keyUp, event.getIntegerValueField(.keyboardEventKeycode) == Int64(keyCode) else {
            return Unmanaged.passUnretained(event)
        }
        // 누르고 있으면 key down 이 반복해서 들어온다. 반복은 삼키되 시작으로 세지 않는다.
        if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return nil
        }
        handler?(type == .keyDown)
        return nil
    }
}
