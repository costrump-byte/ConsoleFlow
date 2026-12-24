import SwiftUI
import AppKit

@main
enum ConsoleFlow {
    static func main(){
        setbuf(stdout,nil)
        if CommandLine.arguments.contains("--diagnostics") {Compatibility.printReport();return}
        if CommandLine.arguments.contains("--check-formats"){
            do {try Translations.check();try VideoChecks.negotiation()}catch{print("FAIL",error.localizedDescription);exit(1)}
            return
        }
        if CommandLine.arguments.contains("--self-test") {
            do {try Checks.run()}catch{print("FAIL",error.localizedDescription);exit(1)}
            return
        }
        let app=NSApplication.shared
        let delegate=Application()
        app.setActivationPolicy(.regular);app.delegate=delegate
        withExtendedLifetime(delegate){app.run()}
    }
}

final class Application:NSObject,NSApplicationDelegate,NSWindowDelegate{
    var studio:Studio!
    var window:NSWindow!
    var hotkeys:Any?
    func applicationDidFinishLaunching(_ notification:Notification) {
        do {studio=Studio(engine:try Engine())}
        catch {NSAlert(error:error).runModal();NSApp.terminate(nil);return}
        let screen=NSScreen.main?.visibleFrame.size ?? CGSize(width:1440,height:900)
        let size=NSSize(width:min(1400,max(1030,screen.width-64)),height:min(872,max(650,screen.height-70)))
        window=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        window.title=L("ConsoleFlow  ·  采集卡画面增强")
        window.appearance=NSAppearance(named:.darkAqua)
        window.backgroundColor=NSColor(calibratedWhite:0.075,alpha:1)
        window.titlebarAppearsTransparent=true
        window.isReleasedWhenClosed=false
        window.collectionBehavior=[.fullScreenPrimary]
        window.delegate=self;studio.window=window
        studio.onFullscreen={ [weak self] in guard self?.studio.testing==false else{return};self?.toggleFullScreen() }
        let hosting=NSHostingView(rootView:ConsoleView(model:studio))
        if #available(macOS 13,*) {hosting.sizingOptions=[]}
        window.contentView=hosting;window.contentMinSize=CGSize(width:1010,height:610)
        window.setContentSize(size);window.center()
        studio.updateMenus={ [weak self] in
            guard let self else{return}
            self.window.title=L("ConsoleFlow  ·  采集卡画面增强")
            self.buildMenus()
        }
        buildMenus()
        hotkeys=NSEvent.addLocalMonitorForEvents(matching:.keyDown){[weak self] e in
            if e.keyCode==53, let self,self.studio.testing {self.studio.cancelTest();return nil}
            if e.keyCode==53, let self,self.studio.immersive {self.toggleFullScreen();return nil}
            return e
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        studio.start()
        if CommandLine.arguments.contains("--performance-check"){verifyPerformance()}
        if CommandLine.arguments.contains("--hdr-check"){verifyHDR()}
        if let idx=CommandLine.arguments.firstIndex(of:"--ui-check"),CommandLine.arguments.indices.contains(idx+1) {
            print("WINDOW_ID",window.windowNumber)
            verifyUI(path:CommandLine.arguments[idx+1])
        }
    }
    func verifyHDR(){
        studio.tab=2
        var preview=studio.settings;preview.transfer = .automatic;preview.hdrOutput = .automatic
        preview.output=1440;preview.interpolate=true;preview.multiplier=2
        studio.engine.options.edit{$0=preview}
        studio.demo(hdr:true)
        DispatchQueue.main.asyncAfter(deadline:.now()+5.0){[self] in
            let a=studio.stats,display=studio.engine.dynamicRange.current
            print("HDR",a.signal,a.colorOutput,a.input,a.output,a.generated,a.path,a.message)
            let expected=display.possible>1.001 ? "EDR":"HDR → SDR"
            let passed=a.hdrInput && a.output>0 && a.colorOutput.hasPrefix(expected) && a.signal.contains("10 bit")
            preview.hdrOutput = .sdr
            studio.engine.options.edit{$0=preview}
            DispatchQueue.main.asyncAfter(deadline:.now()+2){[self] in
                let b=studio.stats
                print("HDR FALLBACK",b.colorOutput,b.output,b.message)
                studio.demo()
                DispatchQueue.main.asyncAfter(deadline:.now()+2.5){[self] in
                    let c=studio.stats
                    print("SDR",c.colorOutput,c.output,c.message)
                    studio.shutdown()
                    exit(passed && b.colorOutput=="HDR → SDR" && b.output>0 && c.colorOutput=="SDR" && c.output>0 ? 0:6)
                }
            }
        }
    }
    func verifyPerformance(){
        // Exercises the same public start/stop code as the button. This mode
        // never selects a camera and never saves recommendations.
        let original=studio.settings
        DispatchQueue.main.asyncAfter(deadline:.now()+2){ [self] in
            studio.runTest()
            guard studio.testing else {print("FAIL: did not start");exit(2)}
            studio.cancelTest(silent:true)
            guard studio.engine.options.current==original && studio.settings==original else {exit(3)}
            print("PASS: cancelled trial restored settings")
            studio.runTest()
        }
        let deadline=clockTime()+85
        _=Timer.scheduledTimer(withTimeInterval:0.5,repeats:true){[self] timer in
            if let report=studio.report {
                timer.invalidate()
                for r in report.rows {
                    print(r.id,r.profile.target,String(format:"%.2f fps generated %.1f input %.1f median %.2f p95 %.2f gpu %.2f loss %.3f gap %.2f",r.output,r.generated,r.input,r.median,r.p95,r.gpu,r.loss,r.p95Interval),r.rejection ?? "ok")
                }
                print("recommendations",report.picks.map{$0.0+"="+$0.1.id},report.reason ?? "")
                let passed=report.simulated && !report.picks.isEmpty && report.rows.count>=4 && studio.engine.options.current==original && studio.settings==original
                DispatchQueue.main.asyncAfter(deadline:.now()+1.5){[self] in
                    if let view=window.attachedSheet?.contentView,let idx=CommandLine.arguments.firstIndex(of:"--performance-check"),
                       CommandLine.arguments.indices.contains(idx+1), CommandLine.arguments[idx+1].hasSuffix(".png"),
                       let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                        view.cacheDisplay(in:view.bounds,to:rep)
                        try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:CommandLine.arguments[idx+1]))
                    }
                    studio.shutdown();exit(passed ? 0:5)
                }
            } else if clockTime()>deadline {print("FAIL: timeout");exit(4)}
        }
    }
    func verifyUI(path:String){
        DispatchQueue.main.asyncAfter(deadline:.now()+4){[self] in
            let s=studio.stats
            print("DISPLAY",s.input,s.content,s.output,s.generated,s.gpu,s.delay,s.path,s.scale,s.message)
            guard let view=window.contentView else{exit(2)}
            view.layoutSubtreeIfNeeded()
            if let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                view.cacheDisplay(in:view.bounds,to:rep)
                if let d=rep.representation(using:.png,properties:[:]) {try? d.write(to:URL(fileURLWithPath:path))}
            }
            studio.engine.snapshot{image in
                if let image {try? writePNG(image,to:URL(fileURLWithPath:path+".signal.png"))}
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+1){
                self.studio.shutdown()
                exit(s.input>1 && s.output>1 ? 0:3)
            }
        }
    }
    func toggleFullScreen(){window.toggleFullScreen(nil)}
    func windowWillEnterFullScreen(_ n:Notification){studio.immersive=true}
    func windowWillExitFullScreen(_ n:Notification){studio.immersive=false}
    func windowDidFailToEnterFullScreen(_ window:NSWindow){studio.immersive=false}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
    func applicationWillTerminate(_ n:Notification){studio?.shutdown();if let hotkeys {NSEvent.removeMonitor(hotkeys)}}
    @objc func execute(_ item:NSMenuItem){
        guard !studio.testing,studio.report==nil,!studio.savingPreset else{return}
        switch item.tag {
        case 1:studio.bypass()
        case 2:studio.settings.upscale.toggle();studio.toast(studio.settings.upscale ? L("超分已开启"):L("超分已关闭"))
        case 3:studio.settings.interpolate.toggle();studio.toast(studio.settings.interpolate ? L("补帧已开启"):L("补帧已关闭"))
        case 4:studio.takePicture()
        case 5:toggleFullScreen()
        case 6:studio.settings.osd.toggle()
        case 7:studio.settings.showMask.toggle()
        case 8:studio.settings.sideBySide.toggle()
        case 9:studio.runTest()
        default:break
        }
    }
    @objc func chooseLanguage(_ sender:NSMenuItem) {
        guard !studio.testing,studio.report==nil,InterfaceLanguage.allCases.indices.contains(sender.tag) else{return}
        studio.language=InterfaceLanguage.allCases[sender.tag]
    }
    func buildMenus(){
        let main=NSMenu()
        func add(_ name:String)->NSMenu {
            let m=NSMenu(title:name),item=NSMenuItem()
            item.submenu=m;main.addItem(item);return m
        }
        let app=add("ConsoleFlow")
        app.addItem(withTitle:L("关于 ConsoleFlow"),action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        app.addItem(.separator())
        app.addItem(withTitle:L("隐藏 ConsoleFlow"),action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:L("退出 ConsoleFlow"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let languageMenu=add(L("界面语言"))
        for (n,choice) in InterfaceLanguage.allCases.enumerated(){
            let item=languageMenu.addItem(withTitle:choice.name,action:#selector(chooseLanguage(_:)),keyEquivalent:"")
            item.tag=n;item.target=self
            item.state=studio.language==choice ? .on:.off
        }
        let edit=add(L("编辑"))
        for (name,key,action) in [(L("剪切"),"x","cut:"),(L("复制"),"c","copy:"),(L("粘贴"),"v","paste:"),(L("全选"),"a","selectAll:")] {
            edit.addItem(withTitle:name,action:Selector(action),keyEquivalent:key)
        }
        let preview=add(L("预览"))
        let keys=[(L("原画 / 恢复增强"),"0"),(L("切换超分"),"u"),(L("切换补帧"),"g"),(L("保存画面…"),"s"),(L("全屏预览"),"f"),(L("性能信息"),"i"),(L("标出保护区域"),"m"),(L("左右对比"),"b"),(L("自动测速"),"t")]
        for (i,k) in keys.enumerated(){
            let item=preview.addItem(withTitle:k.0,action:#selector(execute(_:)),keyEquivalent:k.1)
            item.tag=i+1;item.target=self
        }
        let windows=add(L("窗口"))
        windows.addItem(withTitle:L("最小化"),action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m").keyEquivalentModifierMask=[.command,.shift]
        windows.addItem(withTitle:L("关闭窗口"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        NSApp.windowsMenu=windows
        NSApp.mainMenu=main
    }
}
