import Foundation
import AVFoundation
import VideoToolbox
import CoreVideo
import Metal

let p010 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

enum Transfer: String, Codable, CaseIterable {
    case automatic="自动识别", sdr="SDR", pq="HDR10 / PQ", hlg="HLG"
    var hdr:Bool {self == .pq || self == .hlg}
}
enum HDRTarget:String,Codable,CaseIterable {
    case automatic="自动 · EDR 优先", sdr="映射到 SDR"
}
enum CodecChoice:String,Codable,CaseIterable {
    // Preserve the v0.3 preset keys, independent of the selected UI language.
    case automatic="自动选择", metal="Metal 运动估计", apple="VideoToolbox", predictive="predictive"
    var title:String {
        switch self {
        case .automatic:return L("自动选择")
        case .metal:return L("Metal 运动估计")
        case .apple:return "VideoToolbox"
        case .predictive:return L("原帧优先（实验）")
        }
    }
}

enum Pixel {
    static let full8=kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    static let p210=kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
    static let p410=kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
    static let full10=kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    static let full210=kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
    static let full410=kCVPixelFormatType_444YpCbCr10BiPlanarFullRange
    static let wide:Set<OSType>=[p010,p210,p410,full10,full210,full410]
    static let planar:Set<OSType>=wide.union([nv12,full8])
    static let high:Set<OSType>=wide.union([kCVPixelFormatType_422YpCbCr10,
        kCVPixelFormatType_444YpCbCr10,kCVPixelFormatType_30RGB,
        kCVPixelFormatType_30RGB_r210,kCVPixelFormatType_64RGBAHalf,kCVPixelFormatType_64ARGB])
    static func full(_ f:OSType)->Bool {f==full8 || f==full10 || f==full210 || f==full410}
    static func name(_ f:OSType)->String {
        switch f{
        case nv12:return "NV12"
        case full8:return L("NV12 全")
        case p010:return "P010"
        case p210:return "P210"
        case p410:return "P410"
        case full10:return L("P010 全")
        case full210:return L("P210 全")
        case full410:return L("P410 全")
        case kCVPixelFormatType_422YpCbCr8_yuvs:return "YUY2"
        case kCVPixelFormatType_422YpCbCr8:return "UYVY"
        case kCVPixelFormatType_422YpCbCr10:return "v210"
        case kCVPixelFormatType_32BGRA:return "BGRA"
        case kCMVideoCodecType_JPEG,kCMVideoCodecType_JPEG_OpenDML:return "MJPEG"
        default:
            let bytes=[24,16,8,0].map{UInt8((f >> $0)&255)}
            return bytes.allSatisfy{(32...126).contains($0)} ? String(bytes:bytes,encoding:.ascii)!:String(format:"%08X",f)
        }
    }
    static func delivery(_ native:OSType, offered:[OSType], compatibility:Bool=false)->OSType? {
        // A 10-bit *conversion* of an 8-bit device must never count as native HDR.
        let eight:[OSType]=[nv12,full8,kCVPixelFormatType_422YpCbCr8,kCVPixelFormatType_422YpCbCr8_yuvs,kCVPixelFormatType_32BGRA]
        let ten:[OSType]=[p010,p210,p410,full10,full210,full410,kCVPixelFormatType_422YpCbCr10,kCVPixelFormatType_64RGBAHalf]
        if !compatibility && planar.contains(native) && offered.contains(native) {return native}
        let order = high.contains(native) ? ten+eight : eight
        return order.first(where:offered.contains)
    }
}

