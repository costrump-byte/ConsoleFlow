import AppKit
@preconcurrency import CoreVideo
import QuartzCore

struct Telemetry {
    var epoch=0
    var stats=Stats()
    var sample:ProfileSample?
    var raw=0, unique=0, shown=0, synthetic=0, duplicates=0
    var skipped=0 {didSet{if skipped>oldValue{sample?.skipped+=skipped-oldValue}}}
    var drops=0 {didSet{if drops>oldValue{sample?.lost+=drops-oldValue}}}
    var gpuSeconds=0.0, sampleTime=clockTime()
    var missedSlot=false
    mutating func poll() -> Stats {
        let t=clockTime(),dt=t-sampleTime
        guard dt>0.85 else {return stats}
        stats.input=Double(raw)/dt;stats.content=Double(unique)/dt
        stats.output=Double(shown)/dt;stats.generated=Double(synthetic)/dt
        stats.duplicates=duplicates;stats.missed=skipped;stats.lost=drops
        stats.load=min(100,100*gpuSeconds/dt)
        raw=0;unique=0;shown=0;synthetic=0;duplicates=0;skipped=0;drops=0
        gpuSeconds=0;sampleTime=t
        return stats
    }
}

final class Engine {
    private let work=DispatchQueue(label:"flow.process",qos:.userInteractive)
    private let drawing=DispatchQueue(label:"flow.draw",qos:.userInteractive)
    private let gpu: Graphics
    private let offlineTesting:Bool
    // Keep model compilation/inference off the capture and presentation paths.
    // There is never more than one outstanding inference request.
    private let inference=DispatchQueue(label:"flow.inference",qos:.userInteractive)
    private let available=DispatchSemaphore(value:1)
    private var ai: Interpolator?  // inference queue only
    private var aiEpoch = -1
    private struct Mailbox {var latest: InputFrame?; var busy=false;var epoch=0}
    private let mail=Mutex(Mailbox())
    private let info=Mutex(Telemetry())
    private let screen=Mutex((Size.qhd,60.0))
    let dynamicRange=Mutex(DisplayRange())
    var supportsMetalFX:Bool {gpu.allowsScale}
    let options=Mutex(Options())
    private var previous:InputFrame?
    private var cadence=Cadence(),load=LoadControl()
    private var lastEpoch = -1, drawEpoch = -1
    private var lastPresentedStamp = -1.0
    private var lastDrawnReal = -Double.infinity
    private let predictionToken=Mutex<UInt64>(0)
    private let predictionMiss=Mutex(false)
    private var lastConfig=Options()
    private var workEstimate=0.009
    // Bounded permits include scheduled and waiting callbacks, not just GPU
    // command buffers. A minimised window must never retain a video backlog.
    private let pendingDraws=DispatchSemaphore(value:4)
    private var tick:DispatchSourceTimer?
    private let demoQueue=DispatchQueue(label:"flow.pattern",qos:.userInitiated)
    private var demoGraphics:Graphics?
    private var demoPool:PixelPool?
    var physicalGPU:String {gpu.device.name}

