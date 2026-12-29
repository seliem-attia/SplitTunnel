import Foundation

/// The Model Context Protocol, so AI assistants can use SplitTunnel directly: `splittunnelctl mcp`
/// reads one JSON-RPC message per line from stdin and answers on stdout.
///
/// Every tool is a splittunnelctl command, so an assistant can do exactly what the command line
/// can, with the same checks. Speaks the stateless revision 2026-07-28 and, for older clients,
/// the revisions that start with `initialize`.
public struct MCP {
    public static let version = "2026-07-28"
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    public struct Call {
        public var arguments: [String]
        public var input: String?
        init(_ arguments: [String], input: String? = nil) { self.arguments = arguments; self.input = input }
    }

    public struct Output {
        public var code: Int32
        public var text: String
        public init(code: Int32, text: String) { self.code = code; self.text = text }
    }

    struct BadArgument: Error { let message: String }

    enum Effect { case reads, changes, weakens }

    struct Tool {
        let name: String
        let title: String
        let about: String
        let effect: Effect
        var properties: [String: Any] = [:]
        var required: [String] = []
        let call: ([String: Any]) throws -> Call
    }

    public static let instructions = """
    Controls SplitTunnel on this Mac: chosen apps use a WireGuard VPN, the rest does not (or the other way round), \
    with a firewall that blocks leaks. Start with `status`. After changing apps, servers or mode, run `leak_test` and \
    only tell the user they are protected when every check passed; a check without an answer is not a pass. \
    Tools marked destructive can expose the user's real IP or delete data: use them only when the user asked for exactly that. \
    WireGuard files contain private keys: pass their path, never read or print their contents. \
    The user enters the Mac password in a macOS window, never in the chat.
    """

    // MARK: Tools

    private static func text(_ a: [String: Any], _ key: String) throws -> String {
        guard let v = a[key] as? String, !v.isEmpty else { throw BadArgument(message: "\(key) is missing (text).") }
        return v
    }

    private static func texts(_ a: [String: Any], _ key: String) throws -> [String] {
        guard let v = a[key] as? [String], !v.isEmpty, !v.contains("") else {
            throw BadArgument(message: "\(key) is missing (list of texts).")
        }
        return v
    }

    private static func flag(_ a: [String: Any], _ key: String) throws -> String {
        guard let v = a[key] as? Bool else { throw BadArgument(message: "\(key) is missing (true or false).") }
        return v ? "on" : "off"
    }

    private static func list(_ about: String) -> [String: Any] {
        ["type": "array", "items": ["type": "string"], "minItems": 1, "description": about]
    }

    private static func string(_ about: String, _ values: [String]? = nil) -> [String: Any] {
        var p: [String: Any] = ["type": "string", "description": about]
        if let values { p["enum"] = values }
        return p
    }

    private static let appForms = "Each app as a name (Safari), a path (/Applications/Foo.app) or a bundle id."

    /// Settings by name: the values `splittunnelctl set` takes.
    private static let settingNames = ["dns", "quit-apps", "fail-open", "notifications", "start-notice", "open-at-login"]

