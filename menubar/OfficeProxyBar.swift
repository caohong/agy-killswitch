import AppKit
import Darwin
import Foundation
import SystemConfiguration

// MARK: - Constants & Shared Config

struct ProxyEndpoint: Equatable, Sendable {
    let host: String
    let port: UInt16

    var hostPort: String { "\(host):\(port)" }

    static let fallback = ProxyEndpoint(host: "192.0.2.10", port: 1080)
}

enum Config {
    static let bundleIdentifier = "com.example.office-proxy-bar"
    static let launchAgentLabel = "com.example.office-proxy-bar"
    static let rootScriptPath = "/usr/local/libexec/office-proxy.sh"
    static let rootConfigPath = "/usr/local/libexec/office-proxy.conf"
    static let rootBypassPath = "/usr/local/libexec/office-proxy-bypass.txt"

    static var baseDir: URL {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            let parent = bundleURL.deletingLastPathComponent()
            let candidate = parent.appendingPathComponent("office-proxy.sh")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return parent
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/agy-killswitch")
    }

    static var localScriptPath: String {
        baseDir.appendingPathComponent("office-proxy.sh").path
    }

    static var localConfigPath: String {
        baseDir.appendingPathComponent("office-proxy.conf").path
    }

    static var localBypassPath: String {
        baseDir.appendingPathComponent("office-proxy-bypass.txt").path
    }

    static func loadProxyEndpoint() -> ProxyEndpoint {
        guard let raw = try? String(contentsOfFile: localConfigPath, encoding: .utf8) else {
            return .fallback
        }
        var parsedHost: String?
        var parsedPort: UInt16?
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let stripped = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let line = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                if val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
            }
            switch key {
            case "PROXY_HOST":
                if !val.isEmpty { parsedHost = val }
            case "PROXY_PORT":
                if let p = UInt16(val), p > 0 { parsedPort = p }
            default:
                break
            }
        }
        if let h = parsedHost, let p = parsedPort {
            return ProxyEndpoint(host: h, port: p)
        }
        return .fallback
    }

    static var passwordlessInstallerPath: String {
        baseDir.appendingPathComponent("menubar/install-passwordless.sh").path
    }

    static var appExecutablePath: String {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app",
           let exec = Bundle.main.executablePath {
            return exec
        }
        return baseDir
            .appendingPathComponent("OfficeProxyBar.app/Contents/MacOS/OfficeProxyBar")
            .path
    }

    static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    static var killSwitchStateURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".agy-killswitch/state")
    }

    static var killSwitchLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/agy-killswitch.log")
    }

    static var appLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/office-proxy-bar.log")
    }
}

// MARK: - Domain Models

enum ProxyAction: String, Sendable {
    case on
    case off
    case auto
}

enum ProxyMode: Equatable, Sendable {
    case officeOn
    case officePartial(httpOn: Bool, httpsOn: Bool)
    case off
    case other(description: String)

    var isSwitchOn: Bool {
        switch self {
        case .officeOn, .officePartial:
            return true
        case .off, .other:
            return false
        }
    }
}

struct ProxySnapshot: Equatable, Sendable {
    let mode: ProxyMode
    let primaryInterface: String?
    let primaryServiceName: String?
    let httpEnabled: Bool
    let httpHost: String
    let httpPort: Int
    let httpsEnabled: Bool
    let httpsHost: String
    let httpsPort: Int
    let bypassCount: Int
    let orphanedOfficeServices: [String]

    var isVPNDefaultRoute: Bool {
        primaryInterface?.hasPrefix("utun") == true
    }

    var serviceDisplay: String {
        switch (primaryServiceName, primaryInterface) {
        case let (name?, iface?) where !name.isEmpty:
            return "\(name) (\(iface))"
        case let (_, iface?) where iface.hasPrefix("utun"):
            return "VPN 隧道 (\(iface))"
        case let (_, iface?):
            return iface
        default:
            return "无默认网络路由"
        }
    }
}

enum ProbeResult: Equatable, Sendable {
    case unknown
    case probing
    case reachable(latencyMs: Int)
    case unreachable

    func subtitleText(endpoint: ProxyEndpoint) -> String {
        switch self {
        case .unknown:
            return endpoint.hostPort
        case .probing:
            return "\(endpoint.hostPort) · 正在探测…"
        case let .reachable(ms):
            return "\(endpoint.hostPort) · 可达 (\(ms)ms)"
        case .unreachable:
            return "\(endpoint.hostPort) · 不可达"
        }
    }
}

enum KillSwitchStatus: Equatable, Sendable {
    case runningSafe(pids: [Int32], lastLog: String?)
    case runningFrozen(pids: [Int32], lastLog: String?)
    case stopped(lastLog: String?)
}

enum PasswordlessStatus: Equatable, Sendable {
    case ready
    case outOfSync
    case notConfigured
}

enum ToggleOutcome: Sendable {
    case success(output: String, usedPasswordless: Bool)
    case cancelled
    case failure(message: String)
}

// MARK: - SystemConfiguration Reader

