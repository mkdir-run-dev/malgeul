import AppKit

// 번들에 든 메뉴바 아이콘 SVG 가 앱과 같은 방법(NSImage(contentsOf:))으로 읽히는지 확인하고 미리보기 PNG 로 그린다.
// 사용법: menubar-preview <svg> <출력 png>
let arguments = CommandLine.arguments
guard arguments.count == 3, let image = NSImage(contentsOf: URL(fileURLWithPath: arguments[1])) else {
    print("SVG 를 읽지 못했다")
    exit(1)
}
print("읽음: 크기 \(Int(image.size.width))x\(Int(image.size.height)) · 표현 \(image.representations.map { String(describing: type(of: $0)) }.joined(separator: ","))")
image.size = NSSize(width: 18, height: 18)
image.isTemplate = true
let pixels = 144
guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
    print("비트맵을 만들지 못했다")
    exit(1)
}
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
NSColor.white.setFill()
NSRect(x: 0, y: 0, width: pixels, height: pixels).fill()
image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .sourceOver, fraction: 1)
context.flushGraphics()
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[2]))
print("미리보기를 \(arguments[2]) 에 그렸다 · template \(image.isTemplate)")
