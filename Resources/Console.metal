#include <metal_stdlib>
using namespace metal;
constexpr sampler lin(coord::normalized,address::clamp_to_edge,filter::linear);
constexpr sampler pointS(coord::normalized,address::clamp_to_edge,filter::nearest);
struct FX {
    float4 color;   // brightness, contrast, saturation, warmth
    float4 detail;  // scale blend, edge gain, denoise, color matrix
    uint4 mask;     // reticle, corner, dynamic, reset
    float4 signal;  // transfer, range/depth, RGB primaries, EDR ceiling
    uint4 display;  // apply protected pixels, show mask, split, generated
};
// RGB in this pipeline is either display-encoded sRGB (SDR output) or
// extended linear sRGB in units of reference white (EDR output).
inline float3 srgbEncode(float3 x) {
    x=saturate(x);
    return select(12.92*x, 1.055*pow(x,float3(1./2.4))-.055, x>.0031308);
}
inline float3 to709(float3 linear,float primaries) {
    if(primaries==2.) {
        return float3(dot(linear,float3(1.66049,-.58764,-.07285)),
                      dot(linear,float3(-.12455,1.13290,-.00835)),
                      dot(linear,float3(-.01815,-.10058,1.11873)));
    }
    if(primaries==3.) {
        return float3(dot(linear,float3(1.22494,-.22494,0)),
                      dot(linear,float3(-.04206,1.04206,0)),
                      dot(linear,float3(-.01964,-.07864,1.09828)));
    }
    return linear;
}
// Smooth highlight roll-off, preserving ratios until display gamut clipping.
inline float3 mapPeak(float3 rgb,float limit){
    float peak=max(max(rgb.r,rgb.g),rgb.b);
    float knee=limit*.72;
    if(peak<=knee)return rgb;
    float span=max(.001,limit-knee);
    float mapped=knee+span*(1.-exp(-(peak-knee)/span));
    return rgb*(mapped/peak);
}
inline float3 toDisplay(float3 encoded,constant FX &f) {
    float tf=f.signal.x;
    if(tf<.5 && f.signal.z==1.)return encoded;
    float3 value;
    if(tf==1.) {
        // BT.2100 ST 2084 absolute luminance; 203 cd/m² reference white.
        float3 v=pow(encoded,float3(1./78.84375));
        value=pow(max(0.,v-.8359375)/max(.00001,18.8515625-18.6875*v),
                  float3(1./.1593017578125))*(10000./203.);
    } else if(tf==2.) {
        // BT.2100 HLG, reference 1000 nit display and system gamma 1.2.
        float3 scene=select(encoded*encoded/3.,(exp((encoded-.55991073)/.17883277)+.28466892)/12.,encoded>.5);
        value=scene*pow(max(0.,dot(scene,float3(.2627,.678,.0593))),.2)*(1000./203.);
    } else {
        value=pow(encoded,float3(2.2));
    }
    float3 linear=to709(value,f.signal.z);
    if(tf<.5)return srgbEncode(linear);
    linear=mapPeak(linear,f.signal.w);
    if(f.signal.w>1.)return linear;
    return srgbEncode(linear);
}
inline float3 decodeYUV(float v, float2 c, constant FX &f) {
    bool ten=f.signal.y>=2.,full=f.signal.y==1. || f.signal.y==3.;
    float codes=ten ? 65535./64. : 255.;
    float l=full ? v*codes/(ten?1023.:255.) : (v*codes-(ten?64.:16.))/(ten?876.:219.);
    c=(c*codes-(ten?512.:128.))/(full ? (ten?1023.:255.) : (ten?896.:224.));
    float3 r=f.detail.w<.5 ? float3(1.402*c.y,-.344136*c.x-.714136*c.y,1.772*c.x):
             f.detail.w>1.5 ? float3(1.4746*c.y,-.164553*c.x-.571353*c.y,1.8814*c.x):
                              float3(1.5748*c.y,-.187324*c.x-.468124*c.y,1.8556*c.x);
    return toDisplay(saturate(l+r),f);
}
inline float3 source(texture2d<float> y,texture2d<float> uv,float2 p,constant FX &f) {
    return decodeYUV(y.sample(lin,p).r,uv.sample(lin,p).rg,f);
}
// Separably evaluated cubic B-spline with a mild unsharp residual.
inline float3 cubicSample(texture2d<float> tex,float2 uv){
    float2 size=float2(tex.get_width(),tex.get_height());
    float2 xy=uv*size-.5, q=floor(xy), f=fract(xy);
    float2 w0=(1.-f)*(1.-f)*(1.-f)/6.;
    float2 w1=(4.-6.*f*f+3.*f*f*f)/6.;
    float2 w2=(1.+3.*f+3.*f*f-3.*f*f*f)/6.;
    float2 w3=f*f*f/6.;
    float2 a=w0+w1,b=w2+w3;
    float2 left=(q-.5+w1/a)/size,right=(q+1.5+w3/b)/size;
    float3 soft=mix(mix(tex.sample(lin,left).rgb,tex.sample(lin,float2(right.x,left.y)).rgb,b.x),
                    mix(tex.sample(lin,float2(left.x,right.y)).rgb,tex.sample(lin,right).rgb,b.x),b.y);
    float3 center=tex.sample(lin,uv).rgb;
    return center+clamp((center-soft)*.65,-.07,.07);
}
kernel void convertNV(texture2d<float,access::read> y [[texture(0)]],
                      texture2d<float> uv [[texture(1)]],
                      texture2d<float,access::write> out [[texture(2)]],
                      constant FX &f [[buffer(0)]],uint2 i [[thread_position_in_grid]]) {
    if(i.x>=y.get_width()||i.y>=y.get_height())return;
    float2 p=(float2(i)+.5)/float2(y.get_width(),y.get_height());
    out.write(float4(decodeYUV(y.read(i).r,uv.sample(lin,p).rg,f),1),i);
}
// A history per pixel, never a rectangular copy of an entire screen corner.
// Static fine edges accumulate confidence. The centre and changing glyphs
// use distinct tests, and changing backgrounds release old confidence rapidly.
kernel void detectHUD(texture2d<float> y [[texture(0)]],texture2d<float> uv [[texture(1)]],
                      texture2d<float> old [[texture(2)]],
                      texture2d<float,access::write> next [[texture(3)]],
                      constant FX &f [[buffer(0)]],uint2 i [[thread_position_in_grid]]) {
    if(i.x>=y.get_width()||i.y>=y.get_height())return;
    float2 size=float2(y.get_width(),y.get_height()),p=(float2(i)+.5)/size;
    float2 q=abs(p-.5);
    bool middle=f.mask.x && length((p-.5)*float2(size.x/size.y,1))<.057;
    bool corner=f.mask.y && q.x>.18 && q.y>.17;
    bool rim=f.mask.z && (q.x>.21 || p.y<.25 || (p.y>.82 && q.x>.13));
    float l=y.sample(pointS,p).r;
    if(!(middle||corner||rim)){next.write(float4(l,0,0,0),i);return;}
    float4 prev=f.mask.w ? float4(l,0,0,0) : old.sample(pointS,p);
    float2 dx=float2(1.6/size.x,0),dy=float2(0,1.6/size.y);
    float lo=l,hi=l;
    for(int j=-1;j<=1;j+=2){
        float a=y.sample(lin,p+float(j)*dx).r,b=y.sample(lin,p+float(j)*dy).r;
        lo=min(lo,min(a,b));hi=max(hi,max(a,b));
    }
    float chroma=length(uv.sample(lin,p).rg-.5);
    float edge=smoothstep(.075,.245,hi-lo);
    float settled=1.-smoothstep(.012,.069,abs(l-prev.x));
    float stable=clamp(prev.y*settled+.215*edge*settled,0.,1.);
    float strong=max(smoothstep(.57,.81,l),smoothstep(.135,.26,chroma));
    float glyph=max(strong, (.28>l && hi>.57)?1.:0.);
    float alpha=corner?edge*smoothstep(.32,.8,stable):0.;
    if(middle){
        float x1=y.sample(lin,p+dx*2.8).r, x2=y.sample(lin,p-dx*2.8).r;
        float y1=y.sample(lin,p+dy*2.8).r, y2=y.sample(lin,p-dy*2.8).r;
        float thin=max(min(abs(x1-l),abs(x2-l)),min(abs(y1-l),abs(y2-l)));
        alpha=max(alpha,edge*max(glyph*smoothstep(.06,.24,thin),smoothstep(.15,.48,stable)));
    }
    float anchor=0.;
    if(rim) {
        // Persistent strokes and borders seed nearby digits/meters. Give a new
        // digit a chance to change without freezing the world around the text.
        float2 shift=float2(6.,6.)/size;
        float nearAnchor=prev.y;
        for(int k=-1;k<=1;k+=2){
            nearAnchor=max(nearAnchor,old.sample(pointS,p+float2(k*shift.x,0)).y);
            nearAnchor=max(nearAnchor,old.sample(pointS,p+float2(0,k*shift.y)).y);
        }
        if(f.mask.w)nearAnchor=0.;
        anchor=max(prev.z*.78,nearAnchor);
        alpha=max(alpha,edge*max(smoothstep(.5,.78,stable),glyph*smoothstep(.2,.66,anchor)));
    }
    next.write(float4(l,stable,anchor,alpha),i);
}
inline float luma(float3 x){return dot(x,float3(.2126,.7152,.0722));}
kernel void finishFrame(texture2d<float> base [[texture(0)]],
                        texture2d<float> enhanced [[texture(1)]],
                        texture2d<float> refY [[texture(2)]], texture2d<float> refUV [[texture(3)]],
                        texture2d<float> hud [[texture(4)]],
                        texture2d<float,access::write> out [[texture(5)]],
                        constant FX &f [[buffer(0)]],uint2 i [[thread_position_in_grid]]){
    if(i.x>=out.get_width()||i.y>=out.get_height())return;
    float2 size=float2(out.get_width(),out.get_height()),p=(float2(i)+.5)/size;
    float aspect=float(refY.get_width())/float(refY.get_height()),target=size.x/size.y;
    if(abs(aspect-target)>.008) {
        p=(p-.5)*max(float2(1),float2(target/aspect,aspect/target))+.5;
        if(any(p<0.)||any(p>1.)){out.write(float4(0,0,0,1),i);return;}
    }
    float3 raw=base.sample(lin,p).rgb;
    float3 rgb=raw;
    if(f.detail.x>0.)rgb=mix(raw,enhanced.sample(lin,p).rgb,f.detail.x);
    if(f.detail.x<0.)rgb=mix(raw,cubicSample(base,p),-f.detail.x);
    if(f.detail.y>0. || f.detail.z>0.) {
        float2 dx=float2(1./base.get_width(),0),dy=float2(0,1./base.get_height());
        float3 mean=.25*(base.sample(lin,p+dx).rgb+base.sample(lin,p-dx).rgb+
                          base.sample(lin,p+dy).rgb+base.sample(lin,p-dy).rgb);
        float3 high=raw-mean;
        float edge=smoothstep(.012,.09,abs(luma(high)));
        rgb+=clamp(high,-.08,.08)*f.detail.y*(.7+.65*edge)-f.detail.z*high*(1.-edge);
    }
    float mark=0;
    if(f.display.x || f.display.y){
        float2 dx=float2(1.5/refY.get_width(),0),dy=float2(0,1.5/refY.get_height());
        mark=hud.sample(lin,p).a;
        mark=max(mark,max(hud.sample(lin,p+dx).a,hud.sample(lin,p-dx).a));
        mark=max(mark,max(hud.sample(lin,p+dy).a,hud.sample(lin,p-dy).a));
    }
    float3 ref=(mark>0. || f.display.z) ? source(refY,refUV,p,f) : raw;
    if(f.display.x==1) rgb=mix(rgb,ref,mark);
    rgb=mix(float3(luma(rgb)),rgb,f.color.z);
    rgb=(rgb-.5)*f.color.y+.5+f.color.x+float3(.095,.018,-.10)*f.color.w;
    if(f.display.x==2)rgb=mix(rgb,ref,mark);
    if(f.display.y)rgb=mix(rgb,float3(.1,1,.71),mark*.76);
    if(f.display.z && p.x<.5) rgb=ref;
    if(f.display.z && abs(p.x-.5)<1.3/size.x)rgb=float3(1,.51,.17);
    out.write(float4(f.signal.w>1. ? clamp(rgb,-.5,f.signal.w):saturate(rgb),1),i);
}

