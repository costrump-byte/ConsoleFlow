import Foundation

// Performance runs keep only timing/count data. No images, audio or source
// identifiers are stored. Only the actual capture callback -> original drawable
// interval is included in the latency distribution.
struct ProfileSample {
    let start:Double
    var raw=0, moving=0, accepted=0, skipped=0, lost=0
    var rendered=0, generated=0, countedGPU=0
    var originalDelays=[Double](),intervals=[Double]()
    var lastShow:Double?, gpuMilliseconds=0.0
    var didFallback=false, failed=false, usedScale=false, flat=false
    init(start:Double=clockTime()) {self.start=start}
    mutating func displayed(seconds:Double, synthetic:Bool, timestamp:Double){
        rendered+=1
        if synthetic {generated+=1}
        else if seconds>0 && seconds.isFinite {originalDelays.append(seconds*1000)}
        if let last=lastShow,timestamp>last {intervals.append((timestamp-last)*1000)}
        lastShow=max(lastShow ?? 0,timestamp)
    }
    mutating func renderedGPU(seconds:Double) {
        gpuMilliseconds+=seconds*1000;countedGPU+=1
    }
}

struct Profile:Identifiable {
    let id:String
    let name:String
    let options:Options
    var target:String {
        let size:String
        switch options.output {
        case 2160:size="4K"
        case 1440:size="1440p"
        case 1080:size="1080p"
        case -1:size=L("原尺寸")
        default:size=L("跟随屏幕")
        }
        let scale=options.upscale && options.strength>0 ? L("空间放大"):L("常规")
        let kind=options.backend == .predictive ? L(" 预测"):options.tiled ? L(" 分块"):options.backend == .apple ? " VT":options.backend == .metal ? " Metal":""
        let fg=options.interpolate ? "\(options.multiplier)×"+kind:L("不补帧")
        return "\(size) · \(fg) · \(scale)"
    }
    var summary:String {
        let latency=options.lowLatency ? L("低延迟"):L("垂直同步")
        let repeatMode=options.dedup ? L("去重开"):L("去重关")
        let strength=options.upscale ? L(" · 强度 ")+String(Int((options.strength*100).rounded()))+"%":""
        return latency+" · "+repeatMode+strength
    }
    static func choices(_ saved:Options, source:Size, hz:Double, canTile:Bool=true)->[Profile] {
        // Start with the user's own setup. The other profiles have explicit,
        // comparable render settings and retain the user's audio and HUD choices.
        var current=saved
        current.sideBySide=false;current.showMask=false
        var rows=[Profile(id:"current",name:L("当前设置"),options:current)]
        func append(_ id:String,_ name:String,_ opt:Options) {
            if !rows.contains(where:{$0.options==opt}) {rows.append(Profile(id:id,name:name,options:opt))}
        }
        var raw=current
        raw.output = -1;raw.lowLatency=true
        raw.interpolate=false;raw.dedup=false;raw.upscale=false
        raw.sharpen=false;raw.denoise=false;raw.grade=false;raw.tiled=false
        raw.multiplier=2;raw.pass60=true
        append("raw",L("低延迟直显"),raw)
        var motion=raw
        motion.backend = .metal;motion.interpolate=true;motion.dedup=true
        append("motion",L("原尺寸补帧"),motion)
        var combined=motion
        if source.w<3840 && source.h<2160 {
            var sr=raw
            sr.output=2160;sr.upscale=true
            if sr.strength<0.01 {sr.strength=0.8}
            append("sr",L("4K 超分"),sr)
            combined=sr;combined.dedup=true;combined.interpolate=true
            append("both",L("4K 超分和补帧"),combined)
        }
        if canTile {
            var motionVT=motion;motionVT.backend = .apple
            append("motion-vt",L("VT 原尺寸补帧"),motionVT)
            if combined.upscale {
                var combinedVT=combined;combinedVT.backend = .apple
                append("both-vt",L("4K + VT 补帧"),combinedVT)
            }
        }
        if source.w>=2496 && canTile {
            var detail=motion;detail.tiled=true;detail.backend = .apple
            append("tiles",L("高清分块补帧"),detail)
        }
        var predictive=motion;predictive.backend = .predictive
        append("predict",L("原帧优先（实验）"),predictive)
        if combined.upscale {
            var widePredict=combined;widePredict.backend = .predictive
            append("predict-4k",L("4K 预测补帧"),widePredict)
        }
        if hz>=115 {
            var fast=motion;fast.multiplier=4;fast.pass60=false
            append("quad",L("高刷实验"),fast)
            if canTile {
                fast.backend = .apple
                append("quad-vt",L("VT 高刷"),fast)
            }
        }
        return rows
    }
}

