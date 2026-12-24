import Foundation
import CoreVideo
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest=CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else {throw FlowError.reason(L("无法保存截图"))}
    CGImageDestinationAddImage(dest,image,nil)
    if !CGImageDestinationFinalize(dest){throw FlowError.reason(L("截图写入失败"))}
}

enum Checks {
    static func run() throws {
        func verify(_ passed:Bool,_ text:String)throws{
            guard passed else {throw FlowError.reason("检查失败 · "+text)}
            print("PASS",text)
        }
        try Translations.check()
        try VideoChecks.negotiation()
        try VideoChecks.color()
        var compatibility=Options(); compatibility.lowLatency=false
        let json=try JSONEncoder().encode(compatibility)
        let restored=try JSONDecoder().decode(Options.self,from:json)
        let older=try JSONDecoder().decode(Options.self,from:JSONEncoder().encode(Options()))
        try verify(!restored.lowLatency && older.lowLatency,"延迟选项保存和旧配置兼容")
        let plans=Profile.choices(Options(),source:.qhd,hz:120)
        let sixty=Profile.choices(Options(),source:.qhd,hz:60)
        try verify(plans.contains{$0.id=="quad"} && !sixty.contains{$0.id=="quad"},"仅高刷新屏幕参加四倍测试")
        func pretend(_ id:String, _ ms:Double, staticScene:Bool=false, drop:Int=0, downgraded:Bool=false) -> ProfileResult {
            let profile=plans.first{$0.id==id}!
            var rec=ProfileSample(start:0)
            rec.raw=180;rec.accepted=profile.options.interpolate ? 90:180
            rec.moving=staticScene ? 0:90;rec.usedScale=profile.options.upscale
            rec.lost=drop;rec.didFallback=downgraded
            for n in 0..<180{
                rec.displayed(seconds:ms/1000,synthetic:profile.options.interpolate && n%2==1,timestamp:Double(n)/60)
            }
            return ProfileResult(profile,sample:rec,end:3,hz:120)
        }
        let rows=[pretend("current",2,staticScene:true),pretend("raw",8),pretend("sr",11),
                  pretend("motion",28),pretend("both",34),pretend("quad",1,downgraded:true),pretend("tiles",4,drop:29)]
        let demo=PerformanceReport(rows:rows,source:"模拟",screen:"测试",simulated:true,reason:nil)
        try verify(demo.fastest?.id=="raw" && demo.smooth?.id=="motion" && demo.fourK?.id=="both","推荐兼顾响应、补帧和 4K")
        try verify(demo.valid.count==4 && rows[0].rejection != nil && rows[5].rejection != nil && rows[6].rejection != nil,"排除静止、丢帧和降档组合")
        try verify(pretend("motion",10,drop:12).rejection==L("丢帧较多"),"补帧数量不会掩盖原帧丢失")
        let cancelled=PerformanceReport(rows:rows,source:"模拟",screen:"测试",simulated:true,reason:"中断")
        try verify(cancelled.picks.isEmpty,"中断后不推荐未完成的结果")
        var c=Cadence(),n=0
        for i in 0..<120 {
            if c.accept([UInt8](repeating:UInt8(i/2*3),count:128),at:Double(i)/60,dedup:true){n+=1}
        }
        try verify(n==60 && c.slow,"60 Hz 重复信号 → 30 个不同画面/秒")
        for i in 120..<180 {
            if c.accept([UInt8](repeating:UInt8(i),count:128),at:Double(i)/60,dedup:true){n+=1}
        }
        try verify(n==120 && !c.slow,"原生 60 帧菜单无误删")
        var pure=Cadence()
        for i in 0..<130 { _=pure.accept([UInt8](repeating:16,count:128),at:Double(i)/60,dedup:true) }
        try verify(pure.flatSignal,"纯色输入提示")
        _=pure.accept([0,10,80,227]+[UInt8](repeating:90,count:124),at:130.0/60,dedup:true)
        try verify(!pure.flatSignal,"信号恢复清除提示")
        var load=LoadControl()
        for i in 0..<150 {load.report(cost:0.08,period:1/30,miss:true,time:Double(i)/30)}
        try verify(load.tier==4 && !load.effective(Options()).interpolate,"持续超时降至原帧")
        for i in 150..<850 {load.report(cost:0.003,period:1/30,miss:false,time:Double(i)/30)}
        try verify(load.tier==0 && !load.effective(.passthrough).interpolate,"恢复不改写用户设置")
        let gpu=try Graphics(offline:true), ai=try Interpolator(scaler:gpu), pool=try PixelPool(.qhd)
        let a=try pool.take(),b=try pool.take()
        try gpu.makePattern(a,at:1)
        try gpu.makePattern(b,at:1.0+1.0/30)
        var o=Options();o.output=2160
        try gpu.render(a,reference:a,generated:false,clear:true,arrival:clockTime(),options:o,screen:.uhd)
        let raw=gpu.readback()
        try verify(raw.count==3840*2160*4 && Set(raw.prefix(16000)).count>12 && gpu.usedScaler,"1440p → 4K 空间放大纹理输出")
        for (factor,tiled) in [(2,false),(4,false),(2,true)] {
            var times=[Double](), draw=[Double]()
            for i in 0..<12 {
                let start=clockTime()
                let mids=try ai.interpolate(a,b,factor:factor,tiles:tiled,time:Double(i+1)/30,interval:1/30)
                let middle=clockTime()
                times.append((middle-start)*1000)
                guard mids.count==factor-1 else {throw FlowError.reason("倍率错误")}
                for m in mids {
                    if try !gpu.render(m,reference:a,generated:true,clear:false,arrival:middle,options:o,screen:.uhd){throw FlowError.reason("缺少补帧输出")}
                }
                try gpu.render(b,reference:b,generated:false,clear:false,arrival:middle,options:o,screen:.uhd)
                draw.append((clockTime()-start)*1000)
            }
            print("BENCH",factor,"x",ai.label,"median ms",times.sorted()[6],"serial pair incl. 4K median ms",draw.sorted()[6])
        }
        var off=Options.passthrough
        for sr in [false,true] {for fg in [false,true] {
            off.upscale=sr;off.interpolate=fg;off.output=2160
            let v=try gpu.render(a,reference:a,generated:false,clear:true,arrival:clockTime(),options:off,screen:.uhd)
            try verify(v && gpu.usedScaler==sr,"超分 \(sr) / 补帧 \(fg) 独立")
        }}
        o.output=1440;o.showMask=true
        for _ in 0..<6{try gpu.render(a,reference:a,generated:false,clear:false,arrival:clockTime(),options:o,screen:.qhd)}
        let mask=gpu.readback()
        o.showMask=false
        try gpu.render(a,reference:a,generated:false,clear:false,arrival:clockTime(),options:o,screen:.qhd)
        let normal=gpu.readback()
        func changed(_ x:Int,_ y:Int,_ w:Int,_ h:Int)->Int {
            var count=0
            for j in y..<y+h {for i in x..<x+w {let idx=(j*2560+i)*4
                if abs(Int(mask[idx+2])-Int(normal[idx+2]))>20 {count+=1}
            }}
            return count
        }
        try verify(changed(1250,690,60,60)>20,"准星自动识别")
        try verify(changed(72,950,540,404)>100,"小地图边线识别")
        try verify(changed(960,370,500,180)==0,"游戏中心附近非目标画面未被整块覆盖")
        let pipeline=try Engine(offline:true)
        pipeline.options.edit{$0.output=2160}
        pipeline.setScreen(.uhd,hz:60)
        try pipeline.demo(native:false)
        defer {pipeline.reset()}
        var report=Stats()
        for _ in 0..<4 {
            Thread.sleep(forTimeInterval:1.0)
            report=pipeline.poll()
            print(String(format:"4K offscreen: signal %.1f, unique %.1f, output %.1f, generated %.1f, skipped %d",report.input,report.content,report.output,report.generated,report.missed))
        }
        try verify(report.outputSize == .uhd && report.input>0 && report.generated>0 && report.content<report.input,"合成信号、自动去重、插帧与 4K 输出")
        pipeline.options.edit{$0.backend = .predictive}
        _=pipeline.poll()
        Thread.sleep(forTimeInterval:1.6)
        let predicting=pipeline.poll()
        try verify(predicting.generated>0 && predicting.output>predicting.content && predicting.backendName==L("Metal · 预测"),"预测模式正常显示原帧与补帧")
        pipeline.options.edit{$0.interpolate=false;$0.output=1440;$0.upscale=false}
        try pipeline.demo(native:true)
        Thread.sleep(forTimeInterval:1.5)
        let native=pipeline.poll()
        try verify(native.generated==0 && native.outputSize == .qhd && native.output>1,"原生信号与关闭增强")
        print("All checks complete")
    }
}
