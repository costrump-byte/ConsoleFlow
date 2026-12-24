import SwiftUI

struct RunPanel:View {
    @ObservedObject var model:Studio
    let run:PerformanceRun
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Label(L("自动测速"),systemImage:"speedometer").foregroundStyle(Color.ember)
                    .font(.system(size:17,weight:.semibold))
                Spacer()
                Text("\(run.rows.count+1) / \(run.candidates.count)").monospacedDigit().foregroundStyle(Color.ash)
            }
            ProgressView(value:run.progress,total:1).tint(Color.ember)
            VStack(alignment:.leading,spacing:6){
                Text(run.current.name).font(.system(size:19,weight:.semibold))
                Text(run.current.target).font(.system(size:12)).foregroundStyle(Color.ash)
                HStack{
                    Circle().fill(run.sampling ? Color.sea:Color.ember).frame(width:7,height:7)
                    Text(run.sampling ? L("采集中"):L("预热中"))
                    Spacer()
                    Text(L("剩余约 %ld 秒",max(1,Int(ceil((1-run.progress)*Double(run.candidates.count)*4.6))))).monospacedDigit()
                }.padding(.top,6).font(.callout)
            }.padding(14).background(Color.layer,in:RoundedRectangle(cornerRadius:11))
            ScrollView {
            VStack(alignment:.leading,spacing:12){
            ForEach(run.candidates.indices,id:\.self){i in
                let done=i<run.rows.count
                let active=i==run.rows.count
                HStack(spacing:8) {
                    Image(systemName:done ? "checkmark.circle.fill" : (active ? "waveform":"circle"))
                        .foregroundStyle(done ? Color.sea:(active ? Color.ember:Color.ash)).frame(width:16)
                    Text(run.candidates[i].name)
                    Spacer()
                    if done {
                        let row=run.rows[i]
                        Text(row.rejection ?? String(format:"%.1f ms",row.median)).monospacedDigit().foregroundStyle(Color.ash)
                    }
                }.font(.system(size:12.5))
            }
            }}
            Text(run.simulated ? L("正在测试内置模拟信号。结果只代表这段测试画面。") : L("请保持当前游戏画面运动，不要切换输入或遮挡预览窗口。"))
                .font(.callout).foregroundStyle(Color.ash).fixedSize(horizontal:false,vertical:true)
            Button {model.cancelTest()} label: {
                Text(L("取消并恢复设置   Esc")).frame(maxWidth:.infinity)
            }.controlSize(.large)
        }.padding(18).background(Color.tile,in:RoundedRectangle(cornerRadius:12))
    }
}

