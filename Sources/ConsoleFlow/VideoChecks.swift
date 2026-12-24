import Foundation
import AVFoundation
import CoreVideo

enum VideoChecks {
    private static func check(_ value:Bool, _ label:String)throws {
        guard value else {throw FlowError.reason("检查失败 · "+label)}
        print("PASS",label)
    }

    static func negotiation() throws {
        let periods=CaptureMode.intervals(from:CMTime(value:1,timescale:60),through:CMTime(value:1,timescale:24))
        let rates=Set(periods.map{Int((1000/$0.seconds).rounded())})
        try check([24000,29970,30000,50000,59940,60000].allSatisfy(rates.contains) && !rates.contains(23976),"连续帧率档和 NTSC 小数帧率")
        let one=CMTime(value:1001,timescale:60000)
        try check(CaptureMode.intervals(from:one,through:one)==[one],"固定 59.94 不虚构 60")
        try check(CaptureMode.intervals(from:.invalid,through:one).isEmpty,"忽略无效时基")
        try check(Pixel.delivery(nv12,offered:[nv12,p010])==nv12,"8 位源不伪装成 HDR")
        try check(Pixel.delivery(p010,offered:[nv12,p010])==p010,"优先保留 P010")
        try check(Pixel.delivery(Pixel.p210,offered:[p010,Pixel.p210])==Pixel.p210,"保留 10 位 4:2:2")
        try check(Pixel.delivery(kCVPixelFormatType_422YpCbCr10,offered:[nv12,p010])==p010,"v210 优先协商 10 位输出")
        try check(Pixel.delivery(kCMVideoCodecType_JPEG,offered:[nv12])==nv12,"MJPEG 使用驱动解码后的 NV12")
        try check(Pixel.delivery(kCVPixelFormatType_32BGRA,offered:[kCVPixelFormatType_32BGRA])==kCVPixelFormatType_32BGRA,"BGRA 单一输出")
        try check(Pixel.delivery(nv12,offered:[])==nil,"无格式表时允许系统选择")
        let modes=[nv12,p010,Pixel.p210].enumerated().map {i,fmt in
            CaptureMode(index:i,size:i==2 ? .uhd:.qhd,pixel:fmt,fps:60,maximum:60,
                        duration:CMTime(value:1,timescale:60),tag:i==2 ? .pq:.automatic)
        }
        try check(CaptureMode.bestHighDepth([modes[0]],matching:modes[0])==nil,"不向 8 位卡提供虚构的 HDR 档位")
        try check(CaptureMode.bestHighDepth(modes,matching:modes[0])?.index==2,"优先推荐带 PQ 标记的真实高位深档位")
        let d=FrameNormalizer()
        for type in [kCVPixelFormatType_422YpCbCr8,kCVPixelFormatType_422YpCbCr8_yuvs,kCVPixelFormatType_32BGRA,kCVPixelFormatType_422YpCbCr10] {
            var buf:CVPixelBuffer?
            guard CVPixelBufferCreate(nil,640,360,type,nil,&buf)==kCVReturnSuccess,let buf else{throw FlowError.reason("创建测试缓冲区失败")}
            CVPixelBufferLockBaseAddress(buf,[])
            if let p=CVPixelBufferGetBaseAddress(buf){memset(p,128,CVPixelBufferGetBytesPerRow(buf)*360)}
            CVPixelBufferUnlockBaseAddress(buf,[])
            let normalized=try d.normalize(buf)
            try check(CVPixelBufferGetPixelFormatType(normalized)==(Pixel.high.contains(type) ? p010:nv12) && CVPixelBufferGetIOSurface(normalized) != nil,"转换 "+Pixel.name(type)+" → "+Pixel.name(CVPixelBufferGetPixelFormatType(normalized)))
        }
    }
    private static func value(_ data:[UInt8],_ x:Int,_ y:Int,_ width:Int)->Double{
        let off=((width*8+255) & ~255)*y+x*8
        guard off+1<data.count else{return .nan}
        let n=Int(data[off])+256*Int(data[off+1])
        let exponent=(n >> 10) & 31, mantissa=n & 1023
        return (n>=32768 ? -1:1)*(exponent==0 ? Double(mantissa)/16777216 : (1+Double(mantissa)/1024)*pow(2,Double(exponent-15)))
    }
    private static func fill(_ pixel:CVPixelBuffer,_ luma:UInt16) throws {
        guard CVPixelBufferLockBaseAddress(pixel,[])==kCVReturnSuccess else{throw FlowError.reason("锁定测试图失败")}
        defer{CVPixelBufferUnlockBaseAddress(pixel,[])}
        let wide=Pixel.wide.contains(CVPixelBufferGetPixelFormatType(pixel))
        for plane in 0...1 {
            let n=CVPixelBufferGetBytesPerRowOfPlane(pixel,plane)*CVPixelBufferGetHeightOfPlane(pixel,plane)
            guard let ptr=CVPixelBufferGetBaseAddressOfPlane(pixel,plane) else{throw FlowError.reason("测试平面缺失")}
            if wide {
                let p=ptr.assumingMemoryBound(to:UInt16.self)
                for i in 0..<(n/2){p[i]=(plane==0 ? luma:512)<<6}
            } else {memset(ptr,plane==0 ? Int32(luma):128,n)}
        }
    }

