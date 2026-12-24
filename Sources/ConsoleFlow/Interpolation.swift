import Foundation
import CoreVideo
import VideoToolbox

final class PixelPool {
    let size: Size
    private let pool: CVPixelBufferPool
    let format:OSType
    init(_ size: Size,format:OSType=nv12) throws {
        self.format=format
        self.size=size
        var storage: CVPixelBufferPool?
        let attributes: [String:Any] = [kCVPixelBufferPixelFormatTypeKey as String:format,
            kCVPixelBufferWidthKey as String:size.w,kCVPixelBufferHeightKey as String:size.h,
            kCVPixelBufferIOSurfacePropertiesKey as String:[:], kCVPixelBufferMetalCompatibilityKey as String:true]
        guard CVPixelBufferPoolCreate(nil,nil,attributes as CFDictionary,&storage)==kCVReturnSuccess,
              let storage else {throw FlowError.reason(L("无法创建视频缓存"))}
        pool=storage
    }
    func take() throws -> CVPixelBuffer {
        var b: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey as String:24] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil,pool,limit,&b)==kCVReturnSuccess,
              let b else {throw FlowError.reason(L("视频缓冲区已占满"))}
        return b
    }
}

// Apple low latency interpolation on macOS 26 is deliberately isolated to
// 1280×720 video-range NV12 IOSurfaces. A successful configuration alone does
// not mean an arbitrary frame size can be processed by this OS.
@available(macOS 26.0, *)
final class AppleInterpolator {
    private let pool: PixelPool
    private weak var scaler:Graphics?
    private let transfer: VTPixelTransferSession
    private var sessions: [Int: VTFrameProcessor]=[:]
    private var combined: PixelPool?
    private var lastOriginal: CVPixelBuffer?
    private var lastScaled: CVPixelBuffer?
    private var failed = Set<Int>()

