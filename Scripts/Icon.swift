import SwiftUI
@main struct Generate {
    @MainActor static func main() throws {
        let _ = NSApplication.shared
        let path = CommandLine.arguments[1]
        for n in [16,32,128,256,512] {
            for scale in [1,2] {
                let icon = Brand(size:824)
                    .shadow(color:.black.opacity(0.23), radius:16, y:14).frame(width:1024,height:1024)
                let render = ImageRenderer(content:icon)
                render.scale = Double(n*scale)/1024
                guard let image = render.cgImage else { throw ShelfError("图标渲染失败") }
                let name = "icon_\(n)x\(n)" + (scale==2 ? "@2x" : "") + ".png"
                try NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])!
                    .write(to:URL(fileURLWithPath:path).appendingPathComponent(name))
            }
        }
    }
}
