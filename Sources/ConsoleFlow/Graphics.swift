import AppKit
import Metal
import MetalFX
import QuartzCore
import CoreVideo
import CoreImage

private struct KernelParams {
    var color: SIMD4<Float>
    var detail: SIMD4<Float>
    var mask: SIMD4<UInt32>
    var signal: SIMD4<Float>
    var display: SIMD4<UInt32>
}

final class Graphics {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private var cache: CVMetalTextureCache!
    private var kernels=[String:MTLComputePipelineState]()
    private let resampleQueue: MTLCommandQueue
    private var maskA, maskB, scratch: MTLTexture?
    private var mapSize:Size?
    private var hasHistory=false
    let allowsScale: Bool
    var colorLabel="SDR"
    var usedScaler=false
    private var edrActive=false
    private var wideWorking=false
    private var motionVectors:MTLTexture?
    var displayRange=DisplayRange()
    private var supportsExactThreads:Bool {device.supportsFamily(.apple4) || device.supportsFamily(.mac2)}
    private var lastOutput:Size?
    var preview: CAMetalLayer?
    var outputSize=Size.qhd, outputLabel=L("等待画面")
    private let inflight=DispatchSemaphore(value:2)
    private let picture=Mutex<((CGImage?)->Void)?>(nil)
    private var offline: Bool
    var onGPU: ((Double,Double,Bool,Int)->Void)?
    var onShown: ((Double,Bool,Double,Int)->Void)?
    var onDiscard: ((Bool,Int)->Void)?
    var onError: ((String,Int)->Void)?
    init(offline:Bool=false,compatibility:Bool=false)throws {
        self.offline=offline
        guard let d=MTLCreateSystemDefaultDevice(),let q=d.makeCommandQueue(),let sq=d.makeCommandQueue() else {throw FlowError.reason(L("需要支持 Metal 的 GPU"))}
        device=d;queue=q;resampleQueue=sq
        if #available(macOS 13,*), !compatibility {allowsScale=MTLFXSpatialScalerDescriptor.supportsDevice(d)}
        else {allowsScale=false}
        let url=Bundle.main.url(forResource:"Console",withExtension:"metallib") ??
            URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".build/Console.metallib")
        let lib:MTLLibrary
        if let library=try? d.makeLibrary(URL:url) {
            lib=library
        } else {
            let sourceURL=Bundle.main.url(forResource:"Console",withExtension:"metal") ??
                URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Console.metal")
            let options=MTLCompileOptions(); options.languageVersion = .version2_4
            lib=try d.makeLibrary(source:String(contentsOf:sourceURL,encoding:.utf8),options:options)
        }
        for name in ["convertNV","detectHUD","finishFrame","synthetic","halfNV","motionGrid","motionWarp","testHDR","exportSDR"]{
            guard let f=lib.makeFunction(name:name) else {throw FlowError.reason(L("缺少着色器 ")+name)}
            kernels[name]=try d.makeComputePipelineState(function:f)
        }
        guard CVMetalTextureCacheCreate(nil,nil,d,nil,&cache)==kCVReturnSuccess else {throw FlowError.reason(L("无法创建 Metal 纹理缓存"))}
    }
    func snapshot(_ callback:@escaping(CGImage?)->Void){picture.edit{$0=callback}}
    func reset(){hasHistory=false;lastOutput=nil;CVMetalTextureCacheFlush(cache,0)}
    private func texture(_ s:Size,format:MTLPixelFormat = .bgra8Unorm, extra:MTLTextureUsage=[]) throws->MTLTexture{
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:s.w,height:s.h,mipmapped:false)
        d.usage=[.shaderWrite,.shaderRead]; d.usage.formUnion(extra);d.storageMode = .private
        guard let t=device.makeTexture(descriptor:d) else{throw FlowError.reason(L("没有足够的 GPU 内存"))}
        return t
    }
    private func planes(_ b:CVPixelBuffer,_ retained:inout [CVMetalTexture]) throws -> [MTLTexture] {
        let pixel=CVPixelBufferGetPixelFormatType(b)
        guard Pixel.planar.contains(pixel), CVPixelBufferGetPlaneCount(b)==2 else {throw FlowError.reason(L("不支持此视频格式"))}
        let wide=Pixel.wide.contains(pixel)
        var tex=[MTLTexture]()
        for i in 0..<2 {
            var ref:CVMetalTexture?
            let code=CVMetalTextureCacheCreateTextureFromImage(nil,cache,b,nil,wide ? (i==0 ? .r16Unorm:.rg16Unorm):(i==0 ? .r8Unorm:.rg8Unorm),
                CVPixelBufferGetWidthOfPlane(b,i),CVPixelBufferGetHeightOfPlane(b,i),i,&ref)
            guard code==kCVReturnSuccess,let ref,let view=CVMetalTextureGetTexture(ref) else {throw FlowError.reason(L("无法访问采集画面纹理 (%ld)",Int(code)))}
            retained.append(ref);tex.append(view)
        }
        return tex
    }
    private func run<P>(_ name:String,_ list:[MTLTexture],_ args:inout P,_ cmd:MTLCommandBuffer,_ dim:Size)throws{
        guard let enc=cmd.makeComputeCommandEncoder(),let pipe=kernels[name] else {throw FlowError.reason(L("GPU 命令不可用"))}
        enc.label=name;enc.setComputePipelineState(pipe)
        for (n,tex) in list.enumerated(){ enc.setTexture(tex,index:n) }
        withUnsafeBytes(of:&args){ptr in enc.setBytes(ptr.baseAddress!,length:ptr.count,index:0)}
        let group=MTLSize(width:16,height:max(1,min(16,pipe.maxTotalThreadsPerThreadgroup/16)),depth:1)
        if supportsExactThreads {
            enc.dispatchThreads(MTLSize(width:dim.w,height:dim.h,depth:1),threadsPerThreadgroup:group)
        } else {
            enc.dispatchThreadgroups(MTLSize(width:(dim.w+group.width-1)/group.width,height:(dim.h+group.height-1)/group.height,depth:1),threadsPerThreadgroup:group)
        }
        enc.endEncoding()
    }

    func halfSize(_ input:CVPixelBuffer,into output:CVPixelBuffer)throws {
        guard Size(input) == .qhd, Size(output) == .hd,
              let cmd=resampleQueue.makeCommandBuffer() else {throw FlowError.reason(L("快速缩放不可用"))}
        var refs=[CVMetalTexture](), arg:UInt32=0
        let pair=try planes(input,&refs)+planes(output,&refs)
        try run("halfNV",pair,&arg,cmd,.hd)
        cmd.commit();cmd.waitUntilCompleted()
        withExtendedLifetime(refs){}
        if let error=cmd.error {throw error}
    }
    func interpolateMetal(_ a:CVPixelBuffer,_ b:CVPixelBuffer,outputs:[CVPixelBuffer],predict:Bool=false)throws{
        guard let first=outputs.first, let cmd=resampleQueue.makeCommandBuffer() else{throw FlowError.reason(L("无法启动运动估计"))}
        let s=Size(first), grid=Size(w:(s.w+7)/8,h:(s.h+7)/8)
        if motionVectors?.width != grid.w || motionVectors?.height != grid.h {
            motionVectors=try texture(grid,format:.rgba16Float)
        }
        guard let flow=motionVectors else {throw FlowError.reason(L("运动估计纹理不可用"))}
        var retained=[CVMetalTexture]()
        let left=try planes(a,&retained),right=try planes(b,&retained)
        var step=SIMD2<Float>(1/Float(s.w),1/Float(s.h))
        try run("motionGrid",[left[0],right[0],flow],&step,cmd,grid)
        for (idx,out) in outputs.enumerated(){
            var phase=SIMD2<Float>((predict ? -1:1)*Float(idx+1)/Float(outputs.count+1),Pixel.wide.contains(CVPixelBufferGetPixelFormatType(out)) ? 1:0)
            let destination=try planes(out,&retained)
            try run("motionWarp",left+right+[flow]+destination,&phase,cmd,s)
        }
        cmd.commit();cmd.waitUntilCompleted()
        withExtendedLifetime(retained){}
        if let e=cmd.error {throw e}
    }

    func makePattern(_ buffer:CVPixelBuffer,at t:Float)throws{
        var time=t,refs=[CVMetalTexture]()
        guard let cmd=queue.makeCommandBuffer() else {throw FlowError.reason(L("测试画面初始化失败"))}
        let hdr=CVPixelBufferGetPixelFormatType(buffer)==p010
        if hdr {
            CVBufferSetAttachment(buffer,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,.shouldPropagate)
            CVBufferSetAttachment(buffer,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_ITU_R_2020,.shouldPropagate)
            CVBufferSetAttachment(buffer,kCVImageBufferYCbCrMatrixKey,kCVImageBufferYCbCrMatrix_ITU_R_2020,.shouldPropagate)
        }
        try run(hdr ? "testHDR":"synthetic",planes(buffer,&refs),&time,cmd,Size(buffer))
        cmd.commit();cmd.waitUntilCompleted()
        withExtendedLifetime(refs){}
        if let error=cmd.error {throw error}
    }
    // Keep a separate scaler per source resolution. The 720p generated frames
    // and a 1440p real frame often alternate every refresh.
    private struct Route {
        let source:MTLTexture
        let up:MTLTexture?
        let encode:((MTLCommandBuffer)->Void)?
    }
    private var routes=[String:Route]()
    private func setup(_ input:Size,_ output:Size,_ enable:Bool) throws -> Route{
        let use=enable && allowsScale && output.w>=input.w && output.h>=input.h && output != input
        let key="\(input.w).\(input.h)-\(output.w).\(output.h)-\(use)"
        if let route=routes[key]{return route}
        if routes.count>=4 {routes.removeAll()}
        let format:MTLPixelFormat=wideWorking ? .rgba16Float:.bgra8Unorm
        if #available(macOS 13,*),use {
            let d=MTLFXSpatialScalerDescriptor()
            d.inputWidth=input.w;d.inputHeight=input.h
            d.outputWidth=output.w;d.outputHeight=output.h
            d.outputTextureFormat=format;d.colorTextureFormat=format
            d.colorProcessingMode=edrActive ? .hdr:.perceptual
            if let scaler=d.makeSpatialScaler(device:device) {
                let color=try texture(input,format:format,extra:scaler.colorTextureUsage)
                let up=try texture(output,format:format,extra:scaler.outputTextureUsage)
                let route=Route(source:color,up:up,encode:{ cmd in
                    scaler.colorTexture=color;scaler.outputTexture=up
                    scaler.encode(commandBuffer:cmd)
                })
                routes[key]=route
                return route
            }
        }
        let route=Route(source:try texture(input,format:format),up:nil,encode:nil)
        routes[key]=route
        return route
    }
    private func updateMasks(_ source:Size)throws{
        if mapSize != source {
            maskA=try texture(source,format:.rgba8Unorm)
            maskB=try texture(source,format:.rgba8Unorm)
            mapSize=source;hasHistory=false
        }
    }

    @discardableResult
    func render(_ image:CVPixelBuffer, reference:CVPixelBuffer, generated:Bool, clear:Bool,
                arrival:Double, options o:Options, screen:Size, epoch:Int=0) throws -> Bool {
        guard offline || preview != nil else {return false}
        guard inflight.wait(timeout:.now()) == .success else {return false}
        var committed=false
        defer {if !committed {inflight.signal()}}
        let source=Size(reference),input=Size(image),dest=o.dimensions(source:source,screen:screen)
        if let layer=preview,layer.displaySyncEnabled == o.lowLatency {
            layer.displaySyncEnabled = !o.lowLatency
        }
        let sig=Signal(reference)
        let isHDR=sig.effective(o).hdr
        let edr=displayRange.edr(sig,options:o)
        let high=isHDR || sig.wide
        if let layer=preview, layer.wantsExtendedDynamicRangeContent != edr {
            layer.wantsExtendedDynamicRangeContent=edr
            layer.pixelFormat=edr ? .rgba16Float:.bgra8Unorm
            layer.colorspace=CGColorSpace(name:edr ? CGColorSpace.extendedLinearSRGB : CGColorSpace.sRGB)
        }
        if !generated {
            colorLabel=edr ? String(format:"EDR · %.1f×",max(1,displayRange.current))+(displayRange.current<1.05 ? L(" 亮度受限"):""):(isHDR ? "HDR → SDR":"SDR")
        }
        if lastOutput != dest || edrActive != edr || wideWorking != high {
            edrActive=edr;wideWorking=high
            hasHistory=false
            lastOutput=dest
            if let layer=preview {layer.drawableSize=CGSize(width:dest.w,height:dest.h)}
            if offline {scratch=try texture(dest,format:edr ? .rgba16Float:.bgra8Unorm)}
            routes.removeAll()
        }
        outputSize=dest
        // One kernel for direct preview. There are no effects to protect in
        // this path, so it needs neither an RGB intermediate nor a mask.
        let direct = !generated && input==dest && !o.interpolate && !o.sharpen && !o.grade
                  && !o.denoise && !o.sideBySide && !o.showMask
        let route = direct ? nil : try setup(input,dest,o.upscale && o.strength>0)
        let use=route?.encode != nil
        let cubic = !use && o.upscale && o.strength>0 && dest.w>=input.w && dest.h>=input.h && dest != input
        if !generated {
            usedScaler=use || cubic
            outputLabel=use ? L("MetalFX 空间超分") : (cubic ? L("Metal 双三次") : (dest==source ? L("原始尺寸") : (dest.w<source.w ? L("缩小显示"):L("常规缩放"))))
        }
        guard let cmd=queue.makeCommandBuffer() else {return false}
        var refs=[CVMetalTexture]()
        let current=try planes(image,&refs), ref=generated ? try planes(reference,&refs):current
        if !direct {try updateMasks(source)}
        if !o.protect || clear {hasHistory=false}
        let protect=o.protect && (hasHistory || !generated)
        let mode:UInt32=protect ? (o.protectAll ? 2:(generated ? 1:0)):0
        var f=KernelParams(
            color:o.grade ? SIMD4(Float(o.brightness),Float(o.contrast),Float(o.saturation),Float(o.warmth)):SIMD4(0,1,1,0),
            detail:SIMD4(use ? Float(o.strength):cubic ? -Float(o.strength):0,o.sharpen ? Float(o.sharpness):0,o.denoise ? Float(o.noise):0,o.transfer.hdr ? 2:Float(sig.matrix)),
            mask:SIMD4(o.protectAim ? 1:0,o.protectHUD ? 1:0,o.protectDynamic ? 1:0,hasHistory ? 0:1),
            signal:sig.shader(o,headroom:edr ? max(1.001,displayRange.current):1),
            display:SIMD4(mode,o.showMask && protect ? 1:0,o.sideBySide ? 1:0,generated ? 1:0))
        let draw=preview?.nextDrawable()
        guard let out=draw?.texture ?? scratch,out.width==dest.w,out.height==dest.h else {return false}
        let advance = !direct && o.protect && !generated
        if direct {
            hasHistory=false
            try run("convertNV",current+[out],&f,cmd,input)
        } else {
            guard let route,let prev=maskA,let next=maskB else {return false}
            if advance {try run("detectHUD",ref+[prev,next],&f,cmd,source)}
            try run("convertNV",current+[route.source],&f,cmd,input)
            route.encode?(cmd)
            try run("finishFrame",[route.source,route.up ?? route.source]+ref+[advance ? next:prev,out],&f,cmd,dest)
        }
        let shot=picture.edit{c->((CGImage?)->Void)? in defer{c=nil};return c}
        var copy: MTLTexture?
        if shot != nil {
            copy=try texture(dest)
            if edr,let copy {
                try run("exportSDR",[out,copy],&f,cmd,dest)
            } else if let enc=cmd.makeBlitCommandEncoder(),let copy {enc.copy(from:out,to:copy);enc.endEncoding()}
        }
        if let draw {
            let shown=onShown,discard=onDiscard
            draw.addPresentedHandler { drawable in
                let at=drawable.presentedTime
                if at>0 {shown?(max(0,at-arrival),generated,at,epoch)}
                else {discard?(generated,epoch)}
            }
            cmd.present(draw)
        }
        let queued=clockTime()
        let complete=onGPU, show=onShown, off=offline, report=onError, gate=inflight
        cmd.addCompletedHandler{ [refs, image, reference, copy, device] c in
            defer {gate.signal()}
            withExtendedLifetime((refs,image,reference)){}
            if let err=c.error {report?(err.localizedDescription,epoch);shot?(nil);return}
            complete?(max(0,c.gpuEndTime-c.gpuStartTime),clockTime()-queued,generated,epoch)
            if off {let at=clockTime();show?(max(0,at-arrival),generated,at,epoch)}
            if let shot,let copy { DispatchQueue.global(qos:.userInitiated).async {
                let cs=CGColorSpaceCreateDeviceRGB()
                guard let im=CIImage(mtlTexture:copy,options:[.colorSpace:cs])?.oriented(.downMirrored) else {shot(nil);return}
                shot(CIContext(mtlDevice:device).createCGImage(im,from:im.extent))
            }}
        }
        if advance {swap(&maskA,&maskB);hasHistory=true}
        cmd.commit();committed=true
        if offline {cmd.waitUntilCompleted();if let error=cmd.error{throw error}}
        return true
    }
    func readback() -> [UInt8] {
        guard offline,let tex=scratch,let cmd=queue.makeCommandBuffer(),let enc=cmd.makeBlitCommandEncoder() else{return []}
        let stride=(tex.width*(tex.pixelFormat == .rgba16Float ? 8:4)+255) & ~255
        guard let buffer=device.makeBuffer(length:stride*tex.height,options:.storageModeShared) else{return []}
        enc.copy(from:tex,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(),sourceSize:MTLSize(width:tex.width,height:tex.height,depth:1),to:buffer,destinationOffset:0,destinationBytesPerRow:stride,destinationBytesPerImage:stride*tex.height)
        enc.endEncoding();cmd.commit();cmd.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start:buffer.contents().assumingMemoryBound(to:UInt8.self),count:buffer.length))
    }
}