    init(offline:Bool=false)throws{
        offlineTesting=offline
        gpu=try Graphics(offline:offline)
        let metrics=info
        gpu.onShown={delay,synth,at,epoch in
            metrics.edit{ t in
                guard t.epoch==epoch else{return}
                t.shown+=1;t.sample?.displayed(seconds:delay,synthetic:synth,timestamp:at)
                if synth {t.synthetic+=1}
                else {t.stats.delay=t.stats.delay==0 ? delay*1000: t.stats.delay*0.86+delay*140}
            }
        }
        gpu.onGPU={duration,_,_,epoch in
            metrics.edit{ t in
                guard t.epoch==epoch else{return}
                t.stats.gpu=t.stats.gpu*0.86+duration*140
                t.gpuSeconds+=duration;t.sample?.renderedGPU(seconds:duration)
            }
        }
        gpu.onError={msg,epoch in metrics.edit{guard $0.epoch==epoch else{return};$0.stats.message=msg;$0.sample?.failed=true}}
        gpu.onDiscard={synth,epoch in metrics.edit{guard $0.epoch==epoch else{return};if synth {$0.skipped+=1} else {$0.drops+=1}}}
    }
    var display:(Size,Double) {screen.current}
    var inputState:Stats {info.edit{$0.stats}}
    func startSample() { info.edit{$0.sample=ProfileSample()} }
    func finishSample()->ProfileSample? {info.edit{t in defer{t.sample=nil};return t.sample}}
    func snapshot(_ callback:@escaping(CGImage?)->Void){gpu.snapshot(callback)}
    func poll()->Stats {info.edit{$0.poll()}}
    func attach(_ layer:CAMetalLayer) {
        layer.device=gpu.device;layer.framebufferOnly=false;layer.pixelFormat = .bgra8Unorm
        layer.maximumDrawableCount=3;layer.displaySyncEnabled = !options.current.lowLatency
        layer.isOpaque=true
        layer.presentsWithTransaction=false;layer.allowsNextDrawableTimeout=true
        layer.contentsGravity = .resizeAspect
        layer.colorspace=CGColorSpace(name:CGColorSpace.sRGB)
        drawing.async { self.gpu.preview=layer;self.gpu.reset() }
    }
    func setScreen(_ size:Size,hz:Double){screen.edit{$0=(size,max(24,hz))}}
    func dropped(){info.edit{$0.drops+=1}}
    @discardableResult func reset()->Int {
        tick?.cancel();tick=nil
        predictionToken.edit{$0 &+= 1};predictionMiss.edit{$0=false}
        let next=mail.edit{ box->Int in box.latest=nil;box.epoch+=1;return box.epoch }
        info.edit{$0=Telemetry(epoch:next)}
        inference.async { [weak self] in self?.ai?.reset() }
        work.async { [weak self] in self?.previous=nil }
        return next
    }
    func demo(native:Bool,hdr:Bool=false) throws {
        let id=reset()
        if demoGraphics==nil {demoGraphics=try Graphics(offline:true)}
        let type=hdr ? p010:nv12
        let dim:Size=ProcessInfo.processInfo.physicalMemory<=8*1024*1024*1024 && !offlineTesting ? .fhd:.qhd
        if demoPool?.format != type || demoPool?.size != dim {demoPool=try PixelPool(dim,format:type)}
        guard let generator=demoGraphics,let pool=demoPool else{return}
        let timer=DispatchSource.makeTimerSource(queue:demoQueue)
        let origin=clockTime()
        var last:CVPixelBuffer?, counter=0
        timer.schedule(deadline:.now(),repeating:.nanoseconds(16_666_667),leeway:.microseconds(250))
        timer.setEventHandler{ [weak self] in
            guard let self else {return}
            autoreleasepool{
                do {
                    if counter%2==0 || native || last==nil {
                        let fresh=try pool.take()
                        try generator.makePattern(fresh,at:Float(counter)/60)
                        last=fresh
                    }
                    if let last {self.submit(last,stamp:origin+Double(counter)/60,epoch:id)}
                    counter+=1
                } catch {self.info.edit{$0.stats.message=error.localizedDescription}}
            }
        }
        tick=timer;timer.resume()
    }

