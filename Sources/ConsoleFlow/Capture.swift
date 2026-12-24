import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

struct CaptureMode: Identifiable {
    let index:Int
    let size:Size
    let pixel:OSType
    let fps:Double
    let maximum:Double
    let duration:CMTime
    let tag:Transfer
    var id:String {"\(index)-\(size.w)-\(size.h)-\(pixel)-\(Int((fps*1000).rounded()))"}
    var label:String {
        let rate=abs(fps-fps.rounded())<0.005 ? String(Int(fps.rounded())):String(format:"%.2f",fps)
        let desc=tag.hdr ? " · "+tag.rawValue:Pixel.high.contains(pixel) ? " · 10+ bit":""
        return "\(size.w)×\(size.h) · \(rate) · \(Pixel.name(pixel))\(desc)  #\(index)"
    }
    private var priority:Double {
        let dim = size == .qhd ? 0 : (size == .fhd ? 1:(size == .uhd ? 2:3))
        return Double(dim)*400 + min(60,abs(fps-60))*4 + (Pixel.planar.contains(pixel) ? 0:4) + maximum/1000
    }
    static func intervals(from fastest:CMTime, through slowest:CMTime)->[CMTime] {
        guard fastest.isNumeric,slowest.isNumeric,fastest.seconds>0,slowest.seconds>=fastest.seconds else{return []}
        var options=[fastest,slowest]
        if CMTimeCompare(fastest,slowest) != 0 {
            options += [24,25,30,48,50,60,90,100,120,144,165,240].map{CMTime(value:1,timescale:$0)}
            options += [24000,30000,60000,120000].map{CMTime(value:1001,timescale:$0)}
        }
        var seen=Set<Int>()
        return options.filter { t in
            guard CMTimeCompare(t,fastest)>=0,CMTimeCompare(t,slowest)<=0,
                  t.seconds>=1.0/1000,t.seconds<=1.0 else{return false}
            return seen.insert(Int((1000/t.seconds).rounded())).inserted
        }
    }
    static func bestHighDepth(_ modes:[Self],matching current:Self?)->Self? {
        let size=current?.size ?? .qhd, rate=current?.fps ?? 60
        func score(_ mode:Self)->Double {
            (mode.tag.hdr ? 0.0:400.0) + (mode.size==size ? 0:100) + min(60,abs(mode.fps-rate)) + mode.maximum/1000
        }
        return modes.filter{Pixel.high.contains($0.pixel)}.min{score($0)<score($1)}
    }
    static func list(_ device:AVCaptureDevice?) -> [Self] {
        guard let device else{return []}
        var result=[Self]()
        for (i,f) in device.formats.enumerated() {
            let d=f.formatDescription
            guard CMFormatDescriptionGetMediaType(d)==kCMMediaType_Video else{continue}
            let s=CMVideoFormatDescriptionGetDimensions(d)
            guard s.width>0,s.height>0,s.width<=8192,s.height<=8192,Int(s.width)*Int(s.height)<=35_389_440 else {continue}
            let tf=Signal.identify(CMFormatDescriptionGetExtension(d,extensionKey:kCVImageBufferTransferFunctionKey) as? String)
            var unique=Set<Int>()
            let maxRate=f.videoSupportedFrameRateRanges.map{$0.maxFrameRate}.filter{$0.isFinite}.max() ?? 0
            for r in f.videoSupportedFrameRateRanges {
                for period in intervals(from:r.minFrameDuration,through:r.maxFrameDuration) {
                    let rate=1/period.seconds
                    guard unique.insert(Int((rate*1000).rounded())).inserted else {continue}
                    result.append(Self(index:i,size:Size(w:Int(s.width),h:Int(s.height)),pixel:CMFormatDescriptionGetMediaSubType(d),
                                       fps:rate,maximum:maxRate,duration:period,tag:tf))
                }
            }
        }
        return result.sorted{ a,b in a.priority==b.priority ? a.index<b.index : a.priority<b.priority }
    }
    func matches(_ f:AVCaptureDevice.Format)->Bool {
        let d=f.formatDescription,s=CMVideoFormatDescriptionGetDimensions(d)
        return pixel==CMFormatDescriptionGetMediaSubType(d) && size==Size(w:Int(s.width),h:Int(s.height)) &&
          f.videoSupportedFrameRateRanges.contains{CMTimeCompare(duration,$0.minFrameDuration)>=0 && CMTimeCompare(duration,$0.maxFrameDuration)<=0}
    }
}

