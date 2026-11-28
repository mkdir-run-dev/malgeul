import AudioToolbox
import AVFoundation
import CoreFoundation
import Foundation

/// AudioObjectAddPropertyListenerBlock 이 받는 블록. 타입 이름이 Swift 로 들어오지 않아 직접 쓴다.
/// 같은 블록 객체를 해제 때도 넘겨야 하므로 @convention(block) 이다.
typealias AudioPropertyListenerBlock = @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void

/// CoreAudio 장치 조회. UID 문자열과 AudioDeviceID 를 서로 바꾸는 일은 여기 한 곳에서만 한다.
enum AudioDevices {
    struct Device {
        let identifier: AudioDeviceID
        let name: String
        let uid: String
        let hasInput: Bool
    }

    private static var system: AudioObjectID { AudioObjectID(kAudioObjectSystemObject) }

    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// 지금 CoreAudio 가 알고 있는 장치 전체.
    static func all() -> [Device] {
        var query = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &query, 0, nil, &size) == noErr else { return [] }
        var identifiers = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &query, 0, nil, &size, &identifiers) == noErr else { return [] }
        return identifiers.map(device(identifier:))
    }

    /// 입력 스트림이 있는 장치만.
    static func inputs() -> [Device] {
        all().filter(\.hasInput)
    }

    static func device(identifier: AudioDeviceID) -> Device {
        Device(
            identifier: identifier,
            name: string(kAudioObjectPropertyName, of: identifier),
            uid: string(kAudioDevicePropertyDeviceUID, of: identifier),
            hasInput: hasInputStreams(identifier)
        )
    }

    private static func string(_ selector: AudioObjectPropertySelector, of identifier: AudioDeviceID) -> String {
        var query = address(selector)
        // CoreAudio 는 호출자가 해제해야 하는 CFString 을 돌려준다.
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(identifier, &query, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return "" }
        return value.takeRetainedValue() as String
    }

    private static func hasInputStreams(_ identifier: AudioDeviceID) -> Bool {
        var query = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(identifier, &query, 0, nil, &size) == noErr && size > 0
    }

    /// 입력 장치의 음소거·볼륨 상태를 읽기만 한다(지원하지 않는 장치는 "-").
    static func inputControls(identifier: AudioDeviceID) -> String {
        var parts: [String] = []
        for element: UInt32 in [0, 1, 2] {
            let label = element == 0 ? "전체" : "ch\(element)"
            var muteAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeInput, mElement: element)
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(identifier, &muteAddress, 0, nil, &size, &muted) == noErr {
                parts.append("\(label) 음소거 \(muted != 0 ? "켜짐" : "꺼짐")")
            }
            var volumeAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeInput, mElement: element)
            var volume: Float32 = 0
            size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(identifier, &volumeAddress, 0, nil, &size, &volume) == noErr {
                parts.append("\(label) 볼륨 \(String(format: "%.2f", volume))")
            }
        }
        return parts.isEmpty ? "-" : parts.joined(separator: " · ")
    }

    /// 장치의 현재 샘플레이트.
    static func nominalSampleRate(_ identifier: AudioDeviceID) -> Double? {
        var query = address(kAudioDevicePropertyNominalSampleRate)
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(identifier, &query, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// 장치의 샘플레이트를 바꾼다. 사용자 설정이라 시험에서만, 되돌릴 수 있게 쓴다.
    static func setNominalSampleRate(_ identifier: AudioDeviceID, _ rate: Double) -> OSStatus {
        var query = address(kAudioDevicePropertyNominalSampleRate)
        var value = rate
        return AudioObjectSetPropertyData(identifier, &query, 0, nil, UInt32(MemoryLayout<Float64>.size), &value)
    }

    /// 바꾼 샘플레이트가 실제로 적용됐는지 기다린다.
    static func waitNominalSampleRate(_ identifier: AudioDeviceID, _ rate: Double, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let current = nominalSampleRate(identifier), abs(current - rate) < 1 {
                return true
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    /// 장치가 아직 시스템에 있는가. 뽑히면 false 다.
    static func isAlive(_ identifier: AudioDeviceID) -> Bool {
        var query = address(kAudioDevicePropertyDeviceIsAlive)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(identifier, &query, 0, nil, &size, &value) == noErr && value != 0
    }

    /// 장치 입력 쪽 실제 하드웨어 스트림 포맷(물리 포맷).
    static func inputStreamDescription(_ identifier: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(identifier, &address, 0, nil, &size) == noErr, size > 0 else { return "입력 스트림 없음" }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        AudioObjectGetPropertyData(identifier, &address, 0, nil, &size, &streams)
        var parts: [String] = []
        for stream in streams {
            var query = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyPhysicalFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var format = AudioStreamBasicDescription()
            var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            if AudioObjectGetPropertyData(AudioObjectID(stream), &query, 0, nil, &formatSize, &format) == noErr {
                let kind = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 ? "float" : format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 ? "int" : "?"
                let rate = format.mSampleRate > 0 ? String(Int(format.mSampleRate)) : "가변"
                parts.append("\(rate) Hz · \(format.mChannelsPerFrame) ch · \(format.mBitsPerChannel)비트 \(kind) · \(format.mBytesPerFrame)바이트/프레임")
            }
        }
        return parts.isEmpty ? "-" : parts.joined(separator: " / ")
    }

    /// 입력 장치의 UID 문자열로 AudioDeviceID 를 찾는다. 시스템 변환 → 입력 장치 목록에서 UID 매칭 순으로 찾고, 못 찾으면 nil.
    static func inputIdentifier(forUID uid: String) -> AudioDeviceID? {
        var query = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var reference: CFString = uid as CFString
        var translated: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &reference) { referencePointer in
            withUnsafeMutablePointer(to: &translated) { translatedPointer in
                AudioObjectGetPropertyData(system, &query, UInt32(MemoryLayout<CFString>.size), referencePointer, &size, translatedPointer)
            }
        }
        if status == noErr, inputs().contains(where: { $0.identifier == translated && $0.uid == uid }) {
            return translated
        }
        return inputs().first { $0.uid == uid }?.identifier
    }
}
