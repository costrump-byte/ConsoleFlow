import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import QuartzCore

final class Studio:ObservableObject {
    let engine:Engine,card=Capture()
    @Published var settings:Options {
        didSet {
            engine.options.edit{$0=settings}
            if oldValue.volume != settings.volume{card.volume(settings.volume)}
            if previousOptions==nil,let data=try? JSONEncoder().encode(settings){UserDefaults.standard.set(data,forKey:"settings-v1")}
        }
    }
    @Published var stats=Stats()
    @Published var language=Translations.saved {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey:Translations.preference)
            applyLanguage()
        }
    }
    var updateMenus:(()->Void)?
    private func applyLanguage() {
        Translations.use(language)
        if testing {cancelTest(silent:true)}
        report=nil;lastReport=nil;message=""
        updateMenus?()
        objectWillChange.send()
    }
    @Published private(set) var trial:PerformanceRun?
    @Published var report:PerformanceReport?
    @Published private(set) var lastReport:PerformanceReport?
    private var performanceTimer:Timer?
    var testing:Bool {trial != nil}
    @Published var cameras=[AVCaptureDevice]()
    @Published var sounds=[AVCaptureDevice]()
    @Published var modes=[CaptureMode]()
    private var choicesByDevice=[String:String]()
    @Published var cameraID=""; @Published var audioID=""; @Published var modeID=""
    @Published var monitor=false
    @Published var tab=1; @Published var immersive=false; @Published var source="demo"; @Published var loading=false
    @Published var message=""; @Published var problem=""; @Published var presets=[String:Options]()
    @Published var presetName=""; @Published var savingPreset=false
    @Published var screenLabel=L("跟随窗口")
    weak var window:NSWindow?
    var onFullscreen:(()->Void)?
    private var poller:Timer?,toastID=0,generation=0
    private var observing=[NSObjectProtocol]()
    private var started=0.0
    private var previousOptions:Options?
    var camera:AVCaptureDevice? {cameras.first{$0.uniqueID==cameraID}}
    var mode:CaptureMode? {modes.first{$0.id==modeID}}
    var live:Bool {source=="live"}
    var title:String {
        switch source {
        case "live":return camera?.localizedName ?? L("采集卡")
        case "hdr":return L("模拟 · HDR10")
        case "demo60":return L("模拟 · 原生 60 帧")
        case "demo":return L("模拟 · 30 帧游戏")
        default:return L("已停止")
        }
    }
    var waiting:Bool {live && clockTime()-max(stats.lastInput,started)>2}
    init(engine:Engine){
        self.engine=engine
        settings=UserDefaults.standard.data(forKey:"settings-v1").flatMap{try? JSONDecoder().decode(Options.self,from:$0)} ?? Options()
        engine.options.edit{$0=settings}
        presets=UserDefaults.standard.data(forKey:"presets-v1").flatMap{try? JSONDecoder().decode([String:Options].self,from:$0)} ?? [:]
        card.status={ [weak self] msg in self?.problem=msg }
        refresh()
        observing.append(NotificationCenter.default.addObserver(forName:NSLocale.currentLocaleDidChangeNotification,object:nil,queue:.main){ [weak self] _ in
            guard let self, self.language == .system else {return}
            self.applyLanguage()
        })
        for event in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observing.append(NotificationCenter.default.addObserver(forName:event,object:nil,queue:.main){[weak self] _ in
                guard let self else{return}
                let old=self.cameraID
                self.refresh()
                if (self.live || self.loading) && !self.cameras.contains(where:{$0.uniqueID==old}) {
                    self.stop();self.problem=L("采集卡已断开，连接后请重新开始。")
                }
            })
        }
    }
    func start(){
        poller=Timer.scheduledTimer(withTimeInterval:0.33,repeats:true){[weak self] _ in
            guard let self else{return}
            self.stats=self.engine.poll()
            if let screen=self.window?.screen {
                let potential=Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
                let current=Double(screen.maximumExtendedDynamicRangeColorComponentValue)
                self.engine.dynamicRange.edit{$0=DisplayRange(possible:potential,current:current)}
            }
        }
        demo()
    }
    func refresh(){
        cameras=Capture.videoDevices();sounds=Capture.audioDevices()
        if monitor && !sounds.contains(where:{$0.uniqueID==audioID}) {listen(false)}
        if !cameras.contains(where:{$0.uniqueID==cameraID}) {
            cameraID=cameras.first?.uniqueID ?? ""
            modeID=choicesByDevice[cameraID] ?? ""
        }
        reloadModes()
        if !sounds.contains(where:{$0.uniqueID==audioID}){
            audioID=(sounds.first{$0.localizedName=="USB3 Digital Audio"} ?? (sounds.count==1 ? sounds.first:nil))?.uniqueID ?? ""
        }
    }
    func reloadModes(){
        modes=CaptureMode.list(camera)
        if modeID != "system" && !modes.contains(where:{$0.id==modeID}) {
            let economical=ProcessInfo.processInfo.physicalMemory<=8*1024*1024*1024 || !Interpolator.supportsApple
            let fhd=modes.first{$0.size == .fhd && abs($0.fps-60)<0.1}
            modeID=(economical ? fhd?.id:nil) ?? modes.first?.id ?? "system"
        }
    }
    func selectDevice(_ id:String){
        if live {stop()}
        choicesByDevice[cameraID]=modeID
        cameraID=id;modeID=choicesByDevice[id] ?? "";reloadModes()
    }
    func pickMode(_ id:String){
        guard id != modeID else{return}
        modeID=id;choicesByDevice[cameraID]=id
        if live {begin()}
    }
    var highMode:CaptureMode? {CaptureMode.bestHighDepth(modes,matching:mode)}
    func shutdown(){cancelTest(silent:true);poller?.invalidate();engine.reset();card.stop();observing.forEach{NotificationCenter.default.removeObserver($0)}}
    func stop(){
        cancelTest(silent:true);report=nil;lastReport=nil
        generation+=1;loading=false;source="off";monitor=false
        engine.reset();card.stop();stats=Stats();problem=""
    }
    func demo(_ native:Bool=false,hdr:Bool=false) {
        stop()
        do {try engine.demo(native:native,hdr:hdr);source=hdr ? "hdr":native ? "demo60":"demo"; started=clockTime()}
        catch {problem=error.localizedDescription}
    }
    func begin(){
        guard let camera,mode != nil || modeID=="system" else {refresh();toast(L("请选择已连接的外部采集设备"));return}
        let mode=self.mode
        stop();loading=true
        let ticket=generation
        func open(_ allowed:Bool){
            guard ticket==generation else{return}
            guard allowed else { loading=false;problem=L("未获相机权限。请前往「系统设置 › 隐私与安全性 › 相机」允许 ConsoleFlow。");return}
            let epoch=engine.reset()
            let reader=VideoReader{[weak engine] image,pts,arrived in engine?.submit(image,stamp:pts,epoch:epoch,capturedAt:arrived)}
            reader.onDrop={[weak engine] in engine?.dropped()}
            reader.invalid={[weak self] text in
                DispatchQueue.main.async{if self?.generation==ticket {self?.problem=text}}
            }
            card.start(camera,mode:mode,reader:reader){ [weak self] error in
                DispatchQueue.main.async {
                    guard let self,self.generation==ticket else{return}
                    self.loading=false
                    if let error {self.problem=error;return}
                    self.source="live";self.started=clockTime()
                    self.toast(L("已连接  ·  ")+(mode?.label ?? L("系统默认")))
                }
            }
        }
        if AVCaptureDevice.authorizationStatus(for:.video) == .authorized {open(true)}
        else {AVCaptureDevice.requestAccess(for:.video){ok in DispatchQueue.main.async {open(ok)}}}
    }
    func listen(_ enable:Bool) {
        guard live else {toast(L("请先开始采集"));return}
        let ticket=generation
        guard enable else {monitor=false;card.audio(device:nil,volume:0){_ in};return}
        guard let item=sounds.first(where:{$0.uniqueID==audioID}) else {toast(L("请选择采集卡音频"));return}
        AVCaptureDevice.requestAccess(for:.audio){[weak self] ok in DispatchQueue.main.async{
            guard let self,self.generation==ticket else{return}
            guard ok else {self.toast(L("请在系统设置中允许麦克风访问"));return}
            self.card.audio(device:item,volume:self.settings.volume){ error in
                DispatchQueue.main.async {
                    guard self.generation==ticket else{return}
                    if let error {self.toast(error)}
                    self.monitor=error==nil
                }
            }
        }}
    }
    func toast(_ text:String){
        toastID+=1;let id=toastID;message=text
        DispatchQueue.main.asyncAfter(deadline:.now()+2.8){[weak self] in if let self,self.toastID==id{self.message=""}}
    }
    func savePreset(){
        let name=presetName.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else{return}
        presets[name]=settings;storePresets();presetName="";savingPreset=false;toast(L("已保存预设 · ")+name)
    }
    func storePresets(){
        if let d=try? JSONEncoder().encode(presets){UserDefaults.standard.set(d,forKey:"presets-v1")}
    }
    func runTest() {
        guard !testing,!loading,source != "off" else {return}
        let stats=engine.inputState
        guard clockTime()-stats.lastInput<1 && stats.lastInput>0 && !stats.flatSignal else {
            report=PerformanceReport(rows:[],source:title,screen:screenLabel,simulated:!live,
                reason:L("没有连续的有效画面。请检查 HDMI 信号，或选择测试信号后再试。"))
            return
        }
        let (screen,hz)=engine.display
        let choices=Profile.choices(settings,source:stats.inputSize,hz:hz,canTile:Interpolator.supportsApple && !stats.hdrInput && !settings.transfer.hdr && stats.signal.hasPrefix("NV12 ·"))
        let sourceLabel=title+" · "+(live ? (mode?.label ?? stats.inputSize.text) : stats.inputSize.text)
        let run=PerformanceRun(candidates:choices,saved:settings,source:sourceLabel,size:stats.inputSize,
                               screen:screen,hz:hz,simulated:!live)
        report=nil;lastReport=nil
        trial=run
        engine.options.edit{$0=run.current.options}
        let timer=Timer(timeInterval:0.15,repeats:true) { [weak self] _ in self?.advanceTest() }
        performanceTimer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    private func advanceTest(){
        guard var test=trial else{return}
        let (dimensions,hz)=engine.display
        let stats=engine.inputState
        if test.screen != dimensions || abs(test.hz-hz)>0.5 || test.size != stats.inputSize {
            finishTest(test,L("分辨率或刷新率发生变化，请在目标屏幕上重新测速。"));return
        }
        if !problem.isEmpty || clockTime()-stats.lastInput>1.4 || stats.flatSignal {
            finishTest(test,L("输入中断或持续为纯色。请检查信号，再播放运动画面。"));return
        }
        if window?.isMiniaturized==true || window?.occlusionState.contains(.visible)==false {
            finishTest(test,L("预览窗口不可见，无法准确统计显示时间。请保持窗口可见后重试。"));return
        }
        let time=clockTime()
        if time-test.began >= test.phaseDuration {
            if test.sampling {
                guard let sample=engine.finishSample() else {
                    finishTest(test,L("测速被中断，请重试。"));return
                }
                let result=ProfileResult(test.current,sample:sample,end:time,hz:test.hz)
                test.rows.append(result)
                if result.rejection==L("运动不足") && test.rows.count==1 {
                    finishTest(test,L("画面变化太少。请持续移动视角或播放动态场景，再进行测速。"));return
                }
                if test.rows.count==test.candidates.count {finishTest(test,nil);return}
                test.sampling=false
                engine.options.edit{$0=test.current.options}
            } else {
                engine.startSample();test.sampling=true
            }
            test.began=time
        }
        trial=test
    }
    private func finishTest(_ test:PerformanceRun, _ reason:String?) {
        cancelTest(silent:true)
        let result=PerformanceReport(rows:test.rows,source:test.source,screen:screenLabel,simulated:test.simulated,reason:reason)
        lastReport=result;report=result
    }
    func cancelTest(silent:Bool=false){
        guard let test=trial else{return}
        performanceTimer?.invalidate();performanceTimer=nil
        _=engine.finishSample()
        engine.options.edit{$0=test.saved}
        trial=nil
        if !silent{toast(L("已取消测速，原设置已恢复"))}
    }
    func useRecommendation(_ result:ProfileResult){
        guard let report,report.valid.contains(where:{$0.id==result.id}),!testing,
              report.screen==screenLabel else {self.report=nil;toast(L("运行环境已改变，请重新测速"));return}
        var chosen=result.profile.options
        chosen.volume=settings.volume;chosen.osd=settings.osd
        apply(chosen)
        self.report=nil
        toast(L("已应用 · ")+result.profile.name)
    }
    func bypass(){
        if let previousOptions {self.previousOptions=nil;settings=previousOptions;toast(L("已恢复增强"));return}
        previousOptions=settings
        var base=Options.passthrough;base.volume=settings.volume
        base.transfer=settings.transfer;base.hdrOutput=settings.hdrOutput
        base.lowLatency=settings.lowLatency
        settings=base;toast(L("直接显示原画 · 再按 ⌘0 恢复"))
    }
    func apply(_ opt:Options){previousOptions=nil;settings=opt}
    func takePicture(){
        guard source != "off",!waiting else {toast(L("当前没有可用画面"));return}
        let name="ConsoleFlow-"+ISO8601DateFormatter().string(from:Date()).replacingOccurrences(of:":",with:"-")
        engine.snapshot{[weak self] image in DispatchQueue.main.async{
            guard let self,let image else {self?.toast(L("截图失败"));return}
            let panel=NSSavePanel();panel.nameFieldStringValue=name+".png";panel.allowedContentTypes=[.png]
            panel.begin{response in
                if response == .OK,let url=panel.url {
                    do{try writePNG(image,to:url);self.toast(L("已保存截图"))}
                    catch{self.toast(error.localizedDescription)}
                }
            }
        }}
    }
}