    static func color() throws {
        let g=try Graphics(offline:true),dim=Size(w:640,h:360)
        let pool=try PixelPool(dim,format:p010)
        let a=try pool.take(), b=try pool.take()
        try g.makePattern(a,at:0);try g.makePattern(b,at:0.1)
        let sig=Signal(a)
        try check(sig.wide && sig.transfer == .pq && sig.matrix==2 && sig.primaries==2,"P010 · PQ · BT.2020 自动识别")
        var opts=Options.passthrough
        func draw(_ image:CVPixelBuffer, _ label:String) throws -> [UInt8] {
            let rendered=try g.render(image,reference:image,generated:false,clear:true,arrival:clockTime(),options:opts,screen:dim)
            try check(rendered,label)
            return g.readback()
        }
        let sdr=try draw(a,"PQ → SDR 色调映射")
        let samples=[80,240,400,560].map{Int(sdr[320*640*4+$0*4])}
        print("PQ SDR patches",samples)
        try check(samples[0]<3 && samples[1]>120 && samples[1]<samples[2] && samples[2]<samples[3],"0、100、203、1000 尼特亮度顺序")
        g.displayRange=DisplayRange(possible:6,current:6)
        let hdr=try draw(a,"PQ → 16 位浮点 EDR")
        let e=[80,240,400,560].map{value(hdr,$0,320,640)}
        print("PQ linear patches",e)
        try check(abs(e[1]-100.0/203)<0.025 && abs(e[2]-1)<0.04 && e[3]>4.0,"HDR 白点与高光保留")
        opts.hdrOutput = .sdr
        let mapped=try draw(a,"强制 SDR 输出")
        try check(sdr==mapped,"自动回退与手动 SDR 一致")
        opts.hdrOutput = .automatic
        let m=try Interpolator(scaler:g)
        let mids=try m.interpolate(a,b,factor:2,tiles:false,time:1,interval:1/30)
        try check(mids.count==1 && Signal(mids[0])==sig && m.label.contains("Metal"),"HDR 中间帧保留位深和标签")
        let interp=try draw(mids[0],"显示 HDR 补帧")
        try check(value(interp,560,320,640)>4,"补帧后高光保持")
        opts=Options();opts.output=1080
        let scaled=try draw(a,"HDR 放大与保护合成")
        try check(g.outputSize == .fhd && g.usedScaler && value(scaled,1680,960,1920)>1.0,"HDR 放大后的浮点高光")
        opts=Options.passthrough
        try fill(b,721)
        CVBufferSetAttachment(b,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_ITU_R_2100_HLG,.shouldPropagate)
        let hlg=try draw(b,"HLG → EDR 显示")
        try check(Signal(b).transfer == .hlg && abs(value(hlg,320,180,640)-1)<0.025,"HLG 75% 参考白")
        g.displayRange=DisplayRange()
        for type in [nv12,Pixel.full8,p010,Pixel.full10,Pixel.p210,Pixel.full210,Pixel.p410,Pixel.full410] {
            let pix=try PixelPool(dim,format:type).take()
            let ten=Pixel.high.contains(type),full=Pixel.full(type)
            try fill(pix,full ? 0:(ten ? 64:16))
            let black=try draw(pix,Pixel.name(type)+" 黑位")
            try fill(pix,full ? (ten ? 1023:255):(ten ? 940:235))
            let white=try draw(pix,Pixel.name(type)+" 白位")
            try check(!Signal(pix).transfer.hdr && black[2]<3 && white[2]>252 && (Cadence.sample(pix).first ?? 0)>230,"按位深与范围解码，未标记信号保留 SDR")
        }
        let video=try PixelPool(dim).take()
        try fill(video,16)
        let next=try PixelPool(dim).take()
        try fill(next,235)
        let series=try m.interpolate(video,next,factor:4,tiles:false,time:2,interval:1/30,forceMetal:true)
        let levels=series.map{Int(Cadence.sample($0)[0])}
        try check(series.count==3 && levels[0]<levels[1] && levels[1]<levels[2],"Metal 四倍插帧相位顺序")
        // A moving high-contrast texture, four pixels of horizontal motion per
        // source frame. A halfway prediction should advance it two more pixels.
        let sdrPool=try PixelPool(dim)
        func moving(_ shift:Int)throws->CVPixelBuffer {
            let frame=try sdrPool.take()
            try fill(frame,128)
            guard CVPixelBufferLockBaseAddress(frame,[])==kCVReturnSuccess else {throw FlowError.reason("Test frame lock failed")}
            defer{CVPixelBufferUnlockBaseAddress(frame,[])}
            let stride=CVPixelBufferGetBytesPerRowOfPlane(frame,0)
            let base=CVPixelBufferGetBaseAddressOfPlane(frame,0)!.assumingMemoryBound(to:UInt8.self)
            var row=[UInt8](repeating:0,count:dim.w)
            for x in 0..<dim.w {
                let phase=Double(x-shift)
                let level=126.0+62.0*sin(phase*0.244)+36.0*cos(phase*0.581)
                row[x]=UInt8(level)
            }
            for y in 0..<dim.h {row.withUnsafeBufferPointer{base.advanced(by:y*stride).update(from:$0.baseAddress!,count:$0.count)}}
            return frame
        }
        let first=try moving(0),second=try moving(4),third=try moving(6)
        let predictions=try m.interpolate(first,second,factor:2,tiles:false,time:1,interval:1/30,predict:true)
        func error(_ candidate:CVPixelBuffer)->Double {
            let actual=Cadence.sample(candidate),expected=Cadence.sample(third)
            let sum=zip(actual,expected).reduce(0){$0+abs(Int($1.0)-Int($1.1))}
            return Double(sum)/Double(actual.count)
        }
        try check(predictions.count==1,"预测生成一帧")
        let repeatedError=error(second),predictionError=error(predictions[0])
        print("Translation error, repeat vs. predicted",repeatedError,predictionError)
        try check(predictions.count==1 && predictionError<repeatedError*0.75,"预测画面沿已知运动方向前进")
        let nextHDR=try m.interpolate(a,a,factor:2,tiles:false,time:1,interval:1/30,predict:true)
        try check(Signal(nextHDR[0])==sig && Cadence.sample(nextHDR[0])==Cadence.sample(a),"预测模式的静态画面与 HDR 元数据保持")
        let compat=try Graphics(offline:true,compatibility:true)
        let scaledOK=try compat.render(video,reference:video,generated:false,clear:true,arrival:clockTime(),options:Options(),screen:.hd)
        try check(scaledOK && compat.usedScaler && !compat.allowsScale && compat.outputLabel==L("Metal 双三次"),"无 MetalFX 时的兼容放大")
    }
}