final class VideoReader:NSObject,AVCaptureVideoDataOutputSampleBufferDelegate {
    let onFrame:(CVPixelBuffer,Double,Double)->Void
    var onDrop:(()->Void)?
    private let converter=FrameNormalizer()
    private var previousError:String?
    var invalid:((String)->Void)?
    init(_ submit:@escaping(CVPixelBuffer,Double,Double)->Void){onFrame=submit}
    func captureOutput(_ output: AVCaptureOutput,didOutput sampleBuffer: CMSampleBuffer,from connection: AVCaptureConnection){
        let arrived=clockTime()
        do {
            guard let image=CMSampleBufferGetImageBuffer(sampleBuffer) else {throw FlowError.reason(L("采集卡未交付可解码的视频帧。"))}
            let buffer=try converter.normalize(image,description:CMSampleBufferGetFormatDescription(sampleBuffer))
            if previousError != nil {previousError=nil;invalid?("")}
            onFrame(buffer,CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds,arrived)
        } catch {
            if previousError != error.localizedDescription {previousError=error.localizedDescription;invalid?(error.localizedDescription)}
            onDrop?()
        }
    }
    func captureOutput(_ output: AVCaptureOutput,didDrop sampleBuffer: CMSampleBuffer,from connection: AVCaptureConnection){onDrop?()}
}