// Deterministic synthetic capture source. Fast panning features, fine lines,
// changing digits, static iconography, and no disk assets or network access.
inline float hash1(float v){return fract(sin(v*127.1)*43758.5453);}
inline float ridge(float x){
    float k=floor(x);return mix(hash1(k),hash1(k+1.),smoothstep(.0,1.,fract(x)));
}
inline float line(float p,float w){return 1.-smoothstep(w,w+.0011,abs(p));}
inline float box(float2 p,float2 w){float2 d=abs(p)-w;return 1.-smoothstep(0.,.001,max(d.x,d.y));}
inline float digit(float2 p,int v){
    constexpr int bits[]={119,36,93,109,46,107,123,37,127,111};
    int m=bits[clamp(v,0,9)];
    float s=0;
    for(int j=0;j<7;j++){
        if(!(m&(1<<j)))continue;
        float2 pos=float2((j%3==0)?0:(j%3==1?-.38:.38),float(j/3)*.78-.78+(j%3==0?0:.39));
        s=max(s,box(p-pos,(j%3==0)?float2(.32,.075):float2(.075,.32)));
    }
    return s;
}
inline float3 testSignal(float2 uv,float t){
    float x=uv.x*1.77778, y=uv.y;
    float pan=.055*t+.035*sin(t*1.6);
    float3 sun=float3(1,.78,.43);
    float2 d=float2(x-1.125-.115*sin(t*.27),y-.33);
    float3 col=mix(float3(.075,.11,.29),float3(1.,.48,.29),saturate(y*2.1));
    col+=.45*sun*exp(-7.*length(d));
    if(length(d)<.099 && (d.y<0.01 || fract(y*66.)>.28))col=float3(1,.92,.61);
    for(int k=0;k<3;k++){
        float px=x+pan*(.4+k);
        float top=.45+k*.042-ridge(px*4+k*6)*.148-.048*ridge(px*13)-.019*ridge(px*60);
        top+=.11*smoothstep(.9,.0,abs(x-.88));
        if(y>top)col=mix(float3(.53,.29,.37),float3(.09,.12,.235),float(k)*.45)+.05*exp(-25.*(y-top));
    }
    float bx=(x+pan*2.)*44.;
    float building=.555-.137*hash1(floor(bx))*(1.-.78*exp(-6.*abs(x-.87)));
    if(y>building&&y<.58){
        col=float3(.10,.125,.21)+.028*hash1(floor(bx));
        if(fract(bx*3.)<.5 && fract(y*190.)<.38 && hash1(floor(bx*3.)+floor(y*190.)*189.)>.57)
            col+=float3(.7,.38,.16)*(.22+.65*hash1(floor(bx)));
    }
    if(y>.56){
        float z=y-.56,road=.89+.44*z*sin(t*.6+z*8.);
        float lane=abs(x-road)/(.013+z),u=1./(z+.012)+t*4.;
        col=float3(.055,.082,.152)+.085*z;
        if(lane>1.26)col=float3(.115,.125,.22)*(.7+.34*fract(u*5.));
        if(abs(lane-1.24)<.045)col=fract(u*.54)<.5?float3(.98,.35,.095):float3(1,.76,.48);
        if(abs(lane-.425)<.018&&fract(u*.48)<.58)col=float3(.94,.81,.71);
        if(abs(lane-1.66)<.037)col=float3(.34,.9,1.);
        col+=float3(.14,.045,.032)*exp(-8.*z);
    }
    float2 p=float2(x-.888889,y-.5);
    float aim=max(box(float2(abs(p.x)-.015,p.y),float2(.007,.0017)),box(float2(p.x,abs(p.y)-.015),float2(.0017,.007)));
    col=mix(col,float3(1),max(aim,line(length(p),.002)));
    float2 map=float2(x-.19,y-.807);
    if(abs(map.x)<.124&&abs(map.y)<.125){
        col=mix(col,float3(.02,.068,.098),.86);
        float2 g=map+float2(.01*t,.024*t);
        if(fract(g.x*14.+g.y*3.)<.052||fract(g.y*13.-g.x*3.)<.043)col=float3(.28,.43,.5);
        if(abs(map.x-.047*sin(map.y*28.+t))<.004)col=float3(.27,.98,.9);
        if(abs(map.x)>.121||abs(map.y)>.122)col=float3(.85,.92,.98);
        if(length(map)<.012)col=float3(1.,.51,.14);
    }
    if(abs(y-.085)<.012&&x>.07&&x<.42)col=x<.3+.085*sin(t*1.4)?float3(.31,1,.75):float3(.075,.1,.165);
    if(abs(y-.114)<.0035&&x>.07&&x<.344)col=float3(.89,.96,1.);
    if(x>1.43&&y>.73){
        int v=int(174.+44.*sin(t*1.9));float seg=0.;
        for(int k=0;k<3;k++){seg=max(seg,digit((float2(x,y)-float2(1.522+.069*k,.838))/.055,v/(k==0?100:k==1?10:1)%10));}
        col=mix(col,float3(.97,1.,.98),seg);
        if(abs(y-.907)<.005&&x>1.481&&x<1.7&&fract(x*92.)>.22)col=float3(1.,.52,.19);
    }
    return saturate(col);
}
kernel void synthetic(texture2d<float,access::write> y [[texture(0)]],
                      texture2d<float,access::write> uv [[texture(1)]],
                      constant float &time [[buffer(0)]],uint2 i [[thread_position_in_grid]]){
    if(i.x>=y.get_width()||i.y>=y.get_height())return;
    float3 rgb=testSignal((float2(i)+.5)/float2(y.get_width(),y.get_height()),time);
    float v=luma(rgb);
    y.write(float4((16.+v*219.)/255.),i);
    if((i.x%2)==0&&(i.y%2)==0)uv.write(float4((128.+224.*float2((rgb.b-v)/1.8556,(rgb.r-v)/1.5748))/255.,0,1),i/2);
}

