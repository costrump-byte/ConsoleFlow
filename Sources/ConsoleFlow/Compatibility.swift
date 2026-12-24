import AppKit
import AVFoundation
import Metal
import MetalFX
import UniformTypeIdentifiers

enum Compatibility {
    static var architecture:String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
    // Only explicit, non-identifying fields. Do not include serial numbers,
    // localized device names (often personal names), addresses or file paths.
    static func report(gpu:String,metalFX:Bool, screen:String, range:DisplayRange,
                       devices:[AVCaptureDevice], actual:Stats?=nil)->String {
        let ver=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "source"
        let os=ProcessInfo.processInfo.operatingSystemVersion
        var s=[
            "ConsoleFlow "+ver+"  /  macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)  /  "+architecture,
            "GPU: "+gpu,
            "Memory: \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GiB",
            "MetalFX: \(metalFX)  /  VT interpolation: \(Interpolator.supportsApple)",
            "Display: "+screen,
            String(format:"EDR headroom: %.2f (potential %.2f)",range.current,range.possible),
            "External video inputs: \(devices.count)"
        ]
        for (i,d) in devices.enumerated() {
            let list=CaptureMode.list(d)
            let tags=Set(list.filter{$0.tag.hdr}.map{$0.tag.rawValue})
            s.append("Input \(i+1) · \(d.formats.count) AVFoundation formats · \(list.filter{Pixel.high.contains($0.pixel)}.count) high-depth modes")
            s.append("Declared HDR tags: "+(tags.isEmpty ? "none" : tags.sorted().joined(separator:", ")))
            for index in Set(list.map{$0.index}).sorted() {
                let rows=list.filter{$0.index==index}
                guard let first=rows.first else{continue}
                let rates=rows.map{$0.fps}.sorted().map{String(format:"%.3f",$0)}.joined(separator:", ")
                s.append("#\(index) \(first.size.text) \(Pixel.name(first.pixel)) · \(rates) fps")
            }
        }
        if let a=actual,a.lastInput>0 {
            s.append("Current buffer: \(a.inputSize.text) · \(a.signal)")
            s.append("Render: \(a.outputSize.text) · \(a.colorOutput) · \(a.scale) · \(a.path)")
            s.append(String(format:"FPS: in %.1f / unique %.1f / presented %.1f / generated %.1f",a.input,a.content,a.output,a.generated))
        }
        return s.joined(separator:"\n")
    }
    static func printReport(){
        let d=MTLCreateSystemDefaultDevice()
        var hasFX=false
        if #available(macOS 13,*),let d {hasFX=MTLFXSpatialScalerDescriptor.supportsDevice(d)}
        let screen=NSScreen.main
        let r=DisplayRange(possible:Double(screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1),
                           current:Double(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1))
        let label=screen.map{"\(Int($0.frame.width*$0.backingScaleFactor)) × \(Int($0.frame.height*$0.backingScaleFactor))  \($0.maximumFramesPerSecond) Hz"} ?? "No screen"
        print(report(gpu:d?.name ?? "No Metal device",metalFX:hasFX,screen:label,range:r,devices:Capture.videoDevices()))
        print("External audio inputs:",Capture.audioDevices().count)
    }
}

extension Studio {
    func exportCompatibility() {
        let summary=Compatibility.report(gpu:engine.physicalGPU,metalFX:engine.supportsMetalFX,screen:screenLabel,
                                         range:engine.dynamicRange.current,devices:cameras,actual:live ? stats:nil)
        let save=NSSavePanel()
        save.nameFieldStringValue="ConsoleFlow-compatibility.txt";save.allowedContentTypes=[.plainText]
        save.message=L("保存系统、GPU、显示和设备格式。报告不含设备名称、序列号、画面或音频。")
        save.begin{ [weak self] answer in
            if answer == .OK,let file=save.url {
                do {try summary.write(to:file,atomically:true,encoding:.utf8);self?.toast(L("已保存兼容性报告"))}
                catch {self?.toast(error.localizedDescription)}
            }
        }
    }
}