final class Capture {
    static func videoDevices()->[AVCaptureDevice] {
        let types:[AVCaptureDevice.DeviceType]
        if #available(macOS 14.0,*) {types=[.external]} else {types=[.externalUnknown]}
        let candidates=AVCaptureDevice.DiscoverySession(deviceTypes:types,mediaType:nil,position:.unspecified).devices
        return candidates.filter{ device in
            // Continuity Camera can appear in the external capture class.
            // Never auto-select a nearby user's phone as a capture card.
            if #available(macOS 13,*), device.isContinuityCamera {return false}
            return device.isConnected && (device.hasMediaType(.video) || device.hasMediaType(.muxed))
        }
            .sorted {a,b in
                if score(a) != score(b) {return score(a)>score(b)}
                if a.localizedName != b.localizedName {return a.localizedName.localizedStandardCompare(b.localizedName) == .orderedAscending}
                return a.uniqueID<b.uniqueID
            }
    }
    private static func score(_ d:AVCaptureDevice)->Int {
        d.localizedName.range(of:"hdmi|game|capture|usb[ 0-9.]*video|采集|cam link|live gamer|decklink|avermedia|elgato|magewell",options:[.regularExpression,.caseInsensitive]) != nil ? 10:0
    }
    static func audioDevices()->[AVCaptureDevice] {
        let types:[AVCaptureDevice.DeviceType]
        if #available(macOS 14.0,*) {types=[.microphone,.external]} else {types=[.builtInMicrophone,.externalUnknown]}
        return AVCaptureDevice.DiscoverySession(deviceTypes:types,mediaType:.audio,position:.unspecified).devices
            .filter{ device in
                if #available(macOS 13,*),device.isContinuityCamera {return false}
                return device.isConnected && UInt32(bitPattern:device.transportType) != 0x626c746e
            }
            .sorted{a,b in a.localizedName.localizedStandardCompare(b.localizedName) == .orderedAscending}
    }
    static func displayName(_ d:AVCaptureDevice,within devices:[AVCaptureDevice])->String {
        let same=devices.filter{$0.localizedName==d.localizedName}
        guard same.count>1,let n=same.firstIndex(where:{$0.uniqueID==d.uniqueID}) else{return d.localizedName}
        return d.localizedName+" · "+String(n+1)
    }
    let control=DispatchQueue(label:"flow.card",qos:.userInitiated)
    private let frames=DispatchQueue(label:"flow.frames",qos:.userInteractive)
    private var session:AVCaptureSession?
    private var reader:VideoReader?
    private var video:AVCaptureVideoDataOutput?
    private var audioInput:AVCaptureDeviceInput?
    private var audioOut:AVCaptureAudioPreviewOutput?
    private var observer:NSObjectProtocol?
    var status:((String)->Void)?
    private func tearDown() {
        if let observer {NotificationCenter.default.removeObserver(observer)}
        observer=nil;video?.setSampleBufferDelegate(nil,queue:nil)
        audioOut?.volume=0
        session?.stopRunning()
        audioInput=nil;audioOut=nil;session=nil;video=nil;reader=nil
    }
    func stop(){control.async{self.tearDown()}}
    func start(_ device:AVCaptureDevice, mode:CaptureMode?, reader: VideoReader, completion:@escaping (String?)->Void) {
        control.async { [self] in
            self.tearDown()
            do {
                let session=AVCaptureSession()
                let input=try AVCaptureDeviceInput(device:device)
                let out=AVCaptureVideoDataOutput()
                session.beginConfiguration()
                guard session.canAddInput(input),device.isConnected else {throw FlowError.reason(L("采集卡不可用，请刷新设备"))}
                session.addInput(input)
                guard session.canAddOutput(out) else {throw FlowError.reason(L("无法读取该视频格式"))}
                session.addOutput(out)
                out.alwaysDiscardsLateVideoFrames=true
                try device.lockForConfiguration()
                defer {device.unlockForConfiguration()}
                if let mode {
                    guard device.formats.indices.contains(mode.index),mode.matches(device.formats[mode.index]) else{
                        throw FlowError.reason(L("采集格式已改变，请刷新设备。"))
                    }
                    if let error=FlowSelectFormat(device,device.formats[mode.index],mode.duration) {
                        throw FlowError.reason(L("设备拒绝该帧率，请改用系统默认或其他档位。")+error)
                    }
                }
                let native=CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription)
                let offered=out.availableVideoPixelFormatTypes
                let chosen=Pixel.delivery(native,offered:offered,compatibility:mode==nil)
                if Pixel.high.contains(native) && !Pixel.high.contains(chosen ?? 0) && mode != nil {
                    throw FlowError.reason(L("驱动没有提供可用的高位深输出。可选系统默认模式尝试兼容预览。"))
                }
                if let error=FlowSelectOutput(out,chosen ?? 0) {
                    throw FlowError.reason(L("采集卡不接受当前像素格式。")+error)
                }
                out.setSampleBufferDelegate(reader,queue:self.frames)
                session.commitConfiguration()
                self.reader=reader; self.video=out; self.session=session
                self.observer=NotificationCenter.default.addObserver(forName:AVCaptureSession.runtimeErrorNotification,object:session,queue:.main){[weak self] n in
                    self?.status?((n.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription ?? L("采集卡运行失败"))
                }
                session.startRunning()
                if !session.isRunning {throw FlowError.reason(L("启动失败，请检查设备占用与相机权限"))}
                completion(nil)
            } catch {
                self.tearDown();completion(error.localizedDescription)
            }
        }
    }
    func volume(_ value:Double){control.async{self.audioOut?.volume=Float(value)}}
    func audio(device:AVCaptureDevice?,volume:Double,completion:@escaping(String?)->Void) {
        control.async {
            guard let s=self.session else {completion(L("请先连接采集卡"));return}
            s.beginConfiguration();defer{s.commitConfiguration()}
            if let old=self.audioOut {old.volume=0;s.removeOutput(old)}
            if let old=self.audioInput{s.removeInput(old)}
            self.audioInput=nil;self.audioOut=nil
            guard let device else {completion(nil);return}
            do {
                let input=try AVCaptureDeviceInput(device:device)
                let monitor=AVCaptureAudioPreviewOutput()
                guard s.canAddInput(input) else {throw FlowError.reason(L("无法接入此音频设备"))}
                s.addInput(input)
                guard s.canAddOutput(monitor) else {s.removeInput(input);throw FlowError.reason(L("系统未提供采集卡声音监听"))}
                s.addOutput(monitor)
                monitor.volume=Float(volume)
                self.audioInput=input;self.audioOut=monitor;completion(nil)
            } catch {completion(error.localizedDescription)}
        }
    }
}