// Scale NV12 directly between two IOSurfaces. A bilinear sample at the centre
// of a 2×2 block is its exact mean for the common 1440p -> 720p conversion.
kernel void halfNV(texture2d<float> y [[texture(0)]],texture2d<float> uv [[texture(1)]],
                   texture2d<float,access::write> oy [[texture(2)]],
                   texture2d<float,access::write> ouv [[texture(3)]],uint2 i [[thread_position_in_grid]]){
    if(i.x>=oy.get_width() || i.y>=oy.get_height())return;
    float2 p=(float2(i)+.5)/float2(oy.get_width(),oy.get_height());
    oy.write(y.sample(lin,p),i);
    if(i.x<ouv.get_width() && i.y<ouv.get_height()) {
        float2 q=(float2(i)+.5)/float2(ouv.get_width(),ouv.get_height());
        ouv.write(uv.sample(lin,q),i);
    }
}

// Bidirectional block search on an 8-pixel working grid. Search from coarse
// to fine before warping both signals at each requested phase.
inline float costAt(texture2d<float> a,texture2d<float> b,float2 p,float2 d,float2 pixel) {
    float error=0;
    for(int v=-1;v<=1;v++)for(int u=-1;u<=1;u++){
        float2 q=p+float2(u,v)*pixel*2.7;
        error+=min(.22,abs(a.sample(lin,q).r-b.sample(lin,q+d).r));
    }
    return error+0.003*length(d/pixel);
}
inline float2 seek(texture2d<float> a,texture2d<float> b,float2 p,float2 pixel){
    float2 best=0;
    float cost=costAt(a,b,p,best,pixel);
    if(cost<.016)return best;
    for(int step=8;step>=1;step/=2){
        float2 last=best;
        for(int j=-1;j<=1;j++)for(int i=-1;i<=1;i++){
            if(!i&&!j)continue;
            float2 d=last+float2(i,j)*float(step)*pixel;
            float e=costAt(a,b,p,d,pixel);
            if(e<cost){best=d;cost=e;}
        }
    }
    return best;
}
kernel void motionGrid(texture2d<float> ya [[texture(0)]],texture2d<float> yb [[texture(1)]],
                       texture2d<float,access::write> vectors [[texture(2)]],
                       constant float2 &pixel [[buffer(0)]],uint2 i [[thread_position_in_grid]]){
    if(i.x>=vectors.get_width()||i.y>=vectors.get_height())return;
    float2 p=(float2(i)+.5)/float2(vectors.get_width(),vectors.get_height());
    vectors.write(float4(seek(ya,yb,p,pixel),seek(yb,ya,p,pixel)),i);
}
inline float4 remapPlane(texture2d<float> a,texture2d<float> b,texture2d<float> flow,float2 p,float phase){
    float4 vec=flow.sample(lin,p);
    if(phase<0.) {
        // Negative phases extrapolate forward from B. B→A is the backward
        // displacement, so sample B at p + fraction * backward. Resolve the
        // flow again at the estimated location. Fall back to B in occlusions.
        float fraction=-phase;
        float2 q=p+fraction*vec.zw;
        float2 backward=flow.sample(lin,q).zw;
        float2 pB=p+fraction*backward;
        float2 pA=pB+backward;
        if(any(pB<0.)||any(pB>1.)||any(pA<0.)||any(pA>1.))return b.sample(lin,p);
        float2 residual=flow.sample(lin,pA).xy+backward;
        float inconsistent=length(residual*float2(flow.get_width(),flow.get_height()));
        float alpha=1.-smoothstep(.14,.85,inconsistent);
        float4 advected=b.sample(lin,pB);
        float mismatch=abs(advected.r-a.sample(lin,pA).r);
        alpha*=1.-smoothstep(.085,.28,mismatch);
        return mix(b.sample(lin,p),advected,alpha);
    }
    // A phase after B is a prediction. Only move pixels for which the two
    // flows agree. At edges, disocclusions or cuts keep the latest real frame.
    if(phase>1.){
        float fraction=phase-1.;
        float2 q=p+fraction*vec.zw;
        float2 reverseB=flow.sample(lin,q).zw;
        float2 pB=p+fraction*reverseB, pA=pB+reverseB;
        if(any(pB<0.)||any(pB>1.)||any(pA<0.)||any(pA>1.))return b.sample(lin,p);
        float2 residual=flow.sample(lin,pA).xy+reverseB;
        float consistency=length(residual*float2(flow.get_width(),flow.get_height()));
        float weight=1.-smoothstep(.14,.82,consistency);
        float4 newest=b.sample(lin,pB);
        weight*=1.-smoothstep(.085,.28,abs(newest.r-a.sample(lin,pA).r));
        return mix(b.sample(lin,p),newest,weight);
    }
    float2 forward=flow.sample(lin,p-phase*vec.xy).xy;
    float2 reverse=flow.sample(lin,p-(1.-phase)*vec.zw).zw;
    float2 motion=.5*(forward-reverse);
    float4 va=a.sample(lin,p-phase*motion), vb=b.sample(lin,p+(1.-phase)*motion);
    float error=length(forward+reverse);
    float occlusion=smoothstep(.002,.015,error)*smoothstep(.035,.15,abs(va.r-vb.r));
    return mix(va,vb,mix(phase,step(.5,phase),occlusion));
}
kernel void motionWarp(texture2d<float> ya [[texture(0)]],texture2d<float> uva [[texture(1)]],
                       texture2d<float> yb [[texture(2)]],texture2d<float> uvb [[texture(3)]],
                       texture2d<float> flow [[texture(4)]],texture2d<float,access::write> y [[texture(5)]],
                       texture2d<float,access::write> uv [[texture(6)]],
                       constant float2 &args [[buffer(0)]],uint2 i [[thread_position_in_grid]]){
    if(i.x>=y.get_width()||i.y>=y.get_height())return;
    float2 p=(float2(i)+.5)/float2(y.get_width(),y.get_height());
    float4 sampleY=remapPlane(ya,yb,flow,p,args.x);
    if(args.y>0.)sampleY=round(sampleY*(65535./64.))*(64./65535.);
    y.write(sampleY,i);
    if(i.x<uv.get_width() && i.y<uv.get_height()){
        float2 q=(float2(i)+.5)/float2(uv.get_width(),uv.get_height());
        float4 sampleC=remapPlane(uva,uvb,flow,q,args.x);
        if(args.y>0.)sampleC=round(sampleC*(65535./64.))*(64./65535.);
        uv.write(sampleC,i);
    }
}

