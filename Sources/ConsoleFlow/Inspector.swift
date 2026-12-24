import SwiftUI
import AVFoundation

struct Inspector: View {
    @ObservedObject var model:Studio
    private var tabs:[String] {[L("画质"),L("补帧"),L("色彩"),L("声音"),L("显示")]}
    private let icons=["wand.and.stars","square.stack.3d.up","circle.lefthalf.filled","speaker.wave.2","display"]
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:0){
                ForEach(0..<5,id:\.self){n in
                    Button{model.tab=n}label:{
                        VStack(spacing:6) {
                            Image(systemName:icons[n]).font(.system(size:15))
                            Text(tabs[n]).font(.system(size:12,weight:.medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }.frame(maxWidth:.infinity).frame(height:60)
                        .foregroundStyle(model.tab==n ? Color.ember:Color.ash)
                        .overlay(alignment:.bottom){Rectangle().fill(model.tab==n ? Color.ember:Color.clear).frame(height:2)}
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal,6)
            Rectangle().fill(Color.hair).frame(height:1)
            ScrollView {
                VStack(alignment:.leading,spacing:13){
                    switch model.tab {
                    case 0: quality
                    case 1: frames
                    case 2: color
                    case 3: audio
                    default: monitor
                    }
                }.padding(13)
            }
            Rectangle().fill(Color.hair).frame(height:1)
            HStack(spacing:9) {
                Circle().fill(model.stats.tier>0 ? Color.ember:Color.sea).frame(width:6,height:6)
                Text(model.stats.scale)
                Spacer()
                Text(model.stats.factor>1 ? L("实际 %ld×",model.stats.factor):L("原帧")).monospacedDigit()
            }.font(.system(size:12,weight:.medium)).foregroundStyle(Color.ash).padding(14)
        }.background(Color.tile,in:RoundedRectangle(cornerRadius:12))
    }
    private func box<Content:View>(_ title:String,_ icon:String,@ViewBuilder content:()->Content)->some View {
        VStack(alignment:.leading,spacing:9){
            Label(title,systemImage:icon).font(.system(size:13,weight:.semibold)).foregroundStyle(Color.ember)
            Rectangle().fill(Color.hair).frame(height:1)
            content()
        }.padding(13).frame(maxWidth:.infinity,alignment:.leading)
        .background(Color.layer,in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(Color.hair))
    }
    private func flag(_ title:String,_ binding:Binding<Bool>)->some View {
        Toggle(isOn:binding){Text(title).font(.system(size:13)).frame(maxWidth:.infinity,alignment:.leading)}
            .toggleStyle(.switch).controlSize(.small).frame(minHeight:22)
    }
    private func help(_ text:String)->some View{
        Text(text).font(.system(size:11.5)).foregroundStyle(Color.ash).fixedSize(horizontal:false,vertical:true).lineSpacing(2)
    }
    private func knob(_ title:String,_ value:Binding<Double>,range:ClosedRange<Double> = 0...1) -> some View{
        HStack(spacing:8){
            Text(title).frame(minWidth:54,alignment:.leading)
            Slider(value:value,in:range,step:0.01).controlSize(.small)
            Text("\(Int((value.wrappedValue*100).rounded()))%").monospacedDigit().font(.system(size:12))
                .foregroundStyle(Color.ash).frame(width:44,alignment:.trailing)
        }
    }
    private var resolution:some View {
        Picker(L("目标尺寸"),selection:$model.settings.output){
            Text(L("跟随屏幕")).tag(0);Text(L("原始尺寸")).tag(-1);Text("1080p").tag(1080)
            Text("1440p · 2.5K").tag(1440);Text("2160p · 4K").tag(2160)
        }.pickerStyle(.menu)
    }
    @ViewBuilder private var quality:some View{
        box(L("空间超分辨率"),"square.resize"){
            flag(model.engine.supportsMetalFX ? L("MetalFX 空间超分"):L("Metal 双三次放大"),$model.settings.upscale)
            resolution
            knob(L("超分强度"),$model.settings.strength).disabled(!model.settings.upscale)
            help(L("按目标尺寸放大，强度控制增强画面占比。关闭后使用常规缩放。"))
        }
        box(L("画面细节"),"wand.and.stars"){
            flag(L("自适应锐化"),$model.settings.sharpen)
            knob(L("锐度"),$model.settings.sharpness).disabled(!model.settings.sharpen)
            flag(L("降噪"),$model.settings.denoise)
            knob(L("降噪强度"),$model.settings.noise).disabled(!model.settings.denoise)
        }
        box(L("实时对比"),"rectangle.split.2x1"){
            flag(L("左右对比"),$model.settings.sideBySide)
            help(L("左侧显示原始参考帧，右侧显示增强画面。"))
        }
    }
    @ViewBuilder private var frames:some View {
        box(L("实时补帧"),"square.stack.3d.up"){
            flag(L("实时补帧"),$model.settings.interpolate)
            Picker(L("算法"),selection:$model.settings.backend) {
                ForEach(CodecChoice.allCases,id:\.self){method in Text(method.title).tag(method).disabled(method == .apple && !Interpolator.supportsApple)}
            }.disabled(!model.settings.interpolate)
            Picker(L("倍率"),selection:$model.settings.multiplier){
                Text("2×").tag(2);Text(L("4× 实验")).tag(4)
            }.pickerStyle(.segmented).disabled(!model.settings.interpolate)
            flag(L("自动去除重复帧"),$model.settings.dedup)
            flag(L("原生 60 帧直接显示"),$model.settings.pass60)
            flag(L("高分辨率分块补帧"),$model.settings.tiled)
                .disabled(!Interpolator.supportsApple || [.metal,.predictive].contains(model.settings.backend) || model.stats.hdrInput || model.settings.transfer.hdr || !model.stats.signal.hasPrefix("NV12 ·"))
            help(model.settings.backend == .predictive ? L("原帧到达就显示，随后预测新画面。突然转向时可能出现变形。") : L("低延迟下优先使用 Metal。VideoToolbox 仅支持符合条件的 8 位输入。开启分块时优先使用 VideoToolbox。"))
        }
        box(L("准星与 HUD"),"scope"){
            flag(L("启用保护"),$model.settings.hud)
            Group{
                flag(L("自动识别中心准星"),$model.settings.protectAim)
                flag(L("固定 HUD 自动锁定"),$model.settings.protectHUD)
                flag(L("动态数字和状态条"),$model.settings.protectDynamic)
                flag(L("保护区跳过所有增强"),$model.settings.protectAll)
                flag(L("标出识别结果"),$model.settings.showMask)
            }.disabled(!model.settings.hud)
        }
        box(L("操作响应优先"),"bolt.fill"){
            flag(L("低延迟显示"),$model.settings.lowLatency)
            flag(L("自动降低处理负载"),$model.settings.adaptive)
            help(L("优先送出最新原帧，补帧迟到就跳过。若出现画面撕裂，可关闭低延迟显示以恢复垂直同步。"))
            HStack {Text(L("单次补帧耗时"));Spacer();Text(String(format:"%.1f ms",model.stats.gen)).monospacedDigit().foregroundStyle(Color.ash)}.font(.caption)
        }
    }
    @ViewBuilder private var color:some View {
        box(L("信号与 HDR"),"sun.max.fill"){
            Text(model.stats.signal).font(.system(size:12,weight:.medium)).foregroundStyle(Color.sea)
            if let preferred=model.highMode {
                Button(model.modeID==preferred.id ? L("已选择高位深格式"):L("切换到高位深格式")){
                    model.pickMode(preferred.id)
                }.disabled(model.modeID==preferred.id || model.loading)
                help(preferred.label+L("。10 位本身不代表 HDR，需核对主机信号和色彩标签。"))
            } else if model.camera != nil {
                help(L("所选设备没有报告高位深采集格式。请优先使用 SDR。"))
            }
            Picker(L("输入解释"),selection:$model.settings.transfer){
                ForEach(Transfer.allCases,id:\.self){Text(L($0.rawValue)).tag($0)}
            }
            Picker(L("显示方式"),selection:$model.settings.hdrOutput){
                ForEach(HDRTarget.allCases,id:\.self){Text(L($0.rawValue)).tag($0)}
            }
            Text(L("当前输出  ·  ")+model.stats.colorOutput).font(.callout)
            help(L("自动读取 PQ / HLG 标签。普通屏幕映射到 SDR。仅在确认主机输出 HDR 但驱动漏标时手动指定。8 位输入无法恢复原始 10 位数据。"))
            if model.source=="hdr" {help(L("底部灰阶从左到右为 0、100、203 和 1000 尼特参考块。"))}
        }
        box(L("色彩调整"),"circle.lefthalf.filled"){
            flag(L("启用调色"),$model.settings.grade)
            Group {
                knob(L("亮度"),$model.settings.brightness,range: -0.4...0.4)
                knob(L("对比度"),$model.settings.contrast,range:0.4...1.8)
                knob(L("饱和度"),$model.settings.saturation,range:0...2)
                knob(L("冷暖"),$model.settings.warmth,range: -1...1)
            }.disabled(!model.settings.grade)
            Button(L("恢复标准色彩")){
                model.settings.brightness=0;model.settings.contrast=1;model.settings.saturation=1;model.settings.warmth=0
            }
        }

    }
    @ViewBuilder private var audio:some View {
        box(L("采集卡声音"),"speaker.wave.2"){
            Picker(L("音频源"),selection:$model.audioID){
                Text(L("请选择外部音频")).tag("")
                ForEach(model.sounds,id:\.uniqueID){s in Text(Capture.displayName(s,within:model.sounds)).tag(s.uniqueID)}
            }.disabled(model.monitor)
            flag(L("本机监听"),Binding(get:{model.monitor},set:{model.listen($0)})).disabled(!model.live || model.audioID.isEmpty)
            knob(L("音量"),$model.settings.volume)
            help(model.live ? L("声音直接送往系统输出。监听只使用所选外接音频输入。"):L("开始采集后可开启声音监听。测试信号不含音频。"))
        }
    }
    @ViewBuilder private var monitor:some View {
        box(L("显示设置"),"display"){
            Picker(L("界面语言"),selection:$model.language) {
                ForEach(InterfaceLanguage.allCases,id:\.self){option in Text(option.name).tag(option)}
            }
            resolution
            flag(L("低延迟显示"),$model.settings.lowLatency)
            flag(L("全屏性能信息"),$model.settings.osd)
            Text(model.screenLabel).foregroundStyle(Color.ash)
            Button(L("进入全屏  ⌘F")){model.onFullscreen?()}
            help(L("按 Esc 返回。画面保持宽高比，目标尺寸独立于采集格式。"))
        }
        box(L("自动测速"),"speedometer"){
            Button(L("测试当前输入并推荐组合")){model.runTest()}
                .disabled(model.loading || model.source=="off")
            if let report=model.lastReport {
                Button(L("查看上次结果")){model.report=report}
            }
            help(L("在当前采集格式下比较各组合。请保持游戏画面运动，测试后恢复原设置。"))
        }
        box(L("实时处理顺序"),"point.3.connected.trianglepath.dotted"){
            Text(L("采集  ›  去重  ›  补帧  ›  放大  ›  合成"))
            Text(model.stats.signal).font(.caption).foregroundStyle(Color.sea)
            help(L("保护信息取自原帧。全屏信息依次显示采集、去重、实际显示帧率。"))
            Text(model.stats.path+"  ·  "+model.stats.scale).foregroundStyle(Color.sea)
        }
        box(L("兼容性"),"cpu"){
            Text(model.engine.physicalGPU)
            help((model.engine.supportsMetalFX ? L("MetalFX 可用"):L("使用 Metal 双三次放大"))+" · "+(Interpolator.supportsApple ? L("支持 VT 和 Metal 补帧"):L("使用 Metal 运动估计")))
            Button(L("导出兼容性报告…")){model.exportCompatibility()}
            help(L("只保存设备规格和运行数字，便于反馈问题。"))
        }
        box(L("快捷键"),"command"){
            Text(L("⌘T　自动测速\n⌘0　原画 / 恢复增强\n⌘U　超分开关\n⌘G　补帧开关\n⌘H　隐藏窗口\n⌘S　保存画面\n⌘F　全屏预览")).lineSpacing(6).foregroundStyle(Color.ash)
        }
    }
}
