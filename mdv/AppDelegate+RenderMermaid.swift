import Foundation

extension AppDelegate {
    static func renderMermaidReply(
        path: String,
        out: String,
        renderer: MermaidImageRendering,
        reply: @escaping (CLISocketServer.Reply) -> Void
    ) {
        guard let data = FileManager.default.contents(atPath: path),
              let source = String(data: data, encoding: .utf8) else {
            reply(CLISocketServer.Reply(status: 500, body: "cannot read \(path)\n"))
            return
        }
        renderer.render(source: source) { result in
            switch result {
            case .success(let png):
                do {
                    try png.write(to: URL(fileURLWithPath: out), options: .atomic)
                    reply(CLISocketServer.Reply(status: 200, body: "\(out)\n"))
                } catch {
                    reply(CLISocketServer.Reply(status: 500, body: "cannot write \(out)\n"))
                }
            case .failure(.syntax(let message)):
                reply(CLISocketServer.Reply(status: 422, body: "\(message)\n"))
            case .failure(.failed(let message)):
                reply(CLISocketServer.Reply(status: 500, body: "\(message)\n"))
            }
        }
    }
}
