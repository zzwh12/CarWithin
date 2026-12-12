// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Read-only Safari output for stream 111, with its own parameter sets, segments and keyframe requests.
final class UltraClusterHLS {
    private var hls = CarPlayHLS(id: UUID(), origin: "")
    private var sets = VideoParameterSets(codec: .h264)
    private var format: FragmentedMP4.Format?
    private var lastAccess = -Double.infinity
    private var lastRequest = -Double.infinity
    private var ready = false
    var onKeyframe: (() -> Void)?
    private var master: String { "/airplay/\(hls.id.uuidString)/master.m3u8" }

    func append(_ data: Data, codec: VideoCodec) {
        guard let units = try? AnnexB.units(in: data) else { return }
        var changed = false
        if sets.codec != codec { sets = VideoParameterSets(codec: codec); format = nil; ready = false; changed = true }
        let picture = units.filter {
            guard codec.parameterSet($0) != nil else { return true }
            if sets.absorb($0) { changed = true }
            return false
        }
        if changed, sets.isComplete {
            ready = false
            format = try? FragmentedMP4.format(parameters: sets, width: UltraDisplayProfile.width,
                                                height: UltraDisplayProfile.height, fps: UltraDisplayProfile.fps)
        }
        guard ProcessInfo.processInfo.systemUptime - lastAccess < 15, let format, !picture.isEmpty,
              let sample = try? AnnexB.lengthPrefixed(picture) else { return }
        let event = hls.append(sample: sample, keyframe: picture.contains(where: codec.isRandomAccess),
                               format: format, arrivalUs: DispatchTime.now().uptimeNanoseconds / 1000)
        if event == .ready { ready = true }
        if event == .keyframeNeeded { requestKeyframe() }
    }
    private func requestKeyframe() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastRequest >= 1 { lastRequest = now; onKeyframe?() }
    }
    func resource(_ path: String) -> (status: String, type: String, body: Data)? {
        if path == "/cluster" || path == "/cluster/" {
            lastAccess = ProcessInfo.processInfo.systemUptime
            return ("200 OK", "text/html; charset=utf-8", Self.page)
        }
        if path == "/cluster/ready" {
            lastAccess = ProcessInfo.processInfo.systemUptime
            requestKeyframe()
            return (ready ? "200 OK" : "202 Accepted", "text/plain", Data((ready ? master : "").utf8))
        }
        if let item = hls.resource(at: path) {
            lastAccess = ProcessInfo.processInfo.systemUptime
            requestKeyframe()
            return ("200 OK", item.type, item.body)
        }
        return nil
    }
    private static var page: Data {
        let title = CWL("Ultra 仪表盘"), waiting = CWL("等待 iPhone 仪表副屏画面"), unsupported = CWL("请用支持 HLS 的浏览器打开，例如 Safari。")
        return Data("""
        <!doctype html><html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(title)</title><style>html,body{margin:0;background:#101318;color:white;font:16px system-ui}main{min-height:100dvh;display:grid;align-content:center}video{width:100%;max-height:90vh}p{text-align:center}</style>
        <main><video controls autoplay muted playsinline aria-label="\(title)"></video><p role="status">\(waiting)</p></main>
        <script>const v=document.querySelector('video'),s=document.querySelector('p');let timer;
        function retry(){clearTimeout(timer);s.hidden=false;timer=setTimeout(check,1800)}
        async function check(){try{let r=await fetch('/cluster/ready',{cache:'no-store'});if(r.status===200){v.src=await r.text();v.play().catch(()=>{});return}}catch(e){}retry()}
        v.onplaying=()=>s.hidden=true;v.onerror=retry;if(v.canPlayType('application/vnd.apple.mpegurl'))check();else s.textContent='\(unsupported)';</script></html>
        """.utf8)
    }
}