    // A single slot between the capture callback and processing. Overload
    // replaces stale work instead of growing the preview delay.
    func submit(_ image:CVPixelBuffer, stamp:Double, epoch:Int, capturedAt:Double?=nil) {
        let now=capturedAt ?? clockTime()
        let needsWorker=mail.edit{box->Bool in
            guard box.epoch==epoch else{return false}
            info.edit{ t in
                t.raw+=1;t.sample?.raw+=1;t.stats.lastInput=now;t.stats.inputSize=Size(image)
                if box.latest != nil {t.drops+=1}
            }
            box.latest=InputFrame(surface:image,stamp:stamp.isFinite ? stamp:now,arrival:now,epoch:epoch)
            guard !box.busy else {return false}
            box.busy=true;return true
        }
        if needsWorker {work.async{[weak self] in self?.drain()}}
    }
    private func drain(){
        while let frame=mail.edit({box->InputFrame? in
            defer{box.latest=nil}
            if box.latest==nil{box.busy=false}
            return box.latest
        }) { autoreleasepool { process(frame) } }
    }
    private func compute(_ a:InputFrame, _ b:InputFrame, factor:Int, tiles:Bool,
                         gap:Double, deadline:Double,metal:Bool) throws -> [CVPixelBuffer] {
        guard clockTime()<deadline, available.wait(timeout:.now()) == .success else {return []}
        let done=DispatchSemaphore(value:0)
        let result=Mutex<Result<[CVPixelBuffer],Error>?>(nil)
        inference.async { [self] in
            let r=Result { () throws -> [CVPixelBuffer] in
                if ai==nil {ai=try Interpolator(scaler:gpu)}
                guard let ai else{return []}
                if aiEpoch != b.epoch {ai.reset();aiEpoch=b.epoch}
                let result=try ai.interpolate(a.surface,b.surface,factor:factor,tiles:tiles,time:b.stamp,interval:gap,forceMetal:metal)
                info.edit{if $0.epoch==b.epoch {$0.stats.backendName=ai.label}}
                return result
            }
            result.edit{$0=r};available.signal();done.signal()
        }
        let left=deadline-clockTime()
        guard left>0,done.wait(timeout:.now()+left) == .success else {return []}
        return try result.current?.get() ?? []
    }
    // The real frame has already been queued. The inference worker is
    // single-flight, no waiting from the capture or presentation queues.
    private func predict(_ a:InputFrame, _ b:InputFrame, factor:Int, gap:Double, opts:Options, screen:Size, token:UInt64){
        guard available.wait(timeout:.now()) == .success else {
            predictionMiss.edit{$0=true};info.edit{$0.skipped+=factor-1};return
        }
        let job=DispatchWorkItem{ [self] in
            defer {available.signal()}
            guard predictionToken.current==token else{return}
            do {
                let begin=clockTime()
                if ai==nil {ai=try Interpolator(scaler:gpu)}
                guard let ai else{return}
                if aiEpoch != b.epoch {ai.reset();aiEpoch=b.epoch}
                let frames=try ai.interpolate(a.surface,b.surface,factor:factor,tiles:false,time:b.stamp,
                                              interval:gap,forceMetal:true,predict:true)
                let spacing=gap/Double(factor)
                let finished=clockTime()
                guard predictionToken.current==token else{return}
                let gpuTime=info.edit{t->Double in
                    guard t.epoch==b.epoch else{return 0}
                    t.stats.gen=(finished-begin)*1000;t.stats.backendName=ai.label
                    return t.stats.gpu*0.001
                }
                for (i,image) in frames.enumerated(){
                    let due=b.arrival+Double(i+1)*spacing
                    let tolerance=max(0.002,spacing*0.43)
                    // Keep the next original's GPU slot free.
                    if finished>due+tolerance || max(finished,due)+gpuTime>b.arrival+gap {
                        info.edit{if $0.epoch==b.epoch {$0.skipped+=1}}
                        predictionMiss.edit{$0=true};continue
                    }
                    schedule(image:image,ref:b.surface,source:b,stamp:b.stamp,due:due,tolerance:tolerance,
                             generated:true,clear:false,opts:opts,screen:screen,prediction:token)
                }
            }catch{
                predictionMiss.edit{$0=true}
                info.edit{t in
                    guard t.epoch==b.epoch else{return}
                    t.stats.message=error.localizedDescription;t.sample?.failed=true;t.skipped+=factor-1
                }
            }
        }
        inference.async(execute:job)
    }
    private func process(_ f:InputFrame) {
        let settings=options.current
        let (screenSize,hz)=screen.current
        let input=Size(f.surface)
        let signal=Signal(f.surface)
        if lastEpoch != f.epoch || previous.map({Size($0.surface) != input || $0.stamp>=f.stamp || Signal($0.surface) != signal})==true {
            lastEpoch=f.epoch; previous=nil;cadence=Cadence();load=LoadControl()
            workEstimate=0.009
        }
        if settings != lastConfig {
            if settings.dedup != lastConfig.dedup {cadence=Cadence();previous=nil}
            load=LoadControl();lastConfig=settings
        }
        let o=settings.adaptive ? load.effective(settings):settings
        let start=clockTime()
        guard cadence.accept(Cadence.sample(f.surface),at:f.stamp,dedup:o.dedup) else {
            info.edit{$0.duplicates+=1};return
        }
        info.edit{
            $0.unique+=1;$0.stats.flatSignal=cadence.flatSignal
            $0.stats.signal=signal.title;$0.stats.hdrInput=signal.transfer.hdr
            $0.sample?.accepted+=1
            if cadence.moving {$0.sample?.moving+=1}
            if cadence.flatSignal {$0.sample?.flat=true}
        }
        let gap=f.stamp-(previous?.stamp ?? f.stamp)
        let expected=max(1.0/240,min(gap,0.05))
        var multiplier=1
        if o.interpolate && !cadence.cut && previous != nil && gap>0.007 && gap<=0.060
            && (!o.pass60 || gap>0.023) {
            if o.multiplier>=4 && hz*expected>=3.85 {multiplier=4}
            else if hz*expected>=1.87 {multiplier=2}
        }
        var mids=[CVPixelBuffer](),errorText="",expired=false
        let token=predictionToken.edit{$0 &+= 1;return $0}
        let predicting=o.backend == .predictive && multiplier>1
        let preferMetal=o.backend == .metal || (o.backend == .automatic && o.lowLatency && !o.tiled) || signal.format != nv12 || signal.effective(o).hdr || !Interpolator.supportsApple
        let useTiles=o.tiled && input.w>=2496 && multiplier==2 && !preferMetal
        if predicting, let a=previous {
            // Latest known pixels first, even if the GPU is out of budget.
            schedule(image:f.surface,ref:f.surface,source:f,stamp:f.stamp,due:f.arrival,tolerance:0,
                     generated:false,clear:false,opts:o,screen:screenSize)
            predict(a,f,factor:multiplier,gap:expected,opts:o,screen:screenSize,token:token)
        } else if let a=previous,multiplier>1 {
            do {
                let budget=o.lowLatency ? min(0.027,0.81*expected):min(0.045,0.95*expected)
                mids=try compute(a,f,factor:multiplier,tiles:useTiles,gap:gap,deadline:f.arrival+budget,metal:preferMetal)
                if mids.isEmpty {expired=true;info.edit{$0.skipped+=multiplier-1}}
            } catch {
                errorText=error.localizedDescription
                expired=true
            }
        }
        guard mail.edit({$0.epoch==f.epoch}) else{return}
        let elapsed=clockTime()-start
        let vid=info.edit{ t->(Double,Bool) in
            defer { t.missedSlot=false }
            return (t.stats.gpu*0.001,t.missedSlot)
        }
        var delivery=f.arrival
        let generationTime = multiplier>1 ? elapsed:0
        if let a=previous,!mids.isEmpty {
            let now=clockTime()
            let maxAge=min(0.045,expected*1.13)
            let step=expected/Double(multiplier)
            if multiplier==4 && now-f.arrival>step*1.6 {
                // A late 4× frame should never replace a newer real image.
                mids=[mids[1]];multiplier=2;expired=true
                info.edit{$0.skipped+=2}
            }
            let spacing=expected/Double(multiplier)
            let first=o.lowLatency ? now : max(now,f.arrival+min(spacing*0.9,workEstimate))
            // At high refresh a real frame can occupy the following refresh
            // instead of sitting behind a full 60 Hz output slot.
            let stepOut = o.lowLatency && hz>=110 && multiplier==2
                ? min(spacing,max(1/hz,spacing*0.72)) : spacing
            delivery=min(f.arrival+maxAge,first+Double(mids.count)*stepOut)
            if delivery-now < spacing*0.55 || now-f.arrival>expected*0.91 {
                info.edit{$0.skipped+=mids.count};mids.removeAll()
                expired=true;delivery=now
            } else {
                let spacing2=(delivery-first)/Double(mids.count)
                for (j,mid) in mids.enumerated(){
                    schedule(image:mid,ref:a.surface,source:f,stamp:a.stamp+Double(j+1)*spacing,
                             due:first+Double(j)*spacing2,tolerance:max(0.003,spacing2*0.65),
                             generated:true,clear:false,opts:o,screen:screenSize)
                }
            }
            workEstimate=workEstimate*0.85+min(0.023,elapsed+0.0015)*0.15
        }
        if !predicting {
            schedule(image:f.surface,ref:f.surface,source:f,stamp:f.stamp,due:delivery,tolerance:0,
                     generated:false,clear:cadence.cut,opts:o,screen:screenSize)
        }
        if predictionMiss.edit({flag in defer{flag=false};return flag}) && predicting {expired=true}
        let cost=elapsed+Double(predicting ? multiplier:1+mids.count)*vid.0
        let tier=load.tier
        if settings.adaptive {
            load.report(cost:cost,period:cadence.cut ? 1.0/30:expected,miss:expired || vid.1,time:f.arrival)
        }
        info.edit{t in
            if !predicting {t.stats.gen=generationTime*1000}
            t.stats.tier=tier
            t.stats.factor=predicting ? multiplier:mids.count+1;t.stats.screenHz=hz
            t.stats.path = predicting ? L("Metal · 预测"):!mids.isEmpty ? t.stats.backendName:
              (o.interpolate && !cadence.cut ? (expired ? L("超时直显"):L("原帧直显")):L("原帧直显"))
            if !errorText.isEmpty {t.sample?.failed=true}
            if o != settings {t.sample?.didFallback=true}
            t.stats.message=errorText
        }
        previous=f
    }
    private func schedule(image:CVPixelBuffer,ref:CVPixelBuffer,source:InputFrame,stamp:Double,due:Double,
                          tolerance:Double,generated:Bool,clear:Bool,opts:Options,screen:Size,prediction:UInt64?=nil) {
        guard pendingDraws.wait(timeout:.now()) == .success else {
            info.edit { t in if generated {t.skipped+=1} else {t.drops+=1}; t.missedSlot=true }
            return
        }
        let permits=pendingDraws
        let job = DispatchWorkItem { [weak self] in
            defer {permits.signal()}
            guard let self, self.mail.edit({$0.epoch==source.epoch}) else{return}
            if self.drawEpoch != source.epoch {
                self.drawEpoch=source.epoch;self.lastPresentedStamp = -1;self.lastDrawnReal = -Double.infinity;self.gpu.reset()
            }
            let now=clockTime()
            // A speculative frame never advances the real timeline. Invalidate
            // it as soon as a new unique frame arrives, even with irregular PTS.
            let inOrder:Bool
            if let prediction {
                inOrder=self.predictionToken.current==prediction && self.lastDrawnReal==source.stamp &&
                    self.options.current.backend == .predictive && self.options.current.interpolate
            } else {inOrder=stamp>self.lastPresentedStamp}
            guard inOrder, !generated || now<=due+tolerance else {
                self.info.edit{t in if generated {t.skipped+=1;t.missedSlot=true} else {t.drops+=1}}
                return
            }
            let staleAfter = opts.lowLatency ? 0.018 : 0.040
            if !generated && now-due>staleAfter && now-self.info.edit({$0.stats.lastInput})<staleAfter {
                self.dropped();return
            }
            autoreleasepool {
                do {
                    self.gpu.displayRange=self.dynamicRange.current
                    if try self.gpu.render(image,reference:ref,generated:generated,clear:clear,
                                            arrival:source.arrival,options:opts,screen:screen,epoch:source.epoch) {
                        if prediction==nil {self.lastPresentedStamp=stamp}
                        if !generated {self.lastDrawnReal=source.stamp}
                        self.info.edit{
                            guard $0.epoch==source.epoch else{return}
                            $0.stats.outputSize=self.gpu.outputSize;$0.stats.scale=self.gpu.outputLabel
                            $0.stats.colorOutput=self.gpu.colorLabel
                            if !generated && self.gpu.usedScaler {$0.sample?.usedScale=true}
                        }
                    } else {
                        self.info.edit{t in if generated {t.skipped+=1} else {t.drops+=1};t.missedSlot=true}
                    }
                }catch{ self.info.edit{$0.stats.message=error.localizedDescription;$0.sample?.failed=true} }
            }
        }
        let delta=due-clockTime()
        if delta>0.0002 {drawing.asyncAfter(deadline:.now()+delta,execute:job)}
        else {drawing.async(execute:job)}
    }
}