struct ResultsView:View {
    @ObservedObject var model:Studio
    let report:PerformanceReport
    private func value(_ v:Double)->String {v>0 ? String(format:"%.1f",v):"—"}
    private func column(_ label:String,_ width:CGFloat)->some View {
        Text(label).monospacedDigit().frame(width:width,alignment:.trailing)
    }
    private func recommendation(_ label:String,_ row:ProfileResult)->some View {
        VStack(alignment:.leading,spacing:8){
            HStack(spacing:6){
                Image(systemName:label==L("延迟优先") ? "bolt.fill":(label==L("补帧优选") ? "square.stack.3d.up":"display"))
                Text(label)
            }.foregroundStyle(label==L("延迟优先") ? Color.ember:Color.sea).font(.system(size:13,weight:.semibold))
            Text(row.profile.name).font(.system(size:17,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.80)
            Text(row.profile.target).foregroundStyle(Color.ash).font(.system(size:11.5)).lineLimit(1).minimumScaleFactor(0.8)
            Text(row.profile.summary).foregroundStyle(Color.ash).font(.system(size:11.5)).lineLimit(1).minimumScaleFactor(0.8)
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text(value(row.median)).font(.system(size:23,weight:.semibold,design:.rounded))
                Text("ms").foregroundStyle(Color.ash).font(.caption)
                Spacer()
                Text(value(row.output)+" fps").font(.system(size:13,weight:.medium)).foregroundStyle(Color.sea)
            }.monospacedDigit()
            Button(L("应用此组合")){model.useRecommendation(row)}.controlSize(.regular)
                .accessibilityLabel(L("应用")+label+" · "+row.profile.name)
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.layer,in:RoundedRectangle(cornerRadius:12))
    }
    private func data(_ row:ProfileResult)->some View {
        HStack(spacing:9) {
            Text(row.profile.name).frame(width:123,alignment:.leading)
            column(value(row.input),53)
            column(value(row.output),55)
            column(value(row.generated),48)
            column(value(row.median),62)
            column(value(row.p95),60)
            column(value(row.gpu),48)
            column("\(row.sample.lost) / \(row.sample.skipped)",73)
            Spacer(minLength:0)
            Text(row.rejection ?? L("通过")).foregroundStyle(row.rejection==nil ? Color.sea:Color.ash)
        }.font(.system(size:12.5)).lineLimit(1).frame(height:25)
    }
    var body:some View{
        VStack(alignment:.leading,spacing:13){
            HStack{
                Text(L("性能测试结果")).font(.system(size:22,weight:.semibold))
                Spacer()
                Text(report.simulated ? L("模拟信号"):L("采集卡实测"))
                    .font(.callout).foregroundStyle(Color.ember)
            }
            Text(report.source+"    /    "+report.screen).font(.system(size:12)).foregroundStyle(Color.ash).lineLimit(2)
            if let reason=report.reason {
                Label(reason,systemImage:"exclamationmark.triangle").foregroundStyle(Color.ember).padding(.vertical,10)
            } else if report.picks.isEmpty {
                Label(L("这次没有稳定达标的组合。请降低采集规格或保持画面运动后重测。"),systemImage:"exclamationmark.triangle")
                    .foregroundStyle(Color.ember)
            } else {
                HStack(spacing:10){
                    ForEach(report.picks,id:\.0){pair in recommendation(pair.0,pair.1)}
                }
            }
            if report.picks.contains(where:{$0.1.profile.options.backend == .predictive}) {
                Text(L("预测补帧优先显示原帧，突然转向时可能出现变形。")).foregroundStyle(Color.ember).font(.caption)
            }
            if !report.rows.isEmpty {
                HStack(spacing:9) {
                    Text(L("组合")).frame(width:123,alignment:.leading)
                    column(L("输入"),53);column(L("显示"),55);column(L("生成"),48)
                    column(L("中位 ms"),62);column("P95 ms",60);column("GPU",48)
                    column(L("丢失 / 跳过"),73)
                    Spacer(minLength:0);Text(L("状态"))
                }.foregroundStyle(Color.ash).font(.system(size:11.5))
                Divider()
                ScrollView {
                    VStack(spacing:3){ForEach(report.rows){row in data(row)}}
                }.frame(height:min(CGFloat(report.rows.count)*28, max(108,(NSScreen.main?.visibleFrame.height ?? 800)-500)))
                Text(L("帧率单位为 fps。延迟从收到原帧算到送显，P95 表示 95% 的样本不超过该值。GPU 栏为单帧渲染毫秒数。推荐会排除降档和持续丢帧的组合，再比较延迟和帧间隔波动。"))
                    .foregroundStyle(Color.ash).font(.system(size:11.5)).lineSpacing(2).fixedSize(horizontal:false,vertical:true)
            }
            HStack{
                Text(L("已恢复原设置，应用推荐后才会更改。")).font(.callout).foregroundStyle(Color.ash)
                Spacer()
                Button(L("重新测试")){ model.report=nil; model.runTest() }
                Button(L("保留原设置")){model.report=nil}.keyboardShortcut(.cancelAction)
            }
        }.frame(width:730).padding(24).background(Color.tile).foregroundStyle(Color.white).preferredColorScheme(.dark)
    }
}
