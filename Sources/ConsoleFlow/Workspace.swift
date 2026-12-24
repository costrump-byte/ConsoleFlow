import SwiftUI
import AVFoundation
import QuartzCore

extension Color {
    static let ink=Color(red:0.047,green:0.05,blue:0.061)
    static let tile=Color(red:0.090,green:0.095,blue:0.112)
    static let layer=Color(red:0.119,green:0.125,blue:0.146)
    static let ember=Color(red:1.0,green:0.545,blue:0.263)
    static let sea=Color(red:0.275,green:0.86,blue:0.697)
    static let ash=Color(red:0.664,green:0.686,blue:0.733)
    static let hair=Color.white.opacity(0.085)
}

final class PreviewHost:NSView {
    let metal=CAMetalLayer()
    weak var studio:Studio?
    var contentAspect=16.0/9 {didSet{if abs(oldValue-contentAspect)>0.0001 {needsLayout=true}}}
    init(_ studio:Studio) {
        self.studio=studio
        super.init(frame:.zero)
        wantsLayer=true
        layer?.backgroundColor=NSColor.black.cgColor
        layer?.addSublayer(metal)
        studio.engine.attach(metal)
    }
    required init?(coder:NSCoder){fatalError()}
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            for note in [NSWindow.didChangeScreenNotification,NSWindow.didChangeBackingPropertiesNotification] {
                NotificationCenter.default.addObserver(self,selector:#selector(reflow),name:note,object:window)
            }
            NotificationCenter.default.addObserver(self,selector:#selector(reflow),name:NSApplication.didChangeScreenParametersNotification,object:nil)
            reflow()
        }
    }
    @objc func reflow(){
        guard let s=window?.screen else{return}
        let size=s.convertRectToBacking(s.frame).size
        let w=Int(size.width),h=Int(size.height),hz=Double(s.maximumFramesPerSecond)
        metal.contentsScale=s.backingScaleFactor
        studio?.engine.setScreen(Size(w:w,h:h),hz:hz)
        DispatchQueue.main.async { [weak studio] in studio?.screenLabel="\(w) × \(h)  ·  \(Int(hz)) Hz" }
    }
    override func layout(){
        super.layout()
        let aspect=contentAspect, w=min(bounds.width,bounds.height*aspect),h=w/aspect
        CATransaction.begin();CATransaction.setDisableActions(true)
        metal.frame=CGRect(x:(bounds.width-w)/2,y:(bounds.height-h)/2,width:w,height:h)
        CATransaction.commit()
    }
    override func mouseDown(with event:NSEvent){if event.clickCount==2 {studio?.onFullscreen?()}}
}

struct VideoSurface:NSViewRepresentable {
    let studio:Studio
    let output:Size
    func makeNSView(context:Context)->PreviewHost {PreviewHost(studio)}
    func updateNSView(_ view:PreviewHost,context:Context){
        let size=output
        view.contentAspect=Double(size.w)/Double(max(1,size.h))
    }
}

private struct StudioButton:ButtonStyle{
    var accent=false
    func makeBody(configuration:Configuration)->some View {
        configuration.label.font(.system(size:13,weight:.medium))
            .foregroundStyle(accent ? Color.ink:Color.white)
            .padding(.horizontal,12).frame(height:32)
            .background(accent ? Color.ember:Color.layer,in:RoundedRectangle(cornerRadius:8))
            .overlay(RoundedRectangle(cornerRadius:8).stroke(Color.hair))
            .opacity(configuration.isPressed ? 0.68:1)
    }
}