enum SystemProxyInspector {
    static func snapshot(using store: SCDynamicStore?, endpoint: ProxyEndpoint) -> ProxySnapshot {
        let activeStore = store ?? SCDynamicStoreCreate(nil, "OfficeProxyBarReader" as CFString, nil, nil)

        var httpEnabled = false
        var httpHost = ""
        var httpPort = 0
        var httpsEnabled = false
        var httpsHost = ""
        var httpsPort = 0
        var bypassCount = 0

        if let proxies = SCDynamicStoreCopyProxies(activeStore) as? [String: Any] {
            httpEnabled = (proxies[kSCPropNetProxiesHTTPEnable as String] as? Int ?? 0) != 0
            httpHost = proxies[kSCPropNetProxiesHTTPProxy as String] as? String ?? ""
            httpPort = proxies[kSCPropNetProxiesHTTPPort as String] as? Int ?? 0

            httpsEnabled = (proxies[kSCPropNetProxiesHTTPSEnable as String] as? Int ?? 0) != 0
            httpsHost = proxies[kSCPropNetProxiesHTTPSProxy as String] as? String ?? ""
            httpsPort = proxies[kSCPropNetProxiesHTTPSPort as String] as? Int ?? 0

            if let list = proxies[kSCPropNetProxiesExceptionsList as String] as? [String] {
                bypassCount = list.count
            }
        }

        var primaryInterface: String?
        var primaryServiceID: String?
        var primaryServiceName: String?

        if let s = activeStore,
           let ipv4 = SCDynamicStoreCopyValue(s, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
            primaryInterface = ipv4["PrimaryInterface"] as? String
            primaryServiceID = ipv4["PrimaryService"] as? String
        }

        if let s = activeStore, let serviceID = primaryServiceID,
           let setup = SCDynamicStoreCopyValue(s, "Setup:/Network/Service/\(serviceID)" as CFString) as? [String: Any] {
            primaryServiceName = setup[kSCPropUserDefinedName as String] as? String
        }

        let targetPort = Int(endpoint.port)
        let httpIsOffice = httpEnabled && httpHost == endpoint.host && httpPort == targetPort
        let httpsIsOffice = httpsEnabled && httpsHost == endpoint.host && httpsPort == targetPort

        let mode: ProxyMode
        if httpIsOffice && httpsIsOffice {
            mode = .officeOn
        } else if httpIsOffice || httpsIsOffice {
            mode = .officePartial(httpOn: httpIsOffice, httpsOn: httpsIsOffice)
        } else if !httpEnabled && !httpsEnabled {
            mode = .off
        } else {
            let desc: String
            if httpsEnabled && !httpsHost.isEmpty {
                desc = "\(httpsHost):\(httpsPort)"
            } else if httpEnabled && !httpHost.isEmpty {
                desc = "\(httpHost):\(httpPort)"
            } else {
                desc = "其他系统代理"
            }
            mode = .other(description: desc)
        }

        var orphanedServices: [String] = []
        if let s = activeStore,
           let keys = SCDynamicStoreCopyKeyList(s, "Setup:/Network/Service/.*/Proxies" as CFString) as? [String] {
            for key in keys {
                let parts = key.split(separator: "/")
                guard parts.count >= 4 else { continue }
                let svcID = String(parts[3])
                if svcID == primaryServiceID { continue }
                guard let dict = SCDynamicStoreCopyValue(s, key as CFString) as? [String: Any] else { continue }
                let hEn = (dict[kSCPropNetProxiesHTTPEnable as String] as? Int ?? 0) != 0
                let hHost = dict[kSCPropNetProxiesHTTPProxy as String] as? String ?? ""
                let sEn = (dict[kSCPropNetProxiesHTTPSEnable as String] as? Int ?? 0) != 0
                let sHost = dict[kSCPropNetProxiesHTTPSProxy as String] as? String ?? ""
                if (hEn && hHost == endpoint.host) || (sEn && sHost == endpoint.host) {
                    if let setup = SCDynamicStoreCopyValue(s, "Setup:/Network/Service/\(svcID)" as CFString) as? [String: Any],
                       let name = setup[kSCPropUserDefinedName as String] as? String {
                        orphanedServices.append(name)
                    } else {
                        orphanedServices.append(svcID)
                    }
                }
            }
        }

        return ProxySnapshot(
            mode: mode,
            primaryInterface: primaryInterface,
            primaryServiceName: primaryServiceName,
            httpEnabled: httpEnabled,
            httpHost: httpHost,
            httpPort: httpPort,
            httpsEnabled: httpsEnabled,
            httpsHost: httpsHost,
            httpsPort: httpsPort,
            bypassCount: bypassCount,
            orphanedOfficeServices: orphanedServices.sorted()
        )
    }
}

// MARK: - Non-Blocking TCP Reachability Probe