kernel void exportSDR(texture2d<float,access::read> src [[texture(0)]],
                      texture2d<float,access::write> dst [[texture(1)]],uint2 i [[thread_position_in_grid]]){
    if(i.x>=dst.get_width()||i.y>=dst.get_height())return;
    dst.write(float4(srgbEncode(mapPeak(src.read(i).rgb,1.)),1),i);
}
// A generated 10-bit limited-range test card, ST 2084 neutral patches and
// moving highlights. Values in the bottom strip are 0, 100, 203 and 1000 nits.
kernel void testHDR(texture2d<float,access::write> y [[texture(0)]],
                    texture2d<float,access::write> uv [[texture(1)]],
                    constant float &time [[buffer(0)]],uint2 i [[thread_position_in_grid]]){
    if(i.x>=y.get_width()||i.y>=y.get_height())return;
    float2 p=(float2(i)+.5)/float2(y.get_width(),y.get_height());
    constexpr float levels[]={0.,100.,203.,1000.};
    float3 rgb;
    if(p.y>.8){rgb=float3(levels[min(3,int(4.*p.x))]);}
    else {
        float2 d=(p-float2(.5+.28*sin(time*1.3),.38))*float2(1.77778,1);
        float3 base=testSignal(p,time);
        rgb=pow(base,float3(2.2))*203.+float3(780.,695.,522.)*exp(-70.*dot(d,d));
    }
    float3 u=pow(saturate(rgb/10000.),float3(.1593017578125));
    float3 pq=pow((.8359375+18.8515625*u)/(1.+18.6875*u),float3(78.84375));
    float l=dot(pq,float3(.2627,.678,.0593));
    y.write(float4(round(64.+876.*l)*64./65535.),i);
    if(i.x<uv.get_width()*2 && i.y<uv.get_height()*2 && (i.x%2)==0 && (i.y%2)==0)
        uv.write(float4(round(512.+896.*float2((pq.b-l)/1.8814,(pq.r-l)/1.4746))*64./65535.,0,1),i/2);
}
