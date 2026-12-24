import AppKit
import AVFoundation
import CoreVideo
import QuartzCore

@inline(__always) func clockTime() -> Double { CACurrentMediaTime() }
let nv12 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

struct Size: Hashable, Codable {
    var w: Int, h: Int
    var text: String { "\(w) × \(h)" }
    static let hd = Size(w: 1280, h: 720)
    static let fhd = Size(w: 1920, h: 1080)
    static let qhd = Size(w: 2560, h: 1440)
    static let uhd = Size(w: 3840, h: 2160)
    init(w: Int, h: Int) { self.w = w; self.h = h }
    init(_ b: CVPixelBuffer) { self.init(w: CVPixelBufferGetWidth(b), h: CVPixelBufferGetHeight(b)) }
}

struct Options: Codable, Equatable {
    var interpolate = true, multiplier = 2, dedup = true, pass60 = true
    var protectAim = true, protectHUD = true, protectDynamic = true, protectAll = true
    var showMask = false, adaptive = true, tiled = false
    var upscale = true, strength: Double = 0.8, output = 0
    var sharpen = false, sharpness = 0.35, denoise = false, noise = 0.25
    var grade = false, brightness = 0.0, contrast = 1.0, saturation = 1.0, warmth = 0.0
    var volume = 0.5, sideBySide = false, osd = false
    // nil covers settings and presets saved by 0.1.
    private var immediate: Bool?
    var lowLatency: Bool {
        get { immediate ?? true }
        set { immediate = newValue ? nil : false }
    }
    private var sourceTransfer:Transfer?
    private var targetRange:HDRTarget?
    private var interpolationMode:CodecChoice?
    var transfer:Transfer { get {sourceTransfer ?? .automatic} set {sourceTransfer=newValue} }
    var hdrOutput:HDRTarget { get {targetRange ?? .automatic} set {targetRange=newValue} }
    var backend:CodecChoice {get {interpolationMode ?? .automatic} set {interpolationMode=newValue} }
    var hud = true
    var protect: Bool { hud && (protectAim || protectHUD || protectDynamic) }
    func dimensions(source: Size, screen: Size) -> Size {
        switch output {
        case -1: return source
        case 1080: return .fhd
        case 1440: return .qhd
        case 2160: return .uhd
        default:
            let aspect = Double(source.w) / Double(source.h)
            let width = min(3840,screen.w,Int(Double(screen.h) * aspect)) & ~1
            guard width > 0 else { return source }
            return Size(w: width,h: max(2,Int(Double(width)/aspect) & ~1))
        }
    }
    static var passthrough: Self {
        var o = Self()
        o.interpolate = false; o.upscale = false; o.dedup = false
        o.hud = false; o.output = -1
        return o
    }
}

struct Stats {
    var input = 0.0, content = 0.0, output = 0.0, generated = 0.0
    var duplicates = 0, missed = 0, lost = 0
    var gpu = 0.0, gen = 0.0, delay = 0.0, load = 0.0
    var inputSize = Size.qhd, outputSize = Size.qhd
    var factor = 1, tier = 0, screenHz = 60.0
    var path = L("等待画面"), scale = L("原始尺寸"), message = ""
    var lastInput = 0.0, flatSignal = false
    var signal=L("等待输入"), colorOutput="SDR", hdrInput=false
    var backendName=""
}

final class Mutex<Value>: @unchecked Sendable {
    private var value: Value
    private let mutex = NSLock()
    init(_ initial: Value) { value = initial }
    @discardableResult func edit<T>(_ body: (inout Value) -> T) -> T {
        mutex.lock(); defer { mutex.unlock() }; return body(&value)
    }
    var current: Value { edit { $0 } }
}

// Capture buffers are retained and read-only after submission.
struct InputFrame: @unchecked Sendable {
    let surface: CVPixelBuffer
    let stamp: Double
    let arrival: Double
    let epoch: Int
}

struct Cadence {
    private var baseline = [UInt8]()
    private var lastTime = -1.0
    private var lastAccepted = -1.0
    private var previousRepeat = false
    private var flatSince:Double?
    private(set) var flatSignal=false
    private var slowVotes = 0
    private var fastVotes = 0
    private(set) var slow = false
    private(set) var interval = 1.0/30
    private(set) var cut = false
    private(set) var moving = false