    static let tools: [Tool] = [
        Tool(name: "status", title: "Status",
             about: "Protection state, server in use, mode, selected apps, their connections through the VPN and all settings, as JSON. sleeping: true is fine: no selected app runs, the VPN connection wakes by itself.",
             effect: .reads) { _ in Call(["status", "--json"]) },
        Tool(name: "doctor", title: "Find problems",
             about: "Checks the installation and explains every problem together with its fix.",
             effect: .reads) { _ in Call(["doctor"]) },
        Tool(name: "leak_test", title: "Leak test",
             about: "Shows what a protected app reveals (IP over web, WebRTC and IPv6, name lookups) and tries to get past the firewall. Takes up to a minute. ok: yes, no or unknown (no answer, not a pass).",
             effect: .reads) { _ in Call(["leaktest", "--json"]) },
        Tool(name: "wait_until_protected", title: "Wait until protected",
             about: "Waits until the tunnel is up, for example after switching protection on.",
             effect: .reads,
             properties: ["seconds": ["type": "integer", "minimum": 1, "maximum": 120, "description": "Longest wait, default 60."] as [String: Any]]) { a in
                 Call(["wait", String(min(max(a["seconds"] as? Int ?? 60, 1), 120))])
             },
        Tool(name: "list_apps", title: "List apps",
             about: "Apps installed or running on this Mac and whether they are selected. Use it to find the right app before add_apps.",
             effect: .reads) { _ in Call(["apps", "--all", "--json"]) },
        Tool(name: "read_logs", title: "Read logs",
             about: "Last lines of the log of the background service or of the tunnel engine.",
             effect: .reads,
             properties: ["log": string("Which log, default helper.", ["helper", "engine"]),
                          "lines": ["type": "integer", "minimum": 1, "maximum": 1000, "description": "Default 50."] as [String: Any]]) { a in
                 Call(["logs", String(min(max(a["lines"] as? Int ?? 50, 1), 1000)), a["log"] as? String == "engine" ? "engine" : "helper"])
             },
        Tool(name: "list_servers", title: "List VPN servers",
             about: "Imported WireGuard servers with name and address (no keys).",
             effect: .reads) { _ in Call(["servers", "--json"]) },
        Tool(name: "measure_servers", title: "Measure VPN servers",
             about: "Response time of every server in milliseconds; 0 means no answer.",
             effect: .reads) { _ in Call(["ping", "--json"]) },
        Tool(name: "apply_setup", title: "Apply a setup",
             about: "Sets up everything in one step and waits until protected. Fields left out stay as they are; apps replaces the whole list.",
             effect: .weakens,
             properties: [
                "mode": string("only: only these apps use the VPN. except: everything except these apps.", ["only", "except"]),
                "apps": list(appForms),
                "servers": list("WireGuard .conf files to import: paths, * allowed."),
                "server": string("auto (fastest) or the name of a server."),
                "dns": ["type": "boolean", "description": "Resolve names inside the tunnel (recommended)."] as [String: Any],
                "quitApps": ["type": "boolean", "description": "Keep selected apps closed while they would not be protected (recommended)."] as [String: Any],
                "failOpenSeconds": ["type": "integer", "minimum": 0, "maximum": 600, "description": "0 (recommended): stay closed when the engine fails."] as [String: Any],
                "enabled": ["type": "boolean", "description": "Protection on or off."] as [String: Any],
             ]) { a in
                 let data = try JSONSerialization.data(withJSONObject: a)
                 return Call(["apply", "-"], input: String(decoding: data, as: UTF8.self))
             },
        Tool(name: "add_apps", title: "Add apps",
             about: "Adds apps to the list. In mode \"only\" they use the VPN from now on, in mode \"except\" they stop using it. " + appForms,
             effect: .changes, properties: ["apps": list(appForms)], required: ["apps"]) { a in Call(["add"] + (try texts(a, "apps"))) },
        Tool(name: "remove_apps", title: "Remove apps",
             about: "Removes apps from the list. In mode \"only\" they use the normal connection and show the real IP afterwards.",
             effect: .weakens, properties: ["apps": list(appForms)], required: ["apps"]) { a in Call(["remove"] + (try texts(a, "apps"))) },
        Tool(name: "set_mode", title: "Set mode",
             about: "only: only the selected apps use the VPN. except: everything uses it except the selected apps. The same list means the opposite after a change, so check the apps.",
             effect: .weakens, properties: ["mode": string("only or except", ["only", "except"])], required: ["mode"]) { a in Call(["mode", try text(a, "mode")]) },
        Tool(name: "set_protection", title: "Protection on or off",
             about: "Switches protection on or off. Off means every app shows the real IP.",
             effect: .weakens, properties: ["on": ["type": "boolean"]], required: ["on"]) { a in Call([try flag(a, "on")]) },
        Tool(name: "pause", title: "Pause",
             about: "Mode \"except\" only: everything uses the normal connection for some minutes, for a hotel or train login page.",
             effect: .weakens,
             properties: ["minutes": ["type": "integer", "minimum": 1, "maximum": 60, "description": "Default 10."] as [String: Any]]) { a in
                 Call(["pause", String(min(max(a["minutes"] as? Int ?? 10, 1), 60))])
             },
        Tool(name: "resume", title: "End pause", about: "Ends a pause at once.", effect: .changes) { _ in Call(["resume"]) },
        Tool(name: "import_servers", title: "Import VPN servers",
             about: "Imports WireGuard .conf files. Give the paths; do not read the files, they contain a private key.",
             effect: .changes, properties: ["files": list("Paths of the .conf files.")], required: ["files"]) { a in Call(["import"] + (try texts(a, "files"))) },
        Tool(name: "remove_server", title: "Remove a VPN server",
             about: "Deletes an imported server together with its key.",
             effect: .weakens, properties: ["name": string("Name from list_servers.")], required: ["name"]) { a in Call(["remove-server", try text(a, "name")]) },
        Tool(name: "use_server", title: "Choose the VPN server",
             about: "auto for the fastest reachable server, or the name of one server.",
             effect: .changes, properties: ["name": string("auto or a name from list_servers.")], required: ["name"]) { a in Call(["use", try text(a, "name")]) },
        Tool(name: "preferences", title: "App preferences",
             about: "Whether the menu bar app shows notifications and opens at login, and whether macOS allows its notifications (macOSNotifications: allowed, blocked, not asked), as JSON.",
             effect: .reads) { _ in Call(["preferences", "--json"]) },
        Tool(name: "change_setting", title: "Change a setting",
             about: "dns (on/off, recommended on), quit-apps (on/off, recommended on), fail-open (never, or 10 to 600 seconds; recommended never), notifications (on/off, all of them), start-notice (on/off, confirms protection when a selected app starts), open-at-login (on/off).",
             effect: .weakens,
             properties: ["name": string("Setting", settingNames), "value": string("on, off, never or seconds")],
             required: ["name", "value"]) { a in Call(["set", try text(a, "name"), try text(a, "value")]) },
        Tool(name: "install_helper", title: "Install or update the background service",
             about: "Opens a macOS window in which the user enters the Mac password, and waits for it. Tell the user first.",
             effect: .changes) { _ in Call(["install-helper"]) },
        Tool(name: "uninstall_helper", title: "Uninstall",
             about: "Removes the background service, the firewall rules, all settings and all imported servers. Opens a macOS password window. Every app shows the real IP afterwards.",
             effect: .weakens) { _ in Call(["uninstall"]) },
    ]