enum TCPProber {
    static func probe(host: String, port: UInt16, timeoutMs: Int32 = 1500) -> ProbeResult {
        let start = DispatchTime.now().uptimeNanoseconds

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resPtr: UnsafeMutablePointer<addrinfo>?
        let gai = host.withCString { hStr in
            String(port).withCString { pStr in
                Darwin.getaddrinfo(hStr, pStr, &hints, &resPtr)
            }
        }
        guard gai == 0, let firstAddr = resPtr else { return .unreachable }
        defer { Darwin.freeaddrinfo(firstAddr) }

        var cur: UnsafeMutablePointer<addrinfo>? = firstAddr
        while let info = cur {
            let ai = info.pointee
            let fd = Darwin.socket(ai.ai_family, ai.ai_socktype, ai.ai_protocol)
            if fd >= 0 {
                let flags = Darwin.fcntl(fd, F_GETFL, 0)
                if flags >= 0, Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 {
                    let connectResult = Darwin.connect(fd, ai.ai_addr, ai.ai_addrlen)
                    if connectResult == 0 {
                        Darwin.close(fd)
                        let elapsedMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))
                        return .reachable(latencyMs: elapsedMs)
                    }
                    if errno == EINPROGRESS {
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        if Darwin.poll(&pfd, 1, timeoutMs) > 0 {
                            var soError: Int32 = 0
                            var len = socklen_t(MemoryLayout<Int32>.size)
                            if Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0, soError == 0 {
                                Darwin.close(fd)
                                let elapsedMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))
                                return .reachable(latencyMs: elapsedMs)
                            }
                        }
                    }
                }
                Darwin.close(fd)
            }
            cur = ai.ai_next
        }
        return .unreachable
    }
}

// MARK: - Subprocess & Privilege Runner

struct ProcessOutput: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
}

enum ShellRunner {
    static func run(_ executable: String, arguments: [String]) -> ProcessOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/sbin:/sbin:/usr/bin:/bin"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return ProcessOutput(status: -1, stdout: "", stderr: error.localizedDescription)
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        let outStr = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ProcessOutput(status: proc.terminationStatus, stdout: outStr, stderr: errStr)
    }

    static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func shellSingleQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func runWithAdminPrompt(command: String) -> ToggleOutcome {
        let script = "do shell script \"\(appleScriptEscape(command))\" with administrator privileges"
        let res = run("/usr/bin/osascript", arguments: ["-e", script])
        if res.status == 0 {
            return .success(output: res.stdout, usedPasswordless: false)
        }
        let combined = [res.stderr, res.stdout].joined(separator: "\n")
        if combined.contains("-128") || combined.localizedCaseInsensitiveContains("User canceled") {
            return .cancelled
        }
        let msg = res.stderr.isEmpty ? (res.stdout.isEmpty ? "命令执行失败 (exit \(res.status))" : res.stdout) : res.stderr
        return .failure(message: msg)
    }

    static func checkPasswordlessStatus() -> PasswordlessStatus {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: Config.rootScriptPath) else {
            return .notConfigured
        }
        let probe = run("/usr/bin/sudo", arguments: ["-n", Config.rootScriptPath, "ping"])
        guard probe.status == 0, probe.stdout == "ok" else {
            return .notConfigured
        }
        let localScript = try? Data(contentsOf: URL(fileURLWithPath: Config.localScriptPath))
        let rootScript = try? Data(contentsOf: URL(fileURLWithPath: Config.rootScriptPath))
        let localConfig = try? Data(contentsOf: URL(fileURLWithPath: Config.localConfigPath))
        let rootConfig = try? Data(contentsOf: URL(fileURLWithPath: Config.rootConfigPath))
        let localBypass = try? Data(contentsOf: URL(fileURLWithPath: Config.localBypassPath))
        let rootBypass = try? Data(contentsOf: URL(fileURLWithPath: Config.rootBypassPath))
        if (localScript != nil && rootScript != nil && localScript != rootScript)
            || (localConfig != nil && localConfig != rootConfig)
            || (localBypass != nil && localBypass != rootBypass) {
            return .outOfSync
        }
        return .ready
    }

    static func executeProxyAction(_ action: ProxyAction) -> ToggleOutcome {
        let fm = FileManager.default

        // 1) Try passwordless root-owned helper first (instant, zero prompts)
        if fm.isExecutableFile(atPath: Config.rootScriptPath) {
            let res = run("/usr/bin/sudo", arguments: ["-n", Config.rootScriptPath, action.rawValue])
            if res.status == 0 {
                return .success(output: res.stdout, usedPasswordless: true)
            }
            let errLower = res.stderr.lowercased()
            let needsPassword = errLower.contains("password is required")
                || errLower.contains("a terminal is required")
                || errLower.contains("not allowed to execute")
                || errLower.contains("may not run sudo")
            if !needsPassword {
                // Script actually executed as root and reported a real runtime error (e.g. VPN active)
                let msg = res.stderr.isEmpty ? (res.stdout.isEmpty ? "脚本执行失败 (exit \(res.status))" : res.stdout) : res.stderr
                return .failure(message: msg)
            }
        }

        // 2) Fallback: native macOS administrator authorization dialog
        guard fm.fileExists(atPath: Config.localScriptPath) else {
            return .failure(message: "找不到脚本: \(Config.localScriptPath)")
        }
        let cmd = "\(shellSingleQuote(Config.localScriptPath)) \(action.rawValue)"
        return runWithAdminPrompt(command: cmd)
    }

    static func managePasswordless(install: Bool) -> ToggleOutcome {
        let installer = Config.passwordlessInstallerPath
        guard FileManager.default.fileExists(atPath: installer) else {
            return .failure(message: "找不到安装脚本: \(installer)")
        }
        let subcmd = install ? "install" : "uninstall"
        let user = NSUserName()
        let cmd = "/bin/bash \(shellSingleQuote(installer)) \(subcmd) \(shellSingleQuote(user)) \(shellSingleQuote(Config.localScriptPath))"
        return runWithAdminPrompt(command: cmd)
    }
}

