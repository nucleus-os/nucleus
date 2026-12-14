import NucleusUI
import NucleusLayers

// The reference scene's SkSL. Only the five uniform floats change between frames.
let terrainSource = """
    uniform float2 size;
    uniform float phase;
    uniform float style;
    uniform float height;
    float noise(float2 p) {
        float3 q=fract(float3(p.xyx)*float3(.1031,.1030,.0973));
        q+=dot(q,q.yzx+33.33);
        return fract((q.x+q.y)*q.z);
    }
    half4 main(float2 p) {
        float2 uv=p/size;
        float x=uv.x, y=uv.y;
        float t=phase*.32;
        float2 a=float2(size.x/size.y,1);
        float2 center=float2(.655+.022*sin(t*.4),.378+.022*cos(t*.5));
        float d=length((uv-center)*a);
        float3 top=float3(.075,.044,.19), middle=float3(.44,.27,.73);
        float3 sun=float3(1,.52,.31), edge=float3(1,.48,.66), base=float3(.097,.043,.285);
        if(style>.5) {
            top=float3(.027,.098,.205); middle=float3(.065,.485,.73);
            sun=float3(.46,.98,.89); edge=float3(.24,.96,1); base=float3(.013,.155,.30);
        }
        if(style>1.5) {
            top=float3(.17,.043,.20); middle=float3(.77,.25,.36);
            sun=float3(1,.72,.25); edge=float3(1,.49,.18); base=float3(.32,.038,.105);
        }
        float3 col=mix(top,middle,smoothstep(-.05,.55,y+.09*x));
        col=mix(col,sun,.72*exp(-d*3.4)+.5*smoothstep(.30,.63,y));
        col+=sun*(.18*exp(-abs(d-.122)*17.));
        float2 star=p*720./size.y;
        float2 id=floor(star/8.);
        float s=noise(id);
        float spark=length(fract(star/8.)-.14-.70*float2(noise(id+3.),noise(id-1.)));
        col+=step(.86,s)*(1.-smoothstep(.005,.11,spark))*(.4+.3*sin(s*230.+phase))*(1.-smoothstep(.18,.55,y));
        float aa=1.1/size.y;
        col=mix(col,mix(float3(1,.99,.88),sun,smoothstep(-.09,.145,y-center.y)),1.-smoothstep(.121-aa,.121+aa,d));
        col+=.16*(1.-smoothstep(0.,aa*1.4,abs(d-.18)));
        col+=.09*(1.-smoothstep(0.,aa*1.4,abs(d-.251)));
        for(int j=0;j<7;j++){
            float i=float(j);
            float u=x*(5.2+style*.8)+i*1.48+t*(.50+.05*i);
            float f=.446+i*.069+(.044+.103*height)*(sin(u)+.31*sin(u*1.94-i-t*.72)+.15*cos(3.5*x-i*1.6+t));
            float v=y-f;
            float z=clamp(i/6.,0.,1.);
            float light=.48+.48*cos(u*.96+i*.22);
            float3 hi=mix(middle,edge,light);
            float3 shade=mix(base,middle,.46*(1.-z));
            float3 hill=mix(shade*.47,hi,exp(-max(0.,v)*(9.+7.*light))*(.48+.35*light));
            hill+=.11*hi*cos(u*.7-v*9.);
            float line=abs(fract((v*(1.+.6*cos(u*.6))+v*v*1.7)*66.)-.5);
            hill+=hi*(1.-smoothstep(.005,.105,line))*.21*exp(-max(0.,v)*10.)*smoothstep(180.,550.,size.y);
            hill+=edge*.37*exp(-abs(v)*220.);
            col=mix(col,hill*(1.-.59*z),smoothstep(-aa,aa,v));
        }
        col=mix(col,float3(.035,.023,.099),.83*smoothstep(.65,1.04,y));
        col+=(noise(floor(p))-.5)*.043;
        return half4(half3(col),1);
    }
    """

@MainActor
final class Terrain: View {
    private let effect: RuntimeEffect
    private let preview: Bool
    var sceneIndex = 0 { didSet { if oldValue != sceneIndex { setNeedsDisplay() } } }
    var phase: Float = 0 { didSet { if oldValue != phase { setNeedsDisplay() } } }
    var relief: Float = 0.6 { didSet { if oldValue != relief { setNeedsDisplay() } } }

    init(_ effect: RuntimeEffect, preview: Bool = false) {
        self.effect = effect
        self.preview = preview
        super.init()
        isHitTestingEnabled = false
    }
    isolated deinit {}

    override func draw(in context: GraphicsContext) {
        var path = Path()
        path.addRoundedRect(bounds, radius: preview ? 9 : 22)
        context.fill(
            path, effect: effect,
            uniforms: [
                Float(bounds.size.width), Float(bounds.size.height), phase, Float(sceneIndex),
                relief,
            ])
    }
}