    private static func describe(_ t: Tool) -> [String: Any] {
        ["name": t.name, "title": t.title, "description": t.about,
         "inputSchema": ["type": "object", "properties": t.properties, "required": t.required, "additionalProperties": false] as [String: Any],
         "annotations": ["title": t.title, "readOnlyHint": t.effect == .reads, "destructiveHint": t.effect == .weakens,
                         "idempotentHint": t.effect != .weakens, "openWorldHint": false] as [String: Any]]
    }

    // MARK: Messages

    /// Request id of a cancellation, if the message is one.
    public static func cancelled(_ line: Data) -> String? {
        guard let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              m["method"] as? String == "notifications/cancelled",
              let id = (m["params"] as? [String: Any])?["requestId"] else { return nil }
        return key(id)
    }

    public static func requestID(_ line: Data) -> String? {
        guard let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = m["id"] else { return nil }
        return key(id)
    }

    private static func key(_ id: Any) -> String { id is String ? "s:\(id)" : "n:\(id)" }

    /// The answer to one message, nil for notifications. `run` executes a splittunnelctl command.
    public static func answer(_ line: Data, run: (Call) -> Output) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: line) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"] as [String: Any]])
        }
        guard let m = object as? [String: Any], let method = m["method"] as? String else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid request"] as [String: Any]])
        }
        guard let id = m["id"], !(id is NSNull) else { return nil }
        let params = m["params"] as? [String: Any] ?? [:]
        let asked = (params["_meta"] as? [String: Any])?["io.modelcontextprotocol/protocolVersion"] as? String
        let modern = asked != nil || method == "server/discover"
        let info: [String: Any] = ["name": "splittunnel", "title": "SplitTunnel", "version": Paths.version]

        func fail(_ code: Int, _ message: String, _ data: [String: Any]? = nil) -> Data? {
            var e: [String: Any] = ["code": code, "message": message]
            if let data { e["data"] = data }
            return encode(["jsonrpc": "2.0", "id": id, "error": e])
        }
        func reply(_ body: [String: Any], cache: Bool = false) -> Data? {
            var r = body
            if modern {
                r["resultType"] = "complete"
                r["_meta"] = ["io.modelcontextprotocol/serverInfo": info]
                if cache { r["ttlMs"] = 3_600_000; r["cacheScope"] = "public" }
            }
            return encode(["jsonrpc": "2.0", "id": id, "result": r])
        }

        if let asked, asked != version {
            return fail(-32022, "Unsupported protocol version", ["supported": [version], "requested": asked])
        }
        switch method {
        case "server/discover":
            return reply(["supportedVersions": [version], "capabilities": ["tools": [String: Any]()], "instructions": instructions], cache: true)
        case "initialize":
            let wanted = params["protocolVersion"] as? String ?? ""
            return reply(["protocolVersion": legacyVersions.contains(wanted) ? wanted : legacyVersions[0],
                          "capabilities": ["tools": [String: Any]()], "serverInfo": info, "instructions": instructions])
        case "ping":
            return reply([:])
        case "tools/list":
            return reply(["tools": tools.map(describe)], cache: true)
        case "tools/call":
            guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
                return fail(-32602, "Unknown tool: \(params["name"] as? String ?? "")")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            func result(_ text: String, error: Bool) -> Data? {
                reply(["content": [["type": "text", "text": text]], "isError": error])
            }
            if let extra = arguments.keys.sorted().first(where: { tool.properties[$0] == nil }) {
                return result("Unknown argument \(extra). Allowed: \(tool.properties.keys.sorted().joined(separator: ", ")).", error: true)
            }
            do {
                let out = run(try tool.call(arguments))
                // 2 = it worked, but the Mac is not protected or a check did not pass: an answer, not an error.
                let note = out.code == 2 ? "\n(Not protected, or not every check passed.)" : ""
                return result((out.text.isEmpty ? "done" : out.text) + note, error: out.code != 0 && out.code != 2)
            } catch let e as BadArgument {
                return result(e.message, error: true)
            } catch {
                return result("Invalid arguments.", error: true)
            }
        default:
            return fail(-32601, "Method not found: \(method)")
        }
    }

    private static func encode(_ o: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