    init(scaler:Graphics?=nil) throws {
        self.scaler=scaler
        pool=try PixelPool(.hd)
        var scale: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator:nil,pixelTransferSessionOut:&scale)==noErr,
              let scale else {throw FlowError.reason(L("视频缩放不可用"))}
        transfer=scale
        VTSessionSetProperty(transfer,key:kVTPixelTransferPropertyKey_RealTime,value:kCFBooleanTrue)
    }
    deinit { for p in sessions.values {p.endSession()} }
    func reset(){lastScaled=nil;lastOriginal=nil}

    private func session(_ factor: Int) throws -> VTFrameProcessor {
        if let ready=sessions[factor] {return ready}
        guard !failed.contains(factor),VTLowLatencyFrameInterpolationConfiguration.isSupported,
              let c=VTLowLatencyFrameInterpolationConfiguration(frameWidth:1280,frameHeight:720,
                numberOfInterpolatedFrames:factor==4 ? 2:1) else {throw FlowError.reason(L("此系统不支持当前补帧模式"))}
        let p=VTFrameProcessor()
        do {try p.startSession(configuration:c)}
        catch {failed.insert(factor);throw error}
        sessions[factor]=p
        return p
    }
    private func resize(_ input: CVPixelBuffer) throws -> CVPixelBuffer {
        if Size(input) == .hd && CVPixelBufferGetIOSurface(input) != nil {return input}
        let out=try pool.take()
        if let scaler,Size(input) == .qhd {
            do { try scaler.halfSize(input,into:out);return out }
            catch { self.scaler=nil } // fall back to VideoToolbox for non-Metal buffers
        }
        let code=VTPixelTransferSessionTransferImage(transfer,from:input,to:out)
        guard code==noErr else {throw FlowError.reason(L("生成补帧输入失败 (%ld)",Int(code)))}
        return out
    }

    private func generate(_ a:CVPixelBuffer,_ b:CVPixelBuffer, factor:Int, time:Double, interval:Double) throws -> [CVPixelBuffer] {
        let processor=try session(factor)
        let phases: [Float] = factor==4 ? [0.25,0.5,0.75]:[0.5]
        func wrap(_ b:CVPixelBuffer,_ t:Double) throws -> VTFrameProcessorFrame {
            guard let f=VTFrameProcessorFrame(buffer:b,presentationTimeStamp:CMTime(seconds:t,preferredTimescale:600000)) else {throw FlowError.reason(L("无法封装补帧输入"))}
            return f
        }
        let prev=try wrap(a,time-interval), curr=try wrap(b,time)
        let dst=try phases.map{try wrap(pool.take(),time-interval*(1-Double($0)))}
        guard let params=VTLowLatencyFrameInterpolationParameters(sourceFrame:curr,previousFrame:prev,interpolationPhase:phases,destinationFrames:dst) else {throw FlowError.reason(L("补帧参数不受支持"))}
        let done=DispatchSemaphore(value:0)
        let error=Mutex<Error?>(nil)
        processor.process(parameters:params,completionHandler:{ _,err in
            error.edit{$0=err};done.signal()
        })
        // Only this serial worker waits. Capture, drawing and UI stay responsive.
        guard done.wait(timeout:.now()+0.25) == .success else {
            failed.insert(factor); throw FlowError.reason(L("补帧超时，已回退原帧"))
        }
        if let e=error.current {failed.insert(factor);throw e}
        return dst.map{$0.buffer}
    }

    // Four overlapping 720p tiles, cropped at overlap midpoints for a near-QHD
    // intermediate. Preserve the full source for every real frame.
    private func copyRegion(_ from:CVPixelBuffer,_ to:CVPixelBuffer,srcX:Int,srcY:Int,dstX:Int,dstY:Int,w:Int,h:Int) throws {
        guard srcX>=0,srcY>=0,dstX>=0,dstY>=0, srcX+w<=Size(from).w,srcY+h<=Size(from).h,
              dstX+w<=Size(to).w,dstY+h<=Size(to).h,
              CVPixelBufferLockBaseAddress(from,.readOnly)==kCVReturnSuccess else {throw FlowError.reason(L("无效的补帧区域"))}
        defer {CVPixelBufferUnlockBaseAddress(from,.readOnly)}
        guard CVPixelBufferLockBaseAddress(to,[])==kCVReturnSuccess else {throw FlowError.reason(L("无法合成区域"))}
        defer {CVPixelBufferUnlockBaseAddress(to,[])}
        for plane in 0..<2 {
            let sr=CVPixelBufferGetBytesPerRowOfPlane(from,plane), dr=CVPixelBufferGetBytesPerRowOfPlane(to,plane)
            guard let src=CVPixelBufferGetBaseAddressOfPlane(from,plane),let dst=CVPixelBufferGetBaseAddressOfPlane(to,plane) else {throw FlowError.reason(L("分块要求 NV12 格式"))}
            for y in 0..<(h >> plane) {
                memcpy(dst.advanced(by:((dstY >> plane)+y)*dr+dstX),src.advanced(by:((srcY >> plane)+y)*sr+srcX),w)
            }
        }
    }
    private func tiled(_ a:CVPixelBuffer,_ b:CVPixelBuffer,time:Double,interval:Double)throws->[CVPixelBuffer] {
        let full=Size(w:2496,h:1404)
        if combined==nil{combined=try PixelPool(full)}
        guard let combined else {throw FlowError.reason(L("分块缓存不可用"))}
        let aa=try combined.take(),bb=try combined.take(),out=try combined.take()
        guard VTPixelTransferSessionTransferImage(transfer,from:a,to:aa)==noErr,
              VTPixelTransferSessionTransferImage(transfer,from:b,to:bb)==noErr else {throw FlowError.reason(L("分块缩放失败"))}
        let left=try pool.take(),right=try pool.take()
        for y in 0...1 {for x in 0...1 {
            try copyRegion(aa,left,srcX:x*1216,srcY:y*684,dstX:0,dstY:0,w:1280,h:720)
            try copyRegion(bb,right,srcX:x*1216,srcY:y*684,dstX:0,dstY:0,w:1280,h:720)
            let mid=try generate(left,right,factor:2,time:time,interval:interval)[0]
            try copyRegion(mid,out,srcX:x*32,srcY:y*18,dstX:x*1248,dstY:y*702,w:1248,h:702)
        }}
        return [out]
    }
    func interpolate(_ a:CVPixelBuffer,_ b:CVPixelBuffer,factor:Int,tiles:Bool,time:Double,interval:Double)throws->[CVPixelBuffer] {
        guard !failed.contains(factor) else {throw FlowError.reason(L("补帧暂不可用，使用原帧"))}
        if tiles && factor==2 && Size(b).w>=2496 {
            reset()
            return try tiled(a,b,time:time,interval:interval)
        }
        let smallA:CVPixelBuffer
        if let old=lastOriginal, a === old, let cached=lastScaled {smallA=cached}
        else {smallA=try resize(a)}
        let smallB=try resize(b)
        lastScaled=smallB;lastOriginal=b
        return try generate(smallA,smallB,factor:factor,time:time,interval:interval)
    }
}

