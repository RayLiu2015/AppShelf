import SwiftUI
import AppKit

extension Color {
    init(hex value:Int) {
        self.init(.sRGB, red:Double(value >> 16 & 255)/255, green:Double(value >> 8 & 255)/255, blue:Double(value & 255)/255, opacity:1)
    }
    static let skyBlue = Color(hex:0x2878eb)
    static let ink = Color(nsColor:NSColor(name:nil) { $0.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? .white : NSColor(red:0.095,green:0.14,blue:0.225,alpha:1) })
}

let palettes: [[Int]] = [[0x4bc7fa,0x143ed4],[0x57e0c2,0x018f91],[0x99abca,0x27334b],[0xb092ff,0x5033e3],[0xffcb60,0xe16120],[0x9adb66,0x06764c],[0xff829a,0xd72e6a],[0x74bcff,0x3278fe]]
let symbols = ["globe", "chart.xyaxis.line", "square.grid.2x2.fill","crown.fill","scalemass.fill","flame.fill","books.vertical.fill","gamecontroller.fill","sparkles","terminal.fill","music.note","server.rack","heart.fill","paperplane.fill","pencil.and.outline","photo.fill"]

struct Brand: View {
    var size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius:size*0.245,style:.continuous)
                .fill(LinearGradient(colors:[Color(hex:0x48c9ff),Color(hex:0x1970f0),Color(hex:0x3a38ca)],startPoint:.topLeading,endPoint:.bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius:size*0.245,style:.continuous).strokeBorder(.white.opacity(0.34),lineWidth:size*0.014))
            ForEach(0..<4,id:\.self) { i in
                Group {
                    if i == 1 {
                        Image(systemName:"sparkle").resizable().scaledToFit().foregroundStyle(.white).scaleEffect(1.18)
                    } else {
                        RoundedRectangle(cornerRadius:size*0.075, style:.continuous)
                            .fill(LinearGradient(colors:[.white,Color(hex:[0xc4fbff,0xffffff,0x76e1ff,0xb4aeff][i])],startPoint:.topLeading,endPoint:.bottomTrailing))
                    }
                }
                .frame(width:size*0.25,height:size*0.25)
                .shadow(color:.black.opacity(0.15),radius:size*0.026,y:size*0.024)
                .offset(x:(i%2==0 ? -1 : 1)*size*0.154,y:(i<2 ? -1 : 1)*size*0.154)
            }
        }.frame(width:size,height:size)
    }
}

extension EnvironmentValues {
    @Entry var websiteIconRefresh = 0
}
@MainActor private let artwork = NSCache<NSString,NSImage>()
struct WorkIcon: View {
    let item: Work
    var size: CGFloat
    var hasBadge = true
    var allowNetwork = true
    @Environment(\.websiteIconRefresh) private var refresh
    private struct Request: Equatable {
        let key: WebsiteIcon
        let refresh: Int
    }
    @State private var logo: (identity:String,data:Data,image:NSImage)?
    private var isApp: Bool { item.isLocal && item.target.lowercased().hasSuffix(".app") }
    private var image: NSImage? {
        let path = item.image.isEmpty ? (isApp ? item.target : "") : item.image
        guard !path.isEmpty, (path.hasPrefix("~/") || path.hasPrefix("/")), Target.allowed(local(path)) else { return nil }
        if let cached = artwork.object(forKey:path as NSString) { return cached }
        let url = local(path)
        guard fm.fileExists(atPath:url.path) else { return nil }
        let result: NSImage?
        if item.image.isEmpty {
            result = NSWorkspace.shared.icon(forFile:url.path)
        } else { result = NSImage(contentsOf:url) }
        if let result { artwork.setObject(result, forKey:path as NSString) }
        return result
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius:size*0.236,style:.continuous)
        let colors = palettes.indices.contains(item.tint) ? palettes[item.tint] : palettes[0]
        let key = WebsiteIcon(item)
        let icon = logo?.identity == key?.identity ? logo?.image : nil
        ZStack {
            if let image {
                if isApp && item.image.isEmpty {
                    Image(nsImage:image).resizable().interpolation(.high).scaledToFit().frame(width:size*1.21,height:size*1.21)
                } else {
                    Image(nsImage:image).resizable().interpolation(.high).scaledToFill().frame(width:size,height:size).clipShape(shape)
                        .overlay(shape.strokeBorder(.white.opacity(0.28),lineWidth:1))
                }
            } else if let icon {
                shape.fill(.white)
                    .overlay(Image(nsImage:icon).resizable().interpolation(.high).scaledToFit())
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(.black.opacity(0.07),lineWidth:0.75))
            } else {
                shape.fill(LinearGradient(colors:colors.map { Color(hex:$0) }, startPoint:.topLeading,endPoint:.bottomTrailing))
                    .overlay(shape.strokeBorder(.white.opacity(0.34),lineWidth:1.1))
                Image(systemName:item.glyph.isEmpty ? item.kind.symbol : item.glyph)
                    .resizable().scaledToFit().fontWeight(.medium).foregroundStyle(.white)
                    .frame(width:size*0.57,height:size*0.55).shadow(color:.black.opacity(0.13),radius:1.4,y:2)
            }
        }.frame(width:size,height:size)
        .shadow(color:Color(hex:0x182b4d).opacity(isApp ? 0.09 : 0.21),radius:size*0.07,y:size*0.045)
        .overlay(alignment:.bottomTrailing) {
            if hasBadge && item.webURL != nil {
                Image(systemName:"safari.fill").resizable().scaledToFit().symbolRenderingMode(.palette)
                    .foregroundStyle(.white,Color(hex:0x2f89fa)).frame(width:size*0.26,height:size*0.26)
                    .background(Circle().fill(.white).padding(-1.4))
                    .shadow(color:.black.opacity(0.2),radius:1.5,y:1)
                    .offset(x:size*0.048,y:size*0.04)
            }
        }.accessibilityHidden(true)
        .task(id:key.map { Request(key:$0,refresh:allowNetwork ? refresh : 0) }) {
            guard let key else { logo = nil; return }
            @MainActor func display(_ bytes:Data?) {
                guard let data = bytes, !Task.isCancelled,
                      logo?.identity != key.identity || logo?.data != data,
                      let image = NSImage(data:data) else { return }
                logo = (key.identity,data,image)
            }
            if !allowNetwork || logo?.identity != key.identity {
                display(await WebsiteIcons.shared.load(key,network:false))
            }
            if allowNetwork && !Task.isCancelled {
                display(await WebsiteIcons.shared.load(key))
            }
        }
    }
}

