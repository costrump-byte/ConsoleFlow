import AppKit
import ImageIO

// Rasterise the app's original stack / playback mark for Finder and the Dock.
let target=URL(fileURLWithPath:CommandLine.arguments[1])
for base in [16,32,128,256,512] {
    for scale in 1...2 {
        let side=base*scale
        let context=CGContext(data:nil,width:side,height:side,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x:CGFloat(side)/1024,y:CGFloat(side)/1024)
        func col(_ r:CGFloat,_ g:CGFloat,_ b:CGFloat,_ a:CGFloat=1)->CGColor { CGColor(red:r/255,green:g/255,blue:b/255,alpha:a) }
        let rect=CGRect(x:88,y:88,width:848,height:848)
        let tile=CGPath(roundedRect:rect,cornerWidth:195,cornerHeight:195,transform:nil)
        context.saveGState()
        context.setShadow(offset:CGSize(width:0,height:-15),blur:23,color:col(6,9,13,0.32))
        context.addPath(tile);context.setFillColor(col(20,23,29));context.fillPath();context.restoreGState()
        context.addPath(tile);context.clip()
        func gradient(_ colors:[CGColor],_ start:CGPoint,_ end:CGPoint){
            let g=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors as CFArray,locations:nil)!
            context.drawLinearGradient(g,start:start,end:end,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        }
        gradient([col(53,55,66),col(24,25,32),col(11,12,16)],CGPoint(x:350,y:950),CGPoint(x:640,y:100))
        context.addPath(tile);context.setLineWidth(13);context.setStrokeColor(col(255,255,255,0.11));context.strokePath()
        func chevron(_ y:CGFloat,_ color:CGColor){
            context.setLineCap(.round);context.setLineJoin(.round)
            context.setLineWidth(62);context.setStrokeColor(color)
            context.move(to:CGPoint(x:252,y:y+130));context.addLine(to:CGPoint(x:512,y:y));context.addLine(to:CGPoint(x:772,y:y+130));context.strokePath()
        }
        chevron(233,col(242,85,31));chevron(372,col(255,133,49))
        let top=CGMutablePath()
        top.move(to:CGPoint(x:236,y:627));top.addLine(to:CGPoint(x:512,y:773));top.addLine(to:CGPoint(x:788,y:627));top.addLine(to:CGPoint(x:512,y:481));top.closeSubpath()
        context.setLineWidth(40);context.addPath(top);context.replacePathWithStrokedPath();context.addPath(top);context.clip()
        gradient([col(255,215,138),col(255,144,47)],CGPoint(x:347,y:782),CGPoint(x:621,y:487))
        context.setFillColor(col(37,29,22))
        context.move(to:CGPoint(x:467,y:556));context.addLine(to:CGPoint(x:467,y:698));context.addLine(to:CGPoint(x:612,y:627));context.closePath();context.fillPath()
        let name="icon_\(base)x\(base)"+(scale==2 ? "@2x":"")+".png"
        let d=CGImageDestinationCreateWithURL(target.appendingPathComponent(name) as CFURL,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(d,context.makeImage()!,nil);precondition(CGImageDestinationFinalize(d))
    }
}