struct ConsoleView:View {
    @ObservedObject var model:Studio
    var body:some View {
        VStack(spacing:0) {
            if !model.immersive {
                header.id(Translations.locale.identifier).disabled(model.testing)
                Rectangle().fill(Color.hair).frame(height:1)
            }
            HStack(alignment:.top,spacing:model.immersive ? 0:14){
                VStack(spacing:model.immersive ? 0:12) {
                    if !model.immersive {inputBar.id(Translations.locale.identifier).disabled(model.testing)}
                    preview
                    if !model.immersive {performance}
                }
                if let test=model.trial {RunPanel(model:model,run:test).frame(width:334)}
                else if !model.immersive {Inspector(model:model).id(Translations.locale.identifier).frame(width:334)}
            }.padding(model.immersive ? 0:14)
            if !model.immersive {footer}
        }
        .background(model.immersive ? Color.black:Color.ink)
        .foregroundStyle(Color.white)
        .tint(.ember)
        .font(.system(size:13))
        .preferredColorScheme(.dark)
        .environment(\.locale,Translations.locale)
        .sheet(item:$model.report) { report in
            ResultsView(model:model,report:report)
        }
        .sheet(isPresented:$model.savingPreset) {
            VStack(alignment:.leading,spacing:16) {
                Text(L("保存当前预设")).font(.headline)
                TextField(L("预设名称"),text:$model.presetName)
                    .textFieldStyle(.roundedBorder).onSubmit {model.savePreset()}
                if model.presets[model.presetName] != nil {Text(L("同名预设将被更新")).foregroundStyle(Color.ember)}
                HStack {
                    Spacer()
                    Button(L("取消")){model.savingPreset=false}.keyboardShortcut(.cancelAction)
                    Button(L("保存")){model.savePreset()}.keyboardShortcut(.defaultAction)
                        .disabled(model.presetName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }.padding(24).frame(width:320).preferredColorScheme(.dark)
        }
    }

    private var header:some View {
        HStack(spacing:9) {
            HStack(spacing:8){
                Image(systemName:"square.3.layers.3d").font(.system(size:21,weight:.bold)).foregroundStyle(Color.ember)
                Text("ConsoleFlow").font(.system(size:20,weight:.bold,design:.rounded)).tracking(-0.3)
            }
            Text(L("专业")).font(.system(size:11,weight:.medium)).foregroundStyle(Color.ember)
                .padding(.horizontal,7).padding(.vertical,3).background(Color.ember.opacity(0.12),in:Capsule())
            Spacer()
            Menu {
                ForEach(InterfaceLanguage.allCases,id:\.self){lang in
                    Button{model.language=lang}label:{
                        if model.language==lang {Label(lang.name,systemImage:"checkmark")}else{Text(lang.name)}
                    }
                }
            }label:{Image(systemName:"globe")}.menuStyle(.borderlessButton).fixedSize().help(L("界面语言"))
            Menu {
                Button(L("30 帧游戏 · 60 Hz 重复信号")){model.demo()}
                Button(L("60 帧原生信号")){model.demo(true)}
                Button(L("10 位 HDR10 · PQ 测试图")){model.demo(hdr:true)}
                Divider()
                Button(L("停止预览")){model.stop()}
            }label:{Label(L("测试信号"),systemImage:"waveform.path.ecg")}.menuStyle(.borderlessButton).fixedSize()
            Divider().frame(height:20)
            Menu {
                Button(L("推荐设置")){model.apply(Options())}
                Button(L("原画直显")){model.apply(.passthrough)}
                if !model.presets.isEmpty {
                    Divider()
                    ForEach(model.presets.keys.sorted(),id:\.self){key in
                        Button(key){if let p=model.presets[key]{model.apply(p)}}
                    }
                    Menu(L("删除预设")){
                        ForEach(model.presets.keys.sorted(),id:\.self){key in
                            Button(key){model.presets.removeValue(forKey:key);model.storePresets()}
                        }
                    }
                }
                Divider()
                Button(L("另存为预设…")){model.savingPreset=true}
            }label:{Label(L("预设"),systemImage:"slider.horizontal.3")}.menuStyle(.borderlessButton).fixedSize()
            Button{model.runTest()}label:{Label(L("自动测速"),systemImage:"speedometer")}
                .buttonStyle(StudioButton()).disabled(model.loading || model.source=="off").help(L("比较延迟与帧率，再选择合适的组合  ⌘T"))
            Button{model.bypass()}label:{Label(L("原画"),systemImage:"eye")}.buttonStyle(StudioButton()).help(L("暂时关闭增强或恢复  ⌘0"))
            Button{model.takePicture()}label:{Image(systemName:"camera")}.buttonStyle(StudioButton()).help(L("保存当前画面  ⌘S"))
            Button{model.onFullscreen?()}label:{Image(systemName:"arrow.up.left.and.arrow.down.right")}.buttonStyle(StudioButton()).help(L("全屏预览  ⌘F"))
        }.padding(.horizontal,15).frame(height:56).background(Color.tile).lineLimit(1).minimumScaleFactor(0.82)
    }
    private var cameraPicker:some View {
        Picker(L("采集设备"),selection:Binding(get:{model.cameraID},set:{model.selectDevice($0)})){
            if model.cameras.isEmpty {Text(L("未检测到采集卡")).tag("")}
            ForEach(model.cameras,id:\.uniqueID){d in Text(Capture.displayName(d,within:model.cameras)).tag(d.uniqueID)}
        }.labelsHidden().help(L("选择外部采集卡")).disabled(model.loading)
    }
    private var modePicker:some View {
        Picker(L("采集格式"),selection:Binding(get:{model.modeID},set:{model.pickMode($0)})){
            Text(L("系统默认 · 兼容模式")).tag("system")
            ForEach(model.modes){ m in Text(m.label).tag(m.id)}
        }.labelsHidden().help(L("分辨率 · 每秒帧数 · 系统像素格式 · 格式编号")).disabled(model.loading)
    }
    private var inputBar:some View {
        HStack(spacing:10) {
            Image(systemName:"cable.connector").font(.system(size:16)).foregroundStyle(Color.ash)
            cameraPicker.frame(minWidth:108,idealWidth:164,maxWidth:224)
            modePicker.frame(minWidth:208,maxWidth:360)
            Button {model.refresh()}label:{Image(systemName:"arrow.clockwise").frame(width:24,height:26)}
                .buttonStyle(.plain).help(L("重新检测设备"))
            Spacer(minLength:0)
            Button{ if model.live {model.stop()} else {model.begin()} }label:{
                Label(model.live ? L("停止采集") : model.loading ? L("连接中…") : L("开始采集"),systemImage:model.live ? "stop.fill":"play.fill")
            }.buttonStyle(StudioButton(accent:!model.live)).disabled(model.loading)
        }.padding(.horizontal,12).frame(height:53).background(Color.tile,in:RoundedRectangle(cornerRadius:12))
    }
    private var preview:some View {
        ZStack {
            VideoSurface(studio:model,output:model.stats.outputSize).frame(maxWidth:.infinity,maxHeight:.infinity)
            if model.source=="off" || model.waiting {
                ZStack {
                    Color.black
                    VStack(spacing:12){
                        Image(systemName:"rectangle.dashed").font(.system(size:32)).foregroundStyle(Color.ash)
                        Text(model.loading ? L("正在连接采集卡…") : (model.waiting ? L("等待视频信号") : L("预览已停止"))).font(.headline)
                        Text(model.waiting ? L("请检查 HDMI 输入、采集卡连接和设备占用") : L("选择采集卡，或从顶部菜单打开测试信号")).foregroundStyle(Color.ash)
                    }
                }
            }
            if model.settings.osd {
                VStack{HStack{Text(String(format:"  %.0f → %.0f → %.0f fps    GPU %.1f ms  ",model.stats.input,model.stats.content,model.stats.output,model.stats.gpu))
                    .font(.system(size:12,weight:.medium,design:.monospaced)).padding(5).background(.black.opacity(0.68),in:Capsule())
                    Spacer()};Spacer()}.padding(12).allowsHitTesting(false)
            }
            if model.stats.flatSignal && model.live && model.problem.isEmpty && model.message.isEmpty {
                VStack{Spacer()
                    Label(L("持续收到纯色画面，请检查主机和 HDMI 信号"),systemImage:"cable.connector")
                        .padding(11).background(.black.opacity(0.8),in:RoundedRectangle(cornerRadius:10))
                }.padding(20).allowsHitTesting(false)
            }
            if !model.message.isEmpty || !model.problem.isEmpty || !model.stats.message.isEmpty{
                VStack{Spacer()
                    Text(!model.problem.isEmpty ? model.problem:(!model.message.isEmpty ? model.message:model.stats.message))
                        .font(.system(size:13,weight:.medium)).padding(12)
                        .background(.black.opacity(0.82),in:RoundedRectangle(cornerRadius:10))
                }.padding(22).allowsHitTesting(false)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .clipShape(RoundedRectangle(cornerRadius:model.immersive ? 0:12))
        .overlay(RoundedRectangle(cornerRadius:model.immersive ? 0:12).stroke(model.immersive ? .clear:Color.hair).allowsHitTesting(false))
    }
    private func metric(_ title:String,_ value:String,_ unit:String,_ color:Color = .white)->some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.system(size:12)).foregroundStyle(Color.ash)
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text(value).font(.system(size:23,weight:.semibold,design:.rounded)).monospacedDigit().foregroundStyle(color)
                Text(unit).font(.system(size:11)).foregroundStyle(Color.ash)
            }.lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var performance:some View {
        let s=model.stats
        return VStack(alignment:.leading,spacing:12) {
            HStack(spacing:9) {
                Circle().fill(model.source=="off" ? Color.ash:(model.live ? Color.sea:Color.ember)).frame(width:7,height:7)
                Text(model.title).fontWeight(.medium).lineLimit(1)
                Text(s.inputSize.text).foregroundStyle(Color.ash)
                Image(systemName:"arrow.right").foregroundStyle(Color.ash)
                Text(s.outputSize.text).foregroundStyle(Color.ash)
                Spacer()
                Text(s.tier>0 ? L("自动降载 · %ld 级",s.tier) : s.path).foregroundStyle(s.tier>0 ? Color.ember:Color.sea)
            }.lineLimit(1).minimumScaleFactor(0.8)
            Rectangle().fill(Color.hair).frame(height:1)
            HStack(spacing:12) {
                metric(L("采集信号"),String(format:"%.1f",s.input),"fps")
                metric(L("去重后"),String(format:"%.1f",s.content),"fps")
                metric(L("实际显示"),String(format:"%.1f",s.output),"fps",.ember)
                metric(L("GPU 耗时"),String(format:"%.2f",s.gpu),"ms")
                metric(L("预览延迟"),String(format:"%.1f",s.delay),"ms",.sea)
                    .help(L("应用收到原帧至屏幕显示的估算时间，不包含主机和采集卡内部延迟"))
            }
            HStack(spacing:13){
                Text(L("生成 %ld fps",Int(s.generated.rounded())))
                Text(L("去重 %ld",s.duplicates))
                Text(L("跳过补帧 %ld",s.missed))
                Text(L("原帧丢失 %ld",s.lost))
                Spacer()
                Text(L("渲染占时 %ld%%",Int(s.load))).help(L("渲染命令的 GPU 用时占采样时长的比例，不含插帧模型与其他程序"))
                ProgressView(value:s.load,total:100).frame(width:74).tint(.sea)
            }.font(.system(size:11)).foregroundStyle(Color.ash).lineLimit(1).minimumScaleFactor(0.8)
        }.padding(16).background(Color.tile,in:RoundedRectangle(cornerRadius:12))
    }
    private var footer:some View {
        HStack(spacing:10){
            Image(systemName:"cpu")
            Text(model.engine.physicalGPU)
            Text("·")
            Text(model.screenLabel)
            Text("·")
            Text(model.stats.colorOutput).foregroundStyle(Color.sea)
            Spacer()
            Text(L("⌘0  原画"))
            Text(L("⌘G  补帧"))
            Text(L("⌘U  超分"))
            Text(L("⌘F  全屏"))
        }.font(.system(size:11,weight:.medium)).foregroundStyle(Color.ash)
            .padding(.horizontal,18).frame(height:32).background(Color.tile)
    }
}