// MARK: - Kill-Switch Status Reader

enum KillSwitchInspector {
    static func inspect() -> KillSwitchStatus {
        let pgrep = ShellRunner.run("/usr/bin/pgrep", arguments: ["-f", "agy-killswitch/watch.sh"])
        let pids: [Int32] = pgrep.stdout
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }

        let lastLog = readLastLogLine()

        guard !pids.isEmpty else {
            return .stopped(lastLog: lastLog)
        }

        let stateRaw = (try? String(contentsOf: Config.killSwitchStateURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stateRaw == "1" {
            return .runningFrozen(pids: pids, lastLog: lastLog)
        }
        return .runningSafe(pids: pids, lastLog: lastLog)
    }

    private static func readLastLogLine() -> String? {
        guard let handle = try? FileHandle(forReadingFrom: Config.killSwitchLogURL) else {
            return nil
        }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize > 0 else { return nil }
        let readLen: UInt64 = min(fileSize, 4096)
        try? handle.seek(toOffset: fileSize - readLen)
        guard let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
    }
}

// MARK: - LaunchAgent Manager

enum LaunchAgentManager {
    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: Config.launchAgentURL.path)
    }

    static func setEnabled(_ enabled: Bool) -> Result<Void, Error> {
        let uid = getuid()
        let domain = "gui/\(uid)"
        let target = "\(domain)/\(Config.launchAgentLabel)"

        if enabled {
            let plist: [String: Any] = [
                "Label": Config.launchAgentLabel,
                "ProgramArguments": [Config.appExecutablePath],
                "RunAtLoad": true,
                "KeepAlive": ["SuccessfulExit": false],
                "ProcessType": "Interactive",
                "StandardErrorPath": Config.appLogURL.path,
            ]
            do {
                let dir = Config.launchAgentURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: Config.launchAgentURL, options: .atomic)
                _ = ShellRunner.run("/bin/launchctl", arguments: ["enable", target])
                return .success(())
            } catch {
                return .failure(error)
            }
        } else {
            // Do NOT bootout self (would kill running app); removing plist + disabling stops future logins cleanly.
            _ = ShellRunner.run("/bin/launchctl", arguments: ["disable", target])
            do {
                if FileManager.default.fileExists(atPath: Config.launchAgentURL.path) {
                    try FileManager.default.removeItem(at: Config.launchAgentURL)
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }
}

// MARK: - Interactive Menu Header View

@MainActor
final class ProxyHeaderView: NSView {
    private let titleLabel = NSTextField(labelWithString: "Office Proxy")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let toggleSwitch = NSSwitch()
    private let spinner = NSProgressIndicator()

    var onToggle: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    private func setupUI() {
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        toggleSwitch.controlSize = .small
        toggleSwitch.target = self
        toggleSwitch.action = #selector(switchChanged(_:))
        toggleSwitch.translatesAutoresizingMaskIntoConstraints = false

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(badgeLabel)
        addSubview(subtitleLabel)
        addSubview(toggleSwitch)
        addSubview(spinner)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),

            badgeLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            badgeLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            subtitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -8),
            subtitleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),

            toggleSwitch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggleSwitch.centerYAnchor.constraint(equalTo: centerYAnchor),

            spinner.trailingAnchor.constraint(equalTo: toggleSwitch.leadingAnchor, constant: -8),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func update(
        snapshot: ProxySnapshot,
        endpoint: ProxyEndpoint,
        probe: ProbeResult,
        isBusy: Bool,
        pendingSwitchOn: Bool?
    ) {
        let displayOn = pendingSwitchOn ?? snapshot.mode.isSwitchOn
        toggleSwitch.state = displayOn ? .on : .off
        toggleSwitch.isEnabled = !isBusy

        if isBusy {
            spinner.startAnimation(nil)
            badgeLabel.stringValue = "切换中…"
            badgeLabel.textColor = .secondaryLabelColor
        } else {
            spinner.stopAnimation(nil)
            switch snapshot.mode {
            case .officeOn:
                if probe == .unreachable {
                    badgeLabel.stringValue = "已开启 · 不可达"
                    badgeLabel.textColor = .systemOrange
                } else {
                    badgeLabel.stringValue = "已开启"
                    badgeLabel.textColor = .systemGreen
                }
            case .officePartial:
                badgeLabel.stringValue = "部分开启"
                badgeLabel.textColor = .systemOrange
            case .off:
                badgeLabel.stringValue = "已关闭"
                badgeLabel.textColor = .secondaryLabelColor
            case .other:
                badgeLabel.stringValue = "外部代理"
                badgeLabel.textColor = .systemBlue
            }
        }

        subtitleLabel.stringValue = probe.subtitleText(endpoint: endpoint)
    }

    @objc private func switchChanged(_ sender: NSSwitch) {
        onToggle?(sender.state == .on)
    }
}

