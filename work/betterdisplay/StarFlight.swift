import AppKit
import SwiftUI
import MetalKit

// Analytic perspective: each layer uses a separate logarithmic depth phase.
// Polar cells move radially away from the lens as the viewer approaches it.
final class StarRenderer {
    static let shared = StarRenderer()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    private init?() {
        guard let gpu = MTLCreateSystemDefaultDevice(), let q = gpu.makeCommandQueue(),
              let library = try? gpu.makeLibrary(source: Self.source,options:nil) else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name:"skyVertex")
        d.fragmentFunction = library.makeFunction(name:"skyFragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let state = try? gpu.makeRenderPipelineState(descriptor:d) else { return nil }
        device = gpu; queue = q; pipeline = state
    }

    func render(to texture: MTLTexture, seconds: Double, drawable: CAMetalDrawable? = nil) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { return }
        var info = SIMD4<Float>(Float(texture.width),Float(texture.height),Float(seconds),0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&info,length:MemoryLayout.size(ofValue:info),index:0)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        if let drawable { buffer.present(drawable) }
        buffer.commit()
        if drawable == nil { buffer.waitUntilCompleted() }
    }

    static let source = #"""
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 skyVertex(uint i [[vertex_id]]) {
        return float4(i==1?3.0:-1.0,i==2?3.0:-1.0,0,1);
    }
    float rnd(float2 p) {
        float3 q=fract(p.xyx*float3(.1031,.1030,.0973));
        q+=dot(q,q.yzx+33.33);
        return fract((q.x+q.y)*q.z);
    }
    float noise(float2 p) {
        float2 i=floor(p), f=fract(p); f=f*f*(3.-2.*f);
        return mix(mix(rnd(i),rnd(i+float2(1,0)),f.x),
                   mix(rnd(i+float2(0,1)),rnd(i+1.),f.x),f.y);
    }
    float haze(float2 p) {
        float n=0., w=.53;
        for(int i=0;i<5;i++){
            n+=w*noise(p);p=float2(1.76*p.x+1.1*p.y,-1.1*p.x+1.76*p.y)+9.;w*=.48;
        }
        return n;
    }
    fragment float4 skyFragment(float4 frag [[position]],constant float4 &u [[buffer(0)]]) {
        float2 xy=(frag.xy-.5*u.xy)/u.y;
        float t=u.z, pulse=1.-exp(-4.*t), travel=.62*t+.29*pulse;
        float tilt=.17+.035*sin(t*1.3);
        float2 p=float2(xy.x*cos(tilt)-xy.y*sin(tilt),xy.y*cos(tilt)+xy.x*sin(tilt));
        float r=max(length(p),.0001), a=atan2(p.y,p.x);
        float radius=.087+.026*pulse+.003*sin(2.1*t);
        float edge=r-radius, phi=a+.18*log(r+.01)-.09*t;
        float2 dir=float2(cos(phi),sin(phi));
        float cloud=haze(dir*3.9+1.35*log(r+.08)-travel*.39);
        float fil=haze(dir*18.+log(r+.01)*2.3-travel);
        float3 ice=float3(.21,.52,1.), sun=float3(1.,.47,.135);
        float3 gas=mix(ice,sun,smoothstep(-.65,.65,cos(a+.9)));
        float3 col=float3(.005,.009,.026)+gas*pow(cloud,3.)*(.21+.65*fil);
        col+=float3(.058,.04,.14)*cloud;
        // Thin accretion disk, bent over the horizon by the apparent lens.
        float x=p.x,y=p.y;
        float bend=.112*exp(-abs(x)*5.9);
        float h=abs(y+.011-bend*.5);
        float radial=sqrt(x*x+h*h*15.21);
        float dust=haze(float2(radial*24.-t*.28,y*92.+x*.8));
        float band=.28+.72*pow(.5+.5*sin(radial*330.+dust*7.-2.*t),2.);
        float3 fire=mix(float3(1.,.30,.075),float3(1.,.81,.53),dust);
        col+=fire*(.28+.98*dust)*exp(-h*27.)*exp(-abs(x)*1.3);
        col+=fire*(.19+1.55*band)*exp(-h*155.)*exp(-abs(x)*2.4);
        float k=abs(edge);
        float rim=noise(float2(27.*r,14.*sin(a-t*.6)))+.47;
        col+=mix(float3(.35,.59,1.),float3(1.,.59,.28),.65+.32*sin(a-.3))
             *rim*(.34*exp(-k*22.)+1.1*exp(-k*163.)+2.7*exp(-k*780.));
        col+=fire*(.28+.65*dust)*exp(-abs(edge-.016-.007*sin(3.*a+t))*212.);
        for(int j=0;j<5;j++) {
            float layer=float(j), count=301.+layer*113.;
            float coord=(a/6.2831853+.5)*count;
            float lane=floor(coord);
            float seed=rnd(float2(lane,layer+8.));
            float speed=.9+layer*.29;
            float z=log(max(r,.08))*.64-travel*speed+seed*12.;
            float id=floor(z), depth=fract(z);
            float bright=rnd(float2(id+layer*74.,lane));
            float offset=.17+.66*rnd(float2(lane+layer*30.,id));
            float dist=abs(fract(coord)-offset)*6.2831853*r/count;
            float line=abs(depth-.5);
            float streak=.005+min(.21,r*(.05+.18*seed))*pulse;
            float width=max(.00029,.41/u.y)*(.68+bright);
            float core=exp(-dist*dist/(width*width))*exp(-pow(line/streak,2.));
            float glow=exp(-dist/(4.*width))*exp(-line/streak);
            float3 tint=mix(float3(.32,.64,1.),float3(1.,.71,.42),smoothstep(.67,.88,seed));
            col+=tint*(core+.16*glow)*(.15+2.55*pow(bright,6.))*smoothstep(.0,.14,edge);
        }
        col*=smoothstep(-.003,.001,edge);
        col+=float3(.012,.013,.028)*exp(-abs(edge)*40.);
        col*=1.-.46*smoothstep(.38,1.24,r);
        col=1.-exp(-col*1.44);
        return float4(pow(col,float3(.84)),1.);
    }
    """#
}

final class FlightView: MTKView, MTKViewDelegate {
    var start = CACurrentMediaTime()
    init?(flightFrame frame: NSRect) {
        guard let renderer = StarRenderer.shared else { return nil }
        super.init(frame:frame,device:renderer.device)
        preferredFramesPerSecond = 60
        delegate = self
        isPaused = false
    }
    required init(coder:NSCoder) { fatalError() }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        guard let item = currentDrawable else { return }
        let seconds = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.35 : CACurrentMediaTime()-start
        StarRenderer.shared?.render(to:item.texture,seconds:seconds,drawable:item)
    }
}

final class FlightOverlay {
    private var panel: NSPanel?
    private var ticking: Timer?
    private var began = 0.0
    private var ending: Double?
    private var target: CGWindowID = 0
    private var lastCheck = 0.0
    private var missedChecks = 0
    var showing: Bool { panel != nil }

    // Match the target UU viewer window using public window geometry only.
    // Supports multiple UU windows and side-by-side layouts while never drawing
    // over an occluding window in front of the matched viewer.
    private func region(for size: Viewport, preferWindowID: CGWindowID = 0) -> (CGWindowID, CGRect)? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.uuremote").first,
              !app.isHidden,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height

        var matchedIndex: Int?
        var matchedID: CGWindowID = 0
        var matchedRect: CGRect = .zero
        var matchedExact = false

        for (index, w) in windows.enumerated() {
            guard (w[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let raw = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: raw as CFDictionary)
            else { continue }

            let rw = Int(rect.width.rounded())
            let rh = Int(rect.height.rounded())
            let dw = abs(rw - size.width)
            let dh = rh - size.height
            let exact = dw == 0 && (dh == 0 || dh == 40)
            let close = dw <= 2 && (abs(dh) <= 2 || abs(dh - 40) <= 2)
            guard exact || close else { continue }

            if preferWindowID != 0 && id == preferWindowID {
                matchedIndex = index; matchedID = id; matchedRect = rect; break
            }
            if matchedIndex == nil || (exact && !matchedExact) {
                matchedIndex = index; matchedID = id; matchedRect = rect; matchedExact = exact
                if preferWindowID == 0 && exact { break }
            }
        }

        guard let idx = matchedIndex else { return nil }

        // Check whether any substantial layer-0 window sits in front of and covers this viewer.
        let viewerArea = max(1.0, matchedRect.width * matchedRect.height)
        for other in windows[..<idx] {
            guard (other[kCGWindowLayer as String] as? Int) == 0,
                  let owner = other[kCGWindowOwnerPID as String] as? Int32,
                  owner != myPID,
                  let raw = other[kCGWindowBounds as String] as? [String: Any],
                  let otherRect = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  otherRect.width >= 40, otherRect.height >= 40
            else { continue }
            let overlap = otherRect.intersection(matchedRect)
            if !overlap.isNull && (overlap.width * overlap.height) > viewerArea * 0.05 {
                return nil
            }
        }

        let overlayHeight = CGFloat(min(size.height, Int(matchedRect.height.rounded())))
        let overlayRect = CGRect(
            x: matchedRect.minX,
            y: mainHeight - matchedRect.maxY,
            width: matchedRect.width,
            height: overlayHeight
        )
        return (matchedID, overlayRect)
    }

    func show(_ size: Viewport) {
        cancel()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let (id, rect) = region(for: size),
              let view = FlightView(flightFrame: NSRect(origin: .zero, size: rect.size)) else { return }
        let w = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.hidesOnDeactivate = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        w.level = .normal
        w.contentView = view
        w.alphaValue = 0
        w.orderFrontRegardless()
        panel = w; target = id; began = CACurrentMediaTime(); lastCheck = began; ending = nil; missedChecks = 0
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.step(size) }
        ticking = t; RunLoop.main.add(t, forMode: .common)
    }

    private func step(_ size: Viewport) {
        guard let panel else { return }
        let now = CACurrentMediaTime()
        let deadline = ending ?? (began + 10.0)
        if now >= deadline { cancel(); return }
        if now - lastCheck > 0.06 {
            if let (id, rect) = region(for: size, preferWindowID: target), id == target {
                missedChecks = 0
                if panel.frame != rect { panel.setFrame(rect, display: false) }
            } else {
                missedChecks += 1
                if missedChecks >= 3 { cancel(); return }
            }
            lastCheck = now
        }
        let fadeIn = min(1.0, (now - began) / 0.10)
        let fadeOut = min(1.0, (deadline - now) / 0.35)
        let alpha = max(0.0, min(fadeIn, fadeOut))
        if alpha <= 0 && now > began + 0.10 { cancel() } else { panel.alphaValue = alpha }
    }

    func finish() {
        guard showing else { return }
        let now = CACurrentMediaTime()
        // Wait briefly after CoreGraphics confirms the mode so UURemoteServer can
        // re-capture, transmit an IDR frame, and let the viewer refit without black bars.
        let targetEnd = max(began + 1.35, now + 1.15)
        if let existing = ending {
            ending = min(existing, targetEnd)
        } else {
            ending = targetEnd
        }
    }

    func cancel() {
        ticking?.invalidate(); ticking = nil
        (panel?.contentView as? FlightView)?.isPaused = true
        panel?.orderOut(nil); panel = nil
        missedChecks = 0
    }
}

struct FlightPreview: NSViewRepresentable {
    var replayToken: Int = 0

    final class Coordinator {
        var lastReplayToken = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.lastReplayToken = replayToken
        if let view = FlightView(flightFrame: NSRect(x: 0, y: 0, width: 420, height: 236)) {
            return view
        }
        let fallback = NSTextField(labelWithString: "当前设备无法使用 Metal 预览")
        fallback.alignment = .center
        return fallback
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.lastReplayToken != replayToken else { return }
        context.coordinator.lastReplayToken = replayToken
        if let flightView = view as? FlightView {
            flightView.start = CACurrentMediaTime()
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        (view as? FlightView)?.isPaused = true
    }
}