struct Signal:Equatable {
    let format:OSType, transfer:Transfer
    let matrix:Int, primaries:Int
    var wide:Bool {Pixel.wide.contains(format)}
    var full:Bool {Pixel.full(format)}
    var title:String {
        let tf = transfer == .automatic ? L("未标记") : transfer.rawValue
        return Pixel.name(format)+" · "+(wide ? "10 bit":"8 bit")+" · "+tf
    }
    static func identify(_ value:String?)->Transfer {
        if value==kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String {return .pq}
        if value==kCVImageBufferTransferFunction_ITU_R_2100_HLG as String {return .hlg}
        if value==nil {return .automatic}
        return .sdr
    }
    init(_ b:CVPixelBuffer){
        func field(_ key:CFString)->String? { CVBufferCopyAttachment(b,key,nil) as? String }
        format=CVPixelBufferGetPixelFormatType(b)
        transfer=Signal.identify(field(kCVImageBufferTransferFunctionKey))
        let coeff=field(kCVImageBufferYCbCrMatrixKey)
        let color=field(kCVImageBufferColorPrimariesKey)
        let bt2020=coeff==kCVImageBufferYCbCrMatrix_ITU_R_2020 as String
        let bt601=coeff==kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String
        let bt709=coeff==kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String
        let wideColor=color==kCVImageBufferColorPrimaries_ITU_R_2020 as String
        matrix=bt2020 ? 2:bt601 ? 0:bt709 ? 1:((transfer.hdr || wideColor) ? 2:(CVPixelBufferGetHeight(b)<720 ? 0:1))
        primaries=wideColor || (color==nil && (bt2020 || transfer.hdr)) ? 2 :
            (color==kCVImageBufferColorPrimaries_P3_D65 as String ? 3:1)
    }
    func effective(_ options:Options)->Transfer{
        if options.transfer != .automatic {return options.transfer}
        return transfer.hdr ? transfer:.sdr
    }
    func shader(_ options:Options, headroom:Double) -> SIMD4<Float>{
        let tf=effective(options)
        let force=options.transfer.hdr
        let code:Float=tf == .pq ? 1:tf == .hlg ? 2:0
        let quant:Float=(wide ? 2:0)+(full ? 1:0)
        return SIMD4(code,quant,Float(force ? 2:primaries),Float(max(1,min(16,headroom))))
    }
    static let keys:[CFString]=[kCVImageBufferColorPrimariesKey,kCVImageBufferTransferFunctionKey,kCVImageBufferYCbCrMatrixKey]
    static func copyMetadata(from a:CVPixelBuffer, to b:CVPixelBuffer) {
        for key in keys {
            if let value=CVBufferCopyAttachment(a,key,nil) {
                CVBufferSetAttachment(b,key,value,.shouldPropagate)
            } else {CVBufferRemoveAttachment(b,key)}
        }
    }
}

// All normalization occurs on the capture queue, never on the UI thread.
// Retain precision for packed 10-bit sources. Do not re-label SDR as HDR.
final class FrameNormalizer {
    private var session:VTPixelTransferSession?
    private var pool:PixelPool?
    func normalize(_ input:CVPixelBuffer, description:CMFormatDescription?=nil)throws->CVPixelBuffer{
        let size=Size(input),fmt=CVPixelBufferGetPixelFormatType(input)
        guard size.w>0,size.h>0,size.w<=8192,size.h<=8192,size.w*size.h<=35_389_440 else {throw FlowError.reason(L("输入尺寸超出处理范围"))}
        let dst:CVPixelBuffer
        if Pixel.planar.contains(fmt),CVPixelBufferGetPlaneCount(input)==2,CVPixelBufferGetIOSurface(input) != nil {
            dst=input
        } else {
            let normalized=Pixel.high.contains(fmt) ? p010:(fmt==Pixel.full8 ? Pixel.full8:nv12)
            if pool?.size != size || pool?.format != normalized {pool=try PixelPool(size,format:normalized)}
            if session==nil {
                guard VTPixelTransferSessionCreate(allocator:nil,pixelTransferSessionOut:&session)==noErr,let session else {throw FlowError.reason(L("像素转换服务不可用"))}
                VTSessionSetProperty(session,key:kVTPixelTransferPropertyKey_RealTime,value:kCFBooleanTrue)
            }
            guard let pool,let session else {throw FlowError.reason(L("像素转换失败"))}
            dst=try pool.take()
            let result=VTPixelTransferSessionTransferImage(session,from:input,to:dst)
            guard result==noErr else {throw FlowError.reason(L("%@ 转换失败 (%ld)，请切换采集模式。",Pixel.name(fmt),Int(result)))}
            Signal.copyMetadata(from:input,to:dst)
        }
        if let description {
            for k in Signal.keys where CVBufferCopyAttachment(dst,k,nil)==nil {
                if let v=CMFormatDescriptionGetExtension(description,extensionKey:k) {
                    CVBufferSetAttachment(dst,k,v,.shouldPropagate)
                }
            }
        }
        return dst
    }
}

struct DisplayRange:Equatable {
    var possible:Double=1
    var current:Double=1
    func edr(_ signal:Signal, options:Options)->Bool{
        signal.effective(options).hdr && possible>1.001 && options.hdrOutput == .automatic
    }
}