// MARK: - SCDynamicStore Callback Trampoline

private final class DynamicStoreBridge {
    nonisolated(unsafe) static weak var sharedController: AppController?
}

private let dynamicStoreCallback: SCDynamicStoreCallBack = { _, _, _ in
    DispatchQueue.main.async {
        DynamicStoreBridge.sharedController?.handleNetworkSystemEvent()
    }
}

// MARK: - Main App Controller

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let headerView = ProxyHeaderView(frame: NSRect(x: 0, y: 0, width: 310, height: 50))

    // Menu items kept as references for in-place live updates while menu is open
    private var headerMenuItem: NSMenuItem!
    private var serviceInfoItem: NSMenuItem!
    private var proxyDetailItem: NSMenuItem!
    private var orphanWarningItem: NSMenuItem!
    private var autoItem: NSMenuItem!
    private var onItem: NSMenuItem!
    private var offItem: NSMenuItem!
    private var ksHeaderItem: NSMenuItem!
    private var ksStatusItem: NSMenuItem!
    private var ksLogPreviewItem: NSMenuItem!
    private var ksOpenLogItem: NSMenuItem!
    private var refreshItem: NSMenuItem!
    private var editBypassItem: NSMenuItem!
    private var passwordlessItem: NSMenuItem!
    private var passwordlessRemoveItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private var openNetworkPrefsItem: NSMenuItem!
    private var quitItem: NSMenuItem!

    private var dynamicStore: SCDynamicStore?
    private var runLoopSource: CFRunLoopSource?
    private var debounceWorkItem: DispatchWorkItem?
    private var periodicTimer: Timer?

    private var endpoint: ProxyEndpoint = Config.loadProxyEndpoint()
    private var snapshot: ProxySnapshot = SystemProxyInspector.snapshot(using: nil, endpoint: Config.loadProxyEndpoint())
    private var probeResult: ProbeResult = .unknown
    private var killSwitchStatus: KillSwitchStatus = .stopped(lastLog: nil)
    private var passwordlessStatus: PasswordlessStatus = .notConfigured
    private var isBusy = false
    private var pendingSwitchOn: Bool?
    private var lastObservedInterface: String?
    private var isMenuOpen = false

    private let workQueue = DispatchQueue(label: "com.example.office-proxy-bar.worker", qos: .userInitiated)

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Single-instance guard
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Config.bundleIdentifier)
        if running.count > 1 {
            NSApp.terminate(nil)
            return
        }

        DynamicStoreBridge.sharedController = self
        setupStatusItem()
        buildMenu()
        setupDynamicStoreWatcher()
        setupPeriodicHealthTimer()

        refreshProxySnapshot(triggerProbe: true)
        refreshAuxiliaryStateAsync()
    }

    func applicationWillTerminate(_ notification: Notification) {
        periodicTimer?.invalidate()
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    // MARK: Setup

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(statusBarClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        headerView.autoresizingMask = [.width]
        headerView.onToggle = { [weak self] wantOn in
            self?.triggerProxyAction(wantOn ? .on : .off)
        }
        headerMenuItem = NSMenuItem()
        headerMenuItem.view = headerView
        menu.addItem(headerMenuItem)

        menu.addItem(.separator())

        serviceInfoItem = makeInfoItem("网络服务: 检测中…")
        proxyDetailItem = makeInfoItem("系统代理: 检测中…")
        orphanWarningItem = makeInfoItem("")
        orphanWarningItem.isHidden = true
        menu.addItem(serviceInfoItem)
        menu.addItem(proxyDetailItem)
        menu.addItem(orphanWarningItem)

        menu.addItem(.separator())

        autoItem = NSMenuItem(title: "智能切换 (Auto — 可达则开，否则关)", action: #selector(actionAuto), keyEquivalent: "a")
        autoItem.target = self
        autoItem.image = sfSymbol("bolt.horizontal.circle", color: nil)

        onItem = NSMenuItem(title: "开启代理 (On)", action: #selector(actionOn), keyEquivalent: "1")
        onItem.target = self

        offItem = NSMenuItem(title: "关闭代理 (Off)", action: #selector(actionOff), keyEquivalent: "0")
        offItem.target = self

        menu.addItem(autoItem)
        menu.addItem(onItem)
        menu.addItem(offItem)

        menu.addItem(.separator())

        ksHeaderItem = makeSectionHeader("Kill-Switch (watch.sh)")
        ksStatusItem = makeInfoItem("状态: 检测中…")
        ksLogPreviewItem = makeInfoItem("")
        ksLogPreviewItem.isHidden = true
        ksOpenLogItem = NSMenuItem(title: "查看 kill-switch 日志…", action: #selector(openKillSwitchLog), keyEquivalent: "")
        ksOpenLogItem.target = self

        menu.addItem(ksHeaderItem)
        menu.addItem(ksStatusItem)
        menu.addItem(ksLogPreviewItem)
        menu.addItem(ksOpenLogItem)

        menu.addItem(.separator())

        refreshItem = NSMenuItem(title: "刷新状态 & 探测代理", action: #selector(actionRefresh), keyEquivalent: "r")
        refreshItem.target = self

        editBypassItem = NSMenuItem(title: "编辑直连白名单 (office-proxy-bypass.txt)…", action: #selector(actionEditBypassList), keyEquivalent: "")
        editBypassItem.target = self

        passwordlessItem = NSMenuItem(title: "启用免密一键切换…", action: #selector(actionSetupPasswordless), keyEquivalent: "")
        passwordlessItem.target = self

        passwordlessRemoveItem = NSMenuItem(title: "移除免密权限配置…", action: #selector(actionRemovePasswordless), keyEquivalent: "")
        passwordlessRemoveItem.target = self
        passwordlessRemoveItem.isHidden = true

        launchAtLoginItem = NSMenuItem(title: "登录时自动启动", action: #selector(actionToggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginItem.target = self

        openNetworkPrefsItem = NSMenuItem(title: "打开系统网络设置…", action: #selector(actionOpenNetworkSettings), keyEquivalent: "")
        openNetworkPrefsItem.target = self

        menu.addItem(refreshItem)
        menu.addItem(editBypassItem)
        menu.addItem(passwordlessItem)
        menu.addItem(passwordlessRemoveItem)
        menu.addItem(launchAtLoginItem)
        menu.addItem(openNetworkPrefsItem)

        menu.addItem(.separator())

        quitItem = NSMenuItem(title: "退出 OfficeProxyBar", action: #selector(actionQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func makeInfoItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func makeSectionHeader(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) {
            return NSMenuItem.sectionHeader(title: title)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func setupDynamicStoreWatcher() {
        var context = SCDynamicStoreContext(
            version: 0,
            info: nil,
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        guard let store = SCDynamicStoreCreate(
            nil,
            "com.example.office-proxy-bar" as CFString,
            dynamicStoreCallback,
            &context
        ) else {
            return
        }
        self.dynamicStore = store

        let keys: [CFString] = [
            "State:/Network/Global/Proxies" as CFString,
            "State:/Network/Global/IPv4" as CFString,
        ]
        let patterns: [CFString] = [
            "Setup:/Network/Service/.*/Proxies" as CFString,
        ]
        SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray)

        if let source = SCDynamicStoreCreateRunLoopSource(nil, store, 0) {
            self.runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    private func setupPeriodicHealthTimer() {
        // Only probes when proxy is ON (to catch leaving the office with proxy still ON)
        periodicTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.snapshot.mode.isSwitchOn {
                    self.runProxyProbeAsync()
                }
            }
        }
    }

    // MARK: Event Handling

    func handleNetworkSystemEvent() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                let oldIface = self.lastObservedInterface
                self.refreshProxySnapshot(triggerProbe: false)
                let newIface = self.snapshot.primaryInterface
                if oldIface != newIface || self.snapshot.mode.isSwitchOn {
                    self.runProxyProbeAsync()
                }
            }
        }
        debounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    @objc private func statusBarClicked(_ sender: NSStatusBarButton) {
        if NSEvent.modifierFlags.contains(.option) {
            let target: ProxyAction = snapshot.mode.isSwitchOn ? .off : .on
            triggerProxyAction(target)
            return
        }
        statusItem.menu = menu
        sender.performClick(nil)
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        refreshProxySnapshot(triggerProbe: true)
        refreshAuxiliaryStateAsync()
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        statusItem.menu = nil
    }

    // MARK: State Refresh

    private func refreshProxySnapshot(triggerProbe: Bool) {
        let latest = Config.loadProxyEndpoint()
        let endpointChanged = latest != endpoint
        if endpointChanged {
            endpoint = latest
            probeResult = .unknown
        }
        snapshot = SystemProxyInspector.snapshot(using: dynamicStore, endpoint: endpoint)
        lastObservedInterface = snapshot.primaryInterface
        updateUI()
        if triggerProbe || endpointChanged {
            runProxyProbeAsync()
        }
    }

    private func runProxyProbeAsync() {
        let target = endpoint
        if probeResult == .unknown {
            probeResult = .probing
            updateUI()
        }
        workQueue.async { [weak self] in
            let res = TCPProber.probe(host: target.host, port: target.port, timeoutMs: 1500)
            DispatchQueue.main.async {
                guard let self, self.endpoint == target else { return }
                self.probeResult = res
                self.updateUI()
            }
        }
    }

    private func refreshAuxiliaryStateAsync() {
        workQueue.async { [weak self] in
            let ks = KillSwitchInspector.inspect()
            let pl = ShellRunner.checkPasswordlessStatus()
            DispatchQueue.main.async {
                guard let self else { return }
                self.killSwitchStatus = ks
                self.passwordlessStatus = pl
                self.updateUI()
            }
        }
    }

    // MARK: UI Rendering

    private func updateUI() {
        updateStatusBarButton()
        updateMenuItems()
    }

    private func updateStatusBarButton() {
        guard let button = statusItem.button else { return }

        let icon: NSImage?
        let titleText: String
        let tooltip: String

        if isBusy {
            icon = sfSymbol("arrow.triangle.2.circlepath", color: nil)
            titleText = " …"
            tooltip = "Office Proxy: 正在切换…"
        } else {
            switch snapshot.mode {
            case .officeOn:
                if probeResult == .unreachable {
                    icon = sfSymbol("exclamationmark.triangle.fill", color: .systemOrange)
                    titleText = " ON!"
                    tooltip = "Office Proxy: 已开启，但 \(endpoint.hostPort) 当前不可达！（Option+点击快速关闭）"
                } else {
                    icon = sfSymbol("network", color: .systemGreen)
                    titleText = " ON"
                    tooltip = "Office Proxy: 已开启 (\(endpoint.hostPort)) — Option+点击快速切换"
                }
            case .officePartial:
                icon = sfSymbol("network", color: .systemOrange)
                titleText = " PART"
                tooltip = "Office Proxy: 仅部分开启（HTTP/HTTPS 不一致）— Option+点击快速切换"
            case .off:
                icon = sfSymbol("network.slash", color: nil) ?? sfSymbol("network", color: nil)
                titleText = " OFF"
                tooltip = "Office Proxy: 已关闭（直连）— Option+点击快速开启"
            case let .other(desc):
                icon = sfSymbol("network", color: .systemBlue)
                titleText = " EXT"
                tooltip = "系统代理当前指向其他服务: \(desc)"
            }
        }

        button.image = icon
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold),
        ]
        button.attributedTitle = NSAttributedString(string: titleText, attributes: titleAttrs)
        button.toolTip = tooltip
    }

    private func updateMenuItems() {
        headerView.update(
            snapshot: snapshot,
            endpoint: endpoint,
            probe: probeResult,
            isBusy: isBusy,
            pendingSwitchOn: pendingSwitchOn
        )

        serviceInfoItem.title = "当前网络: \(snapshot.serviceDisplay)"

        switch snapshot.mode {
        case .officeOn:
            proxyDetailItem.title = "HTTP + HTTPS: 已开启 · \(snapshot.bypassCount) 条直连白名单"
        case let .officePartial(httpOn, httpsOn):
            proxyDetailItem.title = "状态不一致: HTTP=\(httpOn ? "开" : "关"), HTTPS=\(httpsOn ? "开" : "关")"
        case .off:
            proxyDetailItem.title = "系统代理: 未开启（直连）"
        case let .other(desc):
            proxyDetailItem.title = "当前外部系统代理: \(desc)"
        }

        if !snapshot.orphanedOfficeServices.isEmpty {
            let names = snapshot.orphanedOfficeServices.joined(separator: ", ")
            orphanWarningItem.title = "⚠ 其他网卡仍配置了办公代理: \(names)"
            orphanWarningItem.isHidden = false
        } else {
            orphanWarningItem.isHidden = true
        }

        // Toggle items
        autoItem.isEnabled = !isBusy
        onItem.isEnabled = !isBusy
        offItem.isEnabled = !isBusy
        onItem.state = (snapshot.mode == .officeOn) ? .on : .off
        offItem.state = (snapshot.mode == .off) ? .on : .off

        // Kill-Switch status section
        switch killSwitchStatus {
        case let .runningSafe(pids, lastLog):
            let pidStr = pids.map(String.init).joined(separator: ",")
            ksStatusItem.title = "运行中 (PID \(pidStr)) · 出口安全（已放行）"
            ksStatusItem.image = sfSymbol("checkmark.shield.fill", color: .systemGreen)
            applyLogPreview(lastLog)
        case let .runningFrozen(pids, lastLog):
            let pidStr = pids.map(String.init).joined(separator: ",")
            ksStatusItem.title = "运行中 (PID \(pidStr)) · 已冻结 Antigravity"
            ksStatusItem.image = sfSymbol("snowflake", color: .systemRed)
            applyLogPreview(lastLog)
        case let .stopped(lastLog):
            ksStatusItem.title = "未运行"
            ksStatusItem.image = sfSymbol("shield.slash", color: .secondaryLabelColor)
            applyLogPreview(lastLog)
        }
        ksOpenLogItem.isEnabled = FileManager.default.fileExists(atPath: Config.killSwitchLogURL.path)

        // Passwordless sudo status
        switch passwordlessStatus {
        case .ready:
            passwordlessItem.title = "免密一键切换已就绪 ✓"
            passwordlessItem.isEnabled = false
            passwordlessRemoveItem.isHidden = false
            passwordlessRemoveItem.isEnabled = !isBusy
        case .outOfSync:
            passwordlessItem.title = "同步更新免密脚本与配置…（本地文件有改动）"
            passwordlessItem.isEnabled = !isBusy
            passwordlessRemoveItem.isHidden = false
            passwordlessRemoveItem.isEnabled = !isBusy
        case .notConfigured:
            passwordlessItem.title = "启用免密一键切换…（一次授权）"
            passwordlessItem.isEnabled = !isBusy
            passwordlessRemoveItem.isHidden = true
        }

        launchAtLoginItem.state = LaunchAgentManager.isEnabled ? .on : .off
    }

    private func applyLogPreview(_ lastLog: String?) {
        guard let line = lastLog, !line.isEmpty else {
            ksLogPreviewItem.isHidden = true
            return
        }
        let clipped = line.count > 52 ? String(line.prefix(51)) + "…" : line
        ksLogPreviewItem.title = "最近: \(clipped)"
        ksLogPreviewItem.isHidden = false
    }

    private func sfSymbol(_ name: String, color: NSColor?) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: name) else {
            return nil
        }
        if let color {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
                .applying(.init(paletteColors: [color]))
            let styled = base.withSymbolConfiguration(cfg)
            styled?.isTemplate = false
            return styled
        } else {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            let styled = base.withSymbolConfiguration(cfg)
            styled?.isTemplate = true
            return styled
        }
    }

    // MARK: Actions

    private func triggerProxyAction(_ action: ProxyAction) {
        guard !isBusy else { return }
        isBusy = true
        switch action {
        case .on: pendingSwitchOn = true
        case .off: pendingSwitchOn = false
        case .auto: pendingSwitchOn = nil
        }
        if passwordlessStatus == .notConfigured && isMenuOpen {
            menu.cancelTracking()
        }
        updateUI()

        workQueue.async { [weak self] in
            let outcome = ShellRunner.executeProxyAction(action)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusy = false
                self.pendingSwitchOn = nil
                self.refreshProxySnapshot(triggerProbe: true)
                self.refreshAuxiliaryStateAsync()

                switch outcome {
                case .success:
                    break
                case .cancelled:
                    break
                case let .failure(message):
                    self.presentError(title: "切换 Office Proxy 失败", message: message)
                }
            }
        }
    }

    @objc private func actionOn() {
        triggerProxyAction(.on)
    }

    @objc private func actionOff() {
        triggerProxyAction(.off)
    }

    @objc private func actionAuto() {
        triggerProxyAction(.auto)
    }

    @objc private func actionRefresh() {
        probeResult = .probing
        refreshProxySnapshot(triggerProbe: true)
        refreshAuxiliaryStateAsync()
    }

    @objc private func actionSetupPasswordless() {
        guard !isBusy else { return }
        if isMenuOpen { menu.cancelTracking() }
        isBusy = true
        updateUI()

        workQueue.async { [weak self] in
            let outcome = ShellRunner.managePasswordless(install: true)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusy = false
                self.refreshAuxiliaryStateAsync()
                switch outcome {
                case .success:
                    self.presentInfo(
                        title: "免密一键切换已启用",
                        message: "已安装只读脚本与配置到 /usr/local/libexec/ 并配置受限 sudoers 规则。现在点击 ON / OFF 无需再输入密码。"
                    )
                case .cancelled:
                    break
                case let .failure(message):
                    self.presentError(title: "配置免密切换失败", message: message)
                }
            }
        }
    }

    @objc private func actionRemovePasswordless() {
        guard !isBusy else { return }
        if isMenuOpen { menu.cancelTracking() }
        isBusy = true
        updateUI()

        workQueue.async { [weak self] in
            let outcome = ShellRunner.managePasswordless(install: false)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusy = false
                self.refreshAuxiliaryStateAsync()
                switch outcome {
                case .success:
                    self.presentInfo(
                        title: "已移除免密配置",
                        message: "已删除 sudoers 规则与辅助脚本。后续切换将弹出系统管理员授权框。"
                    )
                case .cancelled:
                    break
                case let .failure(message):
                    self.presentError(title: "移除免密配置失败", message: message)
                }
            }
        }
    }

    @objc private func actionToggleLaunchAtLogin() {
        let next = !LaunchAgentManager.isEnabled
        if case let .failure(error) = LaunchAgentManager.setEnabled(next) {
            presentError(title: "更新开机自启失败", message: error.localizedDescription)
        }
        updateMenuItems()
    }

    @objc private func openKillSwitchLog() {
        NSWorkspace.shared.open(Config.killSwitchLogURL)
    }

    @objc private func actionEditBypassList() {
        NSWorkspace.shared.open(URL(fileURLWithPath: Config.localBypassPath))
    }

    @objc private func actionOpenNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func actionQuit() {
        NSApp.terminate(nil)
    }

    private func presentError(title: String, message: String) {
        if isMenuOpen { menu.cancelTracking() }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func presentInfo(title: String, message: String) {
        if isMenuOpen { menu.cancelTracking() }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}

// MARK: - Entry Point

@main
@MainActor
enum OfficeProxyBarMain {
    private static var retainedController: AppController?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let controller = AppController()
        retainedController = controller
        app.delegate = controller
        app.run()
    }
}
