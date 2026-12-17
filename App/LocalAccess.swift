import Foundation
import Network
import SwiftUI

/// A short-lived self-discovery check. No device name, credentials or vehicle
/// info are advertised. All incoming streams are cancelled without any reads.
@MainActor final class LocalAccess: ObservableObject {
    static let service = "_nbstudio._tcp"
    @Published private(set) var running = false
    @Published private(set) var message = "先连上 Wi-Fi。可以不连车，单独检查 App 的联网权限。"
    private var browser:NWBrowser?
    private var listener:NWListener?
    private var deadline:DispatchWorkItem?
    private var token:UUID?
    private var blocked = false
    private var report:((String)->Void)?

    func start(_ log:@escaping (String)->Void) {
        guard !running,UIApplication.shared.applicationState == .active else {return}
        let id = UUID()
        token=id
        running=true
        blocked=false
        report=log
        message="正在检查联网权限。如果 iPhone 弹出提示，请点「允许」。"
        log("0.3.0 · 开始本地网络自检")
        do {
            let params=NWParameters.tcp
            params.requiredInterfaceType = .wifi
            let server=try NWListener(using:params)
            listener=server
            server.service=NWListener.Service(name:id.uuidString,type:Self.service)
            server.newConnectionHandler={ $0.cancel() }
            server.stateUpdateHandler={ [weak self] state in
                Task { @MainActor in
                    guard let self,self.token==id else {return}
                    switch state {
                    case .failed(let e),.waiting(let e): self.issue(e)
                    default:break
                    }
                }
            }
            let search=NWParameters()
            search.requiredInterfaceType = .wifi
            let b=NWBrowser(for:.bonjour(type:Self.service,domain:"local."),using:search)
            browser=b
            b.stateUpdateHandler={ [weak self] state in
                Task { @MainActor in
                    guard let self,self.token==id else {return}
                    switch state {
                    case .waiting(let e),.failed(let e):self.issue(e)
                    case .ready:self.blocked=false
                    default:break
                    }
                }
            }
            b.browseResultsChangedHandler={ [weak self] results,_ in
                guard results.contains(where:{ item in
                    if case let .service(name,_,_,_)=item.endpoint {return name==id.uuidString}
                    return false
                }) else {return}
                Task { @MainActor in
                    guard let self,self.token==id else {return}
                    self.finish("App 可以访问本地网络。接下来请连接仪表 Wi-Fi。")
                }
            }
            let timer=DispatchWorkItem { [weak self] in
                guard let self,self.token==id else {return}
                self.finish(self.blocked ? "App 没有本地网络权限。请到设置 → 隐私与安全性 → 本地网络里开启。" : "没能确认权限。请先连普通 Wi-Fi，再试一次。")
            }
            deadline=timer
            DispatchQueue.main.asyncAfter(deadline:.now()+20,execute:timer)
            b.start(queue:.main)
            server.start(queue:.main)
        } catch {finish("启动检查失败 · "+error.localizedDescription)}
    }
    private func issue(_ error:NWError) {
        if case .dns(let code)=error,code == -65570 {
            blocked=true
            message="请允许 App 访问本地网络。已经允许的话，可以稍等或重试。"
        } else {message="还没连上 Wi-Fi。请检查网络。"; report?(String(describing:error))}
        report?(message)
    }
    func finish(_ text:String="已停止本地网络检查") {
        guard running else {return}
        token=nil
        deadline?.cancel();deadline=nil
        browser?.cancel();browser=nil
        listener?.cancel();listener=nil
        running=false
        message=text
        report?(text);report=nil
    }
}