// A quiet, scalable landscape below the last row. No network images or user photos.
struct Lake: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        let dark = scheme == .dark
        ZStack(alignment:.bottom) {
            LinearGradient(colors:(dark ? [0x17253f,0x193254,0x294d72,0x71628f] : [0xf5f9ff,0xe9f4ff,0xd6ecff,0xc6e2fc]).map { Color(hex:$0) },startPoint:.top,endPoint:.bottom)
            Canvas { context, size in
                let w = size.width, h = size.height
                func p(_ x: Double, _ y:Double) -> CGPoint { CGPoint(x:w*x, y:h*y) }
                func tone(_ day:Int,_ night:Int) -> Color { Color(hex:dark ? night : day) }
                let center = p(0.73,0.60)
                context.fill(Path(CGRect(origin:.zero,size:size)), with:.radialGradient(Gradient(colors:[tone(0xfff3cc,0xe8b5cd).opacity(dark ? 0.38 : 0.98),tone(0xffe6db,0x846ca3).opacity(0.51),tone(0xffe6db,0x846ca3).opacity(0)]),center:center,startRadius:0,endRadius:h*1.5))
                func disk(_ pt:CGPoint,_ r:Double,_ color:Color) {
                    context.fill(Path(ellipseIn:CGRect(x:pt.x-r,y:pt.y-r,width:2*r,height:2*r)),with:.color(color))
                }
                if dark {
                    for n in 1..<68 {
                        let x = sin(Double(n*131)) * 0.49 + 0.5
                        disk(p(x,Double((n * 31) % 55)/100),n%3 == 0 ? 1 : 0.6,.white.opacity(0.54))
                    }
                }
                disk(center,h*0.112, tone(0xfffdf0,0xffeff3))
                func ridge(_ points:[Double],_ high:Color,_ low:Color,_ jitter:Double) {
                    var path=Path()
                    path.move(to:p(0,1))
                    let n = max(2,Int(w/1.7))
                    for i in 0...n {
                        let t = Double(i)/Double(n), v = t*Double(points.count-1)
                        let k = min(Int(v),points.count-2), u = v-Double(k)
                        let y = points[k]*(1-u) + points[k+1]*u
                        let noise = 0.45*sin(t*127.4)+0.20*sin(t*271.9)+0.3*sin(t*481.3)+0.34*sin(t*881.3)
                        path.addLine(to:p(t,y+noise*jitter))
                    }
                    path.addLine(to:p(1,1)); path.closeSubpath()
                    context.fill(path,with:.linearGradient(Gradient(colors:[high,low]),startPoint:p(0,0.32),endPoint:p(0,0.84)))
                }
                ridge([0.41,0.49,0.43,0.56,0.46,0.50,0.55,0.45,0.57,0.51,0.61,0.58,0.65,0.64,0.7,0.58,0.54,0.44,0.49,0.38,0.36],tone(0x9cbfee,0x4c6191),tone(0xd9e8fb,0x8f7fa2),0.019)
                ridge([0.33,0.46,0.54,0.51,0.65,0.59,0.49,0.61,0.6,0.71,0.68,0.75,0.72,0.65,0.57,0.5,0.41],tone(0x639ada,0x283c6a),tone(0xb6dbfa,0x556796),0.02)
                ridge([0.46,0.53,0.66,0.65,0.58,0.67,0.73,0.71,0.77,0.8,0.77,0.73,0.72,0.62,0.54,0.49],tone(0x267bb7,0x163157),tone(0x95c6e8,0x314e73),0.012)
                let lake = CGRect(x:0,y:h*0.798,width:w,height:h*0.21)
                context.fill(Path(lake),with:.linearGradient(Gradient(colors:[tone(0xaed9fb,0x6a719c),tone(0x76b3df,0x284167)]),startPoint:p(0,0.8),endPoint:p(0,1)))
                for i in 0..<95 {
                    let t = Double(i)
                    let x = i<54 ? 0.73 + sin(t*77)*0.044*abs(cos(t*59)) : 0.5 + 0.47*cos(t*17)
                    let pt = p(x,0.8+0.2*abs(sin(t*11)))
                    context.fill(Path(roundedRect:CGRect(x:pt.x-6,y:pt.y,width:14+10*sin(t*17),height:1),cornerRadius:1),with:.color(.white.opacity(i<54 ? 0.49 : 0.2)))
                }
                func shore(_ right:Bool,_ length:Double,_ y:Double,_ drop:Double,_ color:Color,_ trees:Int) {
                    func base(_ t:Double)->CGPoint {
                        p(right ? 1-t*length : t*length, y + drop*pow(t,0.83) + (1-t)*0.035*sin(t*14))
                    }
                    var path=Path()
                    path.move(to:p(right ? 1 : 0,y+drop))
                    for i in 0...trees {
                        let t=Double(i)/Double(trees), b=base(t)
                        path.addLine(to:b)
                        let a = (0.035 + 0.16*pow(abs(sin(43.379*Double(i)+sin(47.7*Double(i)))),4)) * h * (1-t) * (trees < 90 ? 1.36 : 0.8)
                        for j in 0..<3 {
                            let height = a*(1.0-Double(j)*0.25)
                            let f = b.y-height+a*0.58
                            path.move(to:CGPoint(x:b.x,y:b.y-height))
                            path.addLine(to:CGPoint(x:b.x-a*0.14,y:f))
                            path.addLine(to:CGPoint(x:b.x+a*0.14,y:f))
                            path.closeSubpath()
                        }
                        path.move(to:b)
                    }
                    context.fill(path,with:.color(color))
                    var land = Path()
                    land.move(to:p(right ? 1 : 0,y+drop))
                    for i in 0...trees { land.addLine(to:base(Double(i)/Double(trees))) }
                    land.closeSubpath(); context.fill(land,with:.color(color))
                }
                shore(false,0.54,0.61,0.232,tone(0x5498c7,0x203e60),152)
                shore(true,0.22,0.61,0.248,tone(0x488aba,0x18395a),110)
                shore(false,0.34,0.715,0.20,tone(0x2c749d,0x112b45),108)
                shore(true,0.165,0.724,0.29,tone(0x175579,0x0c233b),68)
                shore(false,0.22,0.81,0.22,tone(0x104b70,0x081f38),66)
                for (x,y,s) in [(0.59,0.36,1.0),(0.625,0.30,0.75),(0.64,0.39,0.58)] {
                    let a = p(x,y)
                    var bird=Path()
                    bird.move(to:CGPoint(x:a.x-7*s,y:a.y-2*s))
                    bird.addQuadCurve(to:a,control:CGPoint(x:a.x-3*s,y:a.y-3*s))
                    bird.addQuadCurve(to:CGPoint(x:a.x+6*s,y:a.y-4*s),control:CGPoint(x:a.x+1*s,y:a.y-4*s))
                    context.stroke(bird,with:.color(tone(0x416594,0xd1daff)),lineWidth:1.3*s)
                }
            }.frame(height:188)
                .mask(LinearGradient(stops:[.init(color:.clear,location:0),.init(color:.white,location:0.30)],startPoint:.top,endPoint:.bottom))
        }.ignoresSafeArea().allowsHitTesting(false)
    }
}