    static func sample(_ image: CVPixelBuffer) -> [UInt8] {
        guard CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess else {return []}
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        guard let p = CVPixelBufferGetBaseAddressOfPlane(image,0)?.assumingMemoryBound(to:UInt8.self) else {return []}
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image,0)
        let wide=Pixel.wide.contains(CVPixelBufferGetPixelFormatType(image))
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        var values = [UInt8](repeating:0,count:96*54)
        for y in 0..<54 {
            let row = p.advanced(by: ((2*y+1)*h/108)*stride)
            for x in 0..<96 { values[y*96+x] = row[((2*x+1)*w/192)*(wide ? 2:1)+(wide ? 1:0)] }
        }
        return values
    }

    // Compare with the last accepted image. Preserve genuine menu updates and
    // stop assuming a fixed 2:1 cadence as soon as normal motion returns.
    mutating func accept(_ values: [UInt8], at time: Double, dedup: Bool) -> Bool {
        let dt = time - lastTime
        lastTime = time
        cut = false
        guard !values.isEmpty, baseline.count==values.count, dt>0, dt<0.125 else {
            self = Cadence(); lastTime=time; lastAccepted=time
            baseline=values; cut=true; return true
        }
        var sum=0, changed=0, minL=255, maxL=0
        for i in values.indices {
            let d=abs(Int(values[i])-Int(baseline[i]))
            minL=min(minL,Int(values[i]));maxL=max(maxL,Int(values[i]))
            sum+=d
            if d>6 { changed+=1 }
        }
        if maxL-minL<=3 {if flatSince==nil {flatSince=time}}
        else {flatSince=nil}
        flatSignal = time-(flatSince ?? time)>1.5
        let mean=Double(sum)/Double(values.count)
        cut = mean > 36 && changed*10 > values.count*7
        let duplicate = mean < 0.85 && changed <= max(2,values.count/300)
        moving = !duplicate && !cut && (mean > 1.2 || changed > values.count/80)
        let gap=time-lastAccepted
        // Periodically refresh a motionless picture so controls still take effect.
        if dedup && duplicate && gap < 0.090 {
            previousRepeat=true; return false
        }
        if !cut && gap<=0.065 {
            let halfRate = gap>0.024 && (previousRepeat || dt>0.024)
            if halfRate {slowVotes+=1; fastVotes=0}
            else {fastVotes+=1; slowVotes=0}
            if slowVotes>=1 { slow=true }
            if fastVotes>=2 { slow=false }
            let nominal = slow ? 1.0/30 : 1.0/60
            interval = abs(gap-nominal)<0.005 ? 0.85*nominal+0.15*gap : nominal
        }
        if gap>0.065 { cut=true }
        previousRepeat=false; baseline=values; lastAccepted=time
        return true
    }
}

struct LoadControl {
    private(set) var tier = 0
    private var strikes=0, stable=0
    private var changed = -10.0
    mutating func report(cost:Double, period:Double, miss:Bool, time:Double) {
        let busy = miss || cost > period * 0.95
        if busy { strikes+=2; stable=0 }
        else {
            strikes=max(0,strikes-1)
            stable = cost < period*0.78 ? stable+1 : 0
        }
        if strikes>=7 && time-changed>0.45 && tier<4 {
            tier+=1; strikes=0; stable=0; changed=time
        } else if stable>=60 && time-changed>3.0 && tier>0 {
            tier-=1; strikes=0; stable=0; changed=time
        }
    }
    func effective(_ base: Options) -> Options {
        var o=base
        if tier>=1 { o.denoise=false; o.sharpen=false; o.tiled=false }
        if tier>=2 { o.multiplier=2 }
        if tier>=3 { o.upscale=false }
        if tier>=4 { o.interpolate=false }
        return o
    }
}

enum FlowError: LocalizedError {
    case reason(String)
    var errorDescription: String? { switch self {case .reason(let text): return text} }
}