struct ProfileResult:Identifiable {
    let profile:Profile
    let sample:ProfileSample
    let seconds:Double, hz:Double
    var id:String {profile.id}
    var input:Double {Double(sample.raw)/seconds}
    var content:Double {Double(sample.accepted)/seconds}
    var output:Double {Double(sample.rendered)/seconds}
    var generated:Double {Double(sample.generated)/seconds}
    var loss:Double {Double(sample.lost+sample.skipped)/Double(max(1,sample.raw+sample.generated+sample.skipped))}
    var gpu:Double {sample.gpuMilliseconds/Double(max(1,sample.countedGPU))}
    let median:Double, p95:Double, p95Interval:Double
    init(_ profile:Profile, sample:ProfileSample, end:Double=clockTime(), hz:Double) {
        self.profile=profile;self.sample=sample;self.hz=hz
        seconds=max(0.01,end-sample.start)
        let sorted=sample.originalDelays.sorted()
        func quantile(_ list:[Double],_ p:Double)->Double {
            guard !list.isEmpty else {return 0}
            return list[max(0,Int(ceil(Double(list.count)*p))-1)]
        }
        median=quantile(sorted,0.50);p95=quantile(sorted,0.95)
        p95Interval=quantile(sample.intervals.sorted(),0.95)
    }
    var rejection:String? {
        guard seconds>1.0, input>8, !sample.flat else {return L("无有效信号")}
        guard !sample.failed else {return L("处理出错")}
        guard sample.moving>=max(8,Int(seconds*7)) else {return L("运动不足")}
        guard sample.originalDelays.count>=10,median>0 else {return L("未确认送显")}
        guard !sample.didFallback else {return L("发生降档")}
        let o=profile.options
        if o.upscale && o.output==2160 && !sample.usedScale {return L("未启用超分")}
        if o.interpolate {
            if generated < max(4,content*0.25) { return L("未持续补帧") }
            if profile.id.hasPrefix("quad") && output<min(hz,120)*0.87 {return L("未达高刷")}
            let target=min(hz, min(120,content*Double(o.multiplier)))
            if output < 0.88*target {return L("未达倍率")}
        }
        // Extra generated frames must not hide the loss of real frames.
        let realLoss=Double(sample.lost)/Double(max(1,sample.raw))
        if content < 8 || output < 0.87*min(content,hz) || loss>0.055 || realLoss>0.055 {return L("丢帧较多")}
        if p95Interval>max(48,2400/max(1,output)) {return L("间隔波动")}
        return nil
    }
    // Low-tail latency matters for reaction time. Do not grant a speed bonus
    // for missing frames. P95 and long presentation gaps penalize jitter.
    var cost:Double {
        0.6*median+0.4*p95 + loss*230 + max(0,p95Interval-1000/max(1,output))*0.30
    }
}

struct PerformanceReport:Identifiable {
    let id=UUID()
    let rows:[ProfileResult]
    let source:String
    let screen:String
    let simulated:Bool
    let reason:String?
    var valid:[ProfileResult] {reason == nil ? rows.filter{$0.rejection==nil}:[]}
    var fastest:ProfileResult? {valid.min{$0.cost<$1.cost}}
    var smooth:ProfileResult? {
        valid.filter{$0.profile.options.interpolate && $0.generated>=8 && $0.output>=min(53,0.87*$0.hz)}
            .min{$0.cost<$1.cost}
    }
    var fourK:ProfileResult? {
        let pool=valid.filter{$0.profile.options.output==2160 && $0.sample.usedScale}
        return pool.filter{$0.profile.options.interpolate}.min{$0.cost<$1.cost} ?? pool.min{$0.cost<$1.cost}
    }
    var picks:[(String,ProfileResult)] {
        var used=Set<String>()
        var list=[(String,ProfileResult)]()
        for (name,opt) in [(L("延迟优先"),fastest),(L("补帧优选"),smooth),(L("4K 优选"),fourK)] {
            if let row=opt,used.insert(row.id).inserted {list.append((name,row))}
        }
        return list
    }
}

struct PerformanceRun {
    let candidates:[Profile]
    let saved:Options
    let source:String
    let size:Size
    let screen:Size
    let hz:Double
    let simulated:Bool
    var rows=[ProfileResult]()
    var began=clockTime()
    var sampling=false
    var phaseDuration:Double {sampling ? 3.2:1.3}
    var current:Profile {candidates[rows.count]}
    var progress:Double {
        let ratio=min(1,max(0,(clockTime()-began)/phaseDuration))
        return (Double(rows.count)+(sampling ? 0.3+0.7*ratio:0.3*ratio))/Double(candidates.count)
    }
}