// Older operating systems must not load VTFrameProcessor classes at launch.
final class Interpolator {
    private let gpu:Graphics
    private var apple: AnyObject?
    private var unavailable=Set<Int>()
    private var pool:PixelPool?
    private(set) var label=L("Metal · 运动估计")
    static var supportsApple:Bool {
        #if arch(arm64)
        if #available(macOS 26,*){
            return VTLowLatencyFrameInterpolationConfiguration.isSupported
        }
        #endif
        return false
    }
    init(scaler:Graphics)throws {gpu=scaler}
    func reset(){
        if #available(macOS 26,*){(apple as? AppleInterpolator)?.reset()}
        pool=nil
    }
    func interpolate(_ a:CVPixelBuffer,_ b:CVPixelBuffer,factor:Int,tiles:Bool,time:Double,
                     interval:Double, forceMetal:Bool=false, predict:Bool=false)throws->[CVPixelBuffer] {
        guard [2,4].contains(factor),Size(a)==Size(b),CVPixelBufferGetPixelFormatType(a)==CVPixelBufferGetPixelFormatType(b) else{return []}
        let format=CVPixelBufferGetPixelFormatType(b)
        if #available(macOS 26,*), !predict, !forceMetal, format==nv12, !unavailable.contains(factor),
           Self.supportsApple, !Signal(b).transfer.hdr {
            do {
                let processor:AppleInterpolator
                if let old=apple as? AppleInterpolator {processor=old}
                else {processor=try AppleInterpolator(scaler:gpu);apple=processor}
                let result=try processor.interpolate(a,b,factor:factor,tiles:tiles,time:time,interval:interval)
                label=tiles && factor==2 && Size(b).w>=2496 ? L("VT · 四块"):"VT · 720p"
                return result
            } catch {
                unavailable.insert(factor)
            }
        }
        // Motion vectors are calculated on luma, then reused for both planes.
        // Preserve the input bit depth; never send HDR to the 8-bit VT model.
        let width=min(Size(b).w,1280) & ~1
        let height=min(Size(b).h,720) & ~1
        let size=Size(w:max(2,width),h:max(2,height))
        let dst:OSType=Pixel.wide.contains(format) ? (Pixel.full(format) ? Pixel.full10:p010) : format
        if pool?.format != dst || pool?.size != size {pool=try PixelPool(size,format:dst)}
        guard let pool else{return []}
        let frames=try (1..<factor).map{_ in try pool.take()}
        for f in frames {Signal.copyMetadata(from:b,to:f)}
        try gpu.interpolateMetal(a,b,outputs:frames,predict:predict)
        label=predict ? L("Metal · 预测"):L("Metal · 运动估计")
        return frames
    }
}
