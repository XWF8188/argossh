import Foundation
import CryptoKit
import Citadel
import NIOCore
import NIOSSH

/// host key 的本地记录（TOFU：首次连接记下，之后不一致就拒绝）。
enum HostKeyStore {
    private static func key(host: String, port: Int) -> String {
        "hostkey.\(host.lowercased()):\(port)"
    }

    static func storedKey(host: String, port: Int) -> String? {
        UserDefaults.standard.string(forKey: key(host: host, port: port))
    }

    static func store(_ publicKey: String, host: String, port: Int) {
        UserDefaults.standard.set(publicKey, forKey: key(host: host, port: port))
    }

    static func forget(host: String, port: Int) {
        UserDefaults.standard.removeObject(forKey: key(host: host, port: port))
    }

    /// OpenSSH 风格指纹：SHA256:<base64>（去掉末尾 =）。
    static func fingerprint(ofOpenSSHPublicKey publicKey: String) -> String {
        let parts = publicKey.split(separator: " ")
        guard parts.count >= 2, let data = Data(base64Encoded: String(parts[1])) else {
            return publicKey
        }
        let digest = SHA256.hash(data: data)
        let base64 = Data(digest).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:\(base64)"
    }
}

struct HostKeyMismatchError: Error {}

/// Citadel 的 .custom 委托入口：把服务器出示的 host key 和本地记录比对。
final class TOFUHostKeyDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    enum Outcome {
        case firstSeen(fingerprint: String)
        case matched(fingerprint: String)
        case mismatched(storedFingerprint: String, presentedFingerprint: String)
    }

    private let host: String
    private let port: Int
    private let lock = NSLock()
    private var _outcome: Outcome?

    var outcome: Outcome? {
        lock.lock()
        defer { lock.unlock() }
        return _outcome
    }

    init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = String(openSSHPublicKey: hostKey)
        let fingerprint = HostKeyStore.fingerprint(ofOpenSSHPublicKey: presented)

        if let stored = HostKeyStore.storedKey(host: host, port: port) {
            if stored == presented {
                setOutcome(.matched(fingerprint: fingerprint))
                validationCompletePromise.succeed(())
            } else {
                setOutcome(.mismatched(
                    storedFingerprint: HostKeyStore.fingerprint(ofOpenSSHPublicKey: stored),
                    presentedFingerprint: fingerprint
                ))
                validationCompletePromise.fail(HostKeyMismatchError())
            }
        } else {
            HostKeyStore.store(presented, host: host, port: port)
            setOutcome(.firstSeen(fingerprint: fingerprint))
            validationCompletePromise.succeed(())
        }
    }

    private func setOutcome(_ outcome: Outcome) {
        lock.lock()
        _outcome = outcome
        lock.unlock()
    }
}

/// 双凭据回退委托：按服务器设定的优先顺序逐个尝试私钥/密码。
/// 第一种被服务器拒绝（或服务器根本不提供这种登录方式）时自动试下一种；
/// 两种都失败才让连接报错。记录尝试/跳过情况，供界面提示与错误文案使用。
final class SSHFallbackAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let username: String
    private let password: String?
    private let parsedKey: SSHPrivateKeyParser.Parsed?
    private let lock = NSLock()
    private var queue: [SSHAuthKind]
    private var _attempted: [SSHAuthKind] = []
    private var _skipped: [SSHAuthKind] = []

    init(username: String, credentials: SSHCredentials, parsedKey: SSHPrivateKeyParser.Parsed?) {
        self.username = username
        self.password = credentials.password
        self.parsedKey = parsedKey
        // 私钥解析失败且已降级为只用密码时，队列里不再放私钥
        self.queue = credentials.orderedKinds.filter { kind in
            kind == .password || parsedKey != nil
        }
    }

    var attemptedKinds: [SSHAuthKind] {
        lock.lock(); defer { lock.unlock() }
        return _attempted
    }

    var skippedKinds: [SSHAuthKind] {
        lock.lock(); defer { lock.unlock() }
        return _skipped
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        lock.lock()
        var offer: NIOSSHUserAuthenticationOffer?
        while !queue.isEmpty {
            let kind = queue.removeFirst()
            switch kind {
            case .privateKey:
                guard availableMethods.contains(.publicKey), let parsedKey else {
                    _skipped.append(kind)
                    continue
                }
                _attempted.append(kind)
                offer = NIOSSHUserAuthenticationOffer(
                    username: username, serviceName: "",
                    offer: .privateKey(.init(privateKey: parsedKey.nioKey)))
            case .password:
                guard availableMethods.contains(.password), let password, !password.isEmpty else {
                    _skipped.append(kind)
                    continue
                }
                _attempted.append(kind)
                offer = NIOSSHUserAuthenticationOffer(
                    username: username, serviceName: "",
                    offer: .password(.init(password: password)))
            }
            break
        }
        lock.unlock()
        // nil = 没有更多方式可试，连接以认证失败结束
        nextChallengePromise.succeed(offer)
    }
}

/// SSH 执行过程抛给界面的事件。
enum SSHRunEvent {
    case log(String)          // 一段原始输出（可能不以换行结尾）
    case notice(String)       // App 自己的提示，如 host key 指纹
    case finished             // 命令正常结束（退出码 0）
    case failed(String)       // 中文大白话错误
}

enum SSHService {
    /// 从 Keychain 读一台服务器的登录凭据（密码+私钥+口令+优先顺序）。
    /// 两种都没存时抛中文错误；私钥内容不在这里解析（连接时解析，失败可回退密码）。
    static func credentials(for server: ServerProfile) throws -> SSHCredentials {
        let credentials = SSHCredentials(
            password: KeychainStore.password(for: server.id),
            privateKey: KeychainStore.privateKey(for: server.id),
            privateKeyPassphrase: KeychainStore.privateKeyPassphrase(for: server.id),
            priority: server.authPriority
        )
        guard !credentials.orderedKinds.isEmpty else {
            throw SSHCredentialError(message: L10n.c("svc.noCredentials"))
        }
        return credentials
    }

    /// 连接服务器并流式执行命令（凭据自动从 Keychain 读）。
    static func run(server: ServerProfile, command: String,
                    logOperation: String = "ssh.execute",
                    logOnSuccess: Bool = true) -> AsyncStream<SSHRunEvent> {
        do {
            return run(server: server, credentials: try credentials(for: server),
                       command: command, logOperation: logOperation,
                       logOnSuccess: logOnSuccess)
        } catch {
            AppLog.failure(.ssh, operation: logOperation,
                           serverName: server.name, error: error)
            let message = (error as? LocalizedError)?.errorDescription ?? L10n.c("svc.credentialsReadFailed")
            return AsyncStream { continuation in
                continuation.yield(.failed(message))
                continuation.finish()
            }
        }
    }

    /// 连接服务器并流式执行命令。取消订阅（界面点断开）会断开 SSH。
    /// 命令统一用 bash -c 包一层，保证 <(curl ...) 进程替换在任何登录 shell 下都能跑。
    /// 登录按凭据优先顺序尝试，第一种被拒绝自动回退第二种。
    static func run(server: ServerProfile, credentials: SSHCredentials, command: String,
                    logOperation: String = "ssh.execute",
                    logOnSuccess: Bool = true) -> AsyncStream<SSHRunEvent> {
        AsyncStream { continuation in
            let task = Task {
                let logStart = Date()
                // 先解析私钥：解析失败且存了密码时降级为只用密码并明说；
                // 没存密码则直接报私钥解析错误，不连服务器。
                var parsedKey: SSHPrivateKeyParser.Parsed?
                var keyProblem: String?
                if let privateKey = credentials.privateKey,
                   !privateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    do {
                        parsedKey = try SSHPrivateKeyParser.parse(
                            privateKey: privateKey,
                            passphrase: credentials.privateKeyPassphrase)
                    } catch {
                        keyProblem = (error as? LocalizedError)?.errorDescription
                            ?? L10n.c("svc.keyParseFailed")
                    }
                }
                let hasPassword = !(credentials.password ?? "").isEmpty
                if parsedKey == nil, keyProblem != nil, !hasPassword {
                    AppLog.record(.ssh, .error, operation: logOperation,
                                  serverName: server.name, success: false,
                                  errorCode: "privateKeyParseFailed",
                                  durationMs: AppLogStore.durationMs(since: logStart))
                    continuation.yield(.failed(keyProblem ?? L10n.c("svc.keyParseFailed")))
                    continuation.finish()
                    return
                }

                let delegate = TOFUHostKeyDelegate(host: server.host, port: server.port)
                let authDelegate = SSHFallbackAuthDelegate(
                    username: server.username, credentials: credentials, parsedKey: parsedKey)
                var settings = SSHClientSettings(
                    host: server.host,
                    port: server.port,
                    authenticationMethod: { .custom(authDelegate) },
                    hostKeyValidator: .custom(delegate)
                )
                settings.connectTimeout = .seconds(20)
                // 启用全部算法（含 AES-CTR、DH group14、RSA 主机密钥等兼容项）：
                // 有些服务器 SSH 配置只提供这些，默认集会 keyExchangeNegotiationFailure。
                // 协商优先选现代算法，兼容项只在服务器别无选择时才用上。
                var algorithms = SSHAlgorithms.all
                // .all 只带老的 ssh-rsa（SHA-1）；再补 rsa-sha2-256/512，
                // 只有 RSA 主机密钥的服务器也能直连，不用手动补 ed25519。
                // rsa-sha2-256 同时是 RSA 私钥登录的签名算法。
                algorithms.publicKeyAlgorihtms = .add([
                    (Insecure.RSA.PublicKey.self, Insecure.RSA.Signature.self),
                    (RSASHA256PublicKey.self, RSASHA256Signature.self),
                    (RSASHA512PublicKey.self, RSASHA512Signature.self),
                ])
                settings.algorithms = algorithms

                var client: SSHClient?
                do {
                    if let keyProblem {
                        continuation.yield(.notice(L10n.cf("svc.keyUnusableUsePassword", keyProblem)))
                    } else if credentials.orderedKinds.count > 1 {
                        let first = credentials.orderedKinds[0].displayName
                        let second = credentials.orderedKinds[1].displayName
                        continuation.yield(.notice(L10n.cf("svc.loginOrder", first, second)))
                    }
                    continuation.yield(.notice(L10n.cf("svc.connecting", server.host, server.port)))
                    let connected = try await SSHClient.connect(to: settings)
                    client = connected

                    switch delegate.outcome {
                    case .firstSeen(let fingerprint):
                        continuation.yield(.notice(L10n.cf("svc.firstSeenFingerprintLong", fingerprint)))
                    case .matched(let fingerprint):
                        continuation.yield(.notice(L10n.cf("svc.fingerprintOK", fingerprint)))
                    case .mismatched, .none:
                        break
                    }
                    let attempted = authDelegate.attemptedKinds
                    if attempted.count > 1, let used = attempted.last {
                        let failed = attempted.dropLast().map(\.displayName).joined(separator: L10n.c("svc.listSeparator"))
                        continuation.yield(.notice(L10n.cf("svc.authFallback", failed, used.displayName)))
                    } else if let used = attempted.last, credentials.orderedKinds.count > 1 {
                        continuation.yield(.notice(L10n.cf("svc.loggedInWith", used.displayName)))
                    }

                    continuation.yield(.notice(L10n.c("svc.connectedExecuting")))
                    let wrapped = "bash -c \(CommandBuilder.shellQuoted(command))"
                    let stream = try await connected.executeCommandStream(wrapped)
                    for try await event in stream {
                        try Task.checkCancellation()
                        switch event {
                        case .stdout(let buffer), .stderr(let buffer):
                            let text = String(decoding: buffer.readableBytesView, as: UTF8.self)
                            if !text.isEmpty {
                                continuation.yield(.log(text))
                            }
                        }
                    }
                    if logOnSuccess {
                        AppLog.success(.ssh, operation: logOperation,
                                       serverName: server.name, since: logStart)
                    }
                    continuation.yield(.finished)
                } catch is CancellationError {
                    AppLog.record(.ssh, .warning, operation: logOperation,
                                  serverName: server.name, success: false,
                                  errorCode: "cancelled",
                                  durationMs: AppLogStore.durationMs(since: logStart))
                    continuation.yield(.failed(L10n.c("svc.disconnectedScriptMayRun")))
                } catch {
                    AppLog.failure(.ssh, operation: logOperation,
                                   serverName: server.name, error: error,
                                   since: logStart)
                    continuation.yield(.failed(friendlyMessage(
                        for: error, delegate: delegate, server: server,
                        authDelegate: authDelegate, keyProblem: keyProblem)))
                }

                if let client {
                    try? await client.close()
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    struct StatusError: Error {
        let message: String
    }

    /// 真 PTY 交互终端连接（v1.1.1）：请求 PTY + shell 长连接，
    /// 输入字节直达服务器 PTY（Ctrl+C 是真 SIGINT，vim/top 可用），
    /// 窗口尺寸变化发 WindowChangeRequest。断开 = 取消任务关通道。
    final class TerminalConnection: @unchecked Sendable {
        private let lock = NSLock()
        private var writer: TTYStdinWriter?
        private var task: Task<Void, Never>?

        fileprivate func attach(writer: TTYStdinWriter) {
            lock.lock(); self.writer = writer; lock.unlock()
        }

        fileprivate func attach(task: Task<Void, Never>) {
            lock.lock(); self.task = task; lock.unlock()
        }

        func send(_ data: Data) {
            lock.lock(); let writer = self.writer; lock.unlock()
            guard let writer, !data.isEmpty else { return }
            Task { try? await writer.write(ByteBuffer(bytes: data)) }
        }

        func resize(cols: Int, rows: Int) {
            lock.lock(); let writer = self.writer; lock.unlock()
            guard let writer else { return }
            Task {
                try? await writer.changeSize(
                    cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
            }
        }

        func close() {
            lock.lock(); let task = self.task; lock.unlock()
            task?.cancel()
        }
    }

    static func openTerminal(
        server: ServerProfile, cols: Int, rows: Int,
        onData: @escaping @Sendable (Data) -> Void,
        onNotice: @escaping @Sendable (String) -> Void,
        onEnd: @escaping @Sendable (String?) -> Void
    ) -> TerminalConnection {
        let connection = TerminalConnection()
        let task = Task {
            let logStart = Date()
            var logConnected = false
            var client: SSHClient?
            var delegate: TOFUHostKeyDelegate?
            var authDelegate: SSHFallbackAuthDelegate?
            var keyProblem: String?
            do {
                let credentials = try credentials(for: server)
                var parsedKey: SSHPrivateKeyParser.Parsed?
                if let privateKey = credentials.privateKey,
                   !privateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    do {
                        parsedKey = try SSHPrivateKeyParser.parse(
                            privateKey: privateKey,
                            passphrase: credentials.privateKeyPassphrase)
                    } catch {
                        keyProblem = (error as? LocalizedError)?.errorDescription
                            ?? L10n.c("svc.keyParseFailed")
                    }
                }
                let hasPassword = !(credentials.password ?? "").isEmpty
                if parsedKey == nil, keyProblem != nil, !hasPassword {
                    AppLog.record(.ssh, .error, operation: "ssh.terminal",
                                  serverName: server.name, success: false,
                                  errorCode: "privateKeyParseFailed",
                                  durationMs: AppLogStore.durationMs(since: logStart))
                    onEnd(keyProblem ?? L10n.c("svc.keyParseFailed"))
                    return
                }
                let hostDelegate = TOFUHostKeyDelegate(host: server.host, port: server.port)
                delegate = hostDelegate
                let fallback = SSHFallbackAuthDelegate(
                    username: server.username, credentials: credentials, parsedKey: parsedKey)
                authDelegate = fallback
                var settings = SSHClientSettings(
                    host: server.host,
                    port: server.port,
                    authenticationMethod: { .custom(fallback) },
                    hostKeyValidator: .custom(hostDelegate)
                )
                settings.connectTimeout = .seconds(20)
                var algorithms = SSHAlgorithms.all
                algorithms.publicKeyAlgorihtms = .add([
                    (Insecure.RSA.PublicKey.self, Insecure.RSA.Signature.self),
                    (RSASHA256PublicKey.self, RSASHA256Signature.self),
                    (RSASHA512PublicKey.self, RSASHA512Signature.self),
                ])
                settings.algorithms = algorithms
                if let keyProblem {
                    onNotice(L10n.cf("svc.keyUnusableUsePasswordShort", keyProblem))
                }
                onNotice(L10n.cf("svc.connecting", server.host, server.port))
                let connected = try await SSHClient.connect(to: settings)
                client = connected
                if case .firstSeen(let fingerprint) = hostDelegate.outcome {
                    onNotice(L10n.cf("svc.firstSeenFingerprintShort", fingerprint))
                }
                let request = SSHChannelRequestEvent.PseudoTerminalRequest(
                    wantReply: true,
                    term: "xterm-256color",
                    terminalCharacterWidth: cols,
                    terminalRowHeight: rows,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0,
                    terminalModes: .init([.ECHO: 1])
                )
                try await connected.withPTY(request) { inbound, outbound in
                    logConnected = true
                    AppLog.success(.ssh, operation: "ssh.terminal",
                                   serverName: server.name, since: logStart)
                    connection.attach(writer: outbound)
                    onNotice(L10n.c("svc.connected"))
                    for try await output in inbound {
                        try Task.checkCancellation()
                        switch output {
                        case .stdout(let buffer), .stderr(let buffer):
                            onData(Data(buffer.readableBytesView))
                        }
                    }
                }
                onEnd(nil)
            } catch is CancellationError {
                // 已连接后用户主动断开是正常操作，不记失败；连接中取消记警告
                if !logConnected {
                    AppLog.record(.ssh, .warning, operation: "ssh.terminal",
                                  serverName: server.name, success: false,
                                  errorCode: "cancelled",
                                  durationMs: AppLogStore.durationMs(since: logStart))
                }
                onEnd(L10n.c("svc.disconnected"))
            } catch {
                AppLog.failure(.ssh, operation: "ssh.terminal",
                               serverName: server.name, error: error,
                               since: logStart)
                if let delegate {
                    onEnd(friendlyMessage(
                        for: error, delegate: delegate, server: server,
                        authDelegate: authDelegate, keyProblem: keyProblem))
                } else {
                    onEnd((error as? LocalizedError)?.errorDescription
                        ?? L10n.cf("svc.connectFailed", String(reflecting: error)))
                }
            }
            if let client {
                try? await client.close()
            }
        }
        connection.attach(task: task)
        return connection
    }

    /// 拉一台服务器的实时状态（CPU/内存/硬盘/网速/负载/运行时间）。
    /// 登录走与部署/AI 工具相同的双凭据回退认证。
    static func fetchStatus(server: ServerProfile) async throws -> ServerStatus {
        var output = ""
        for await event in run(server: server, command: ServerStatus.probeCommand,
                               logOperation: "ssh.status", logOnSuccess: false) {
            switch event {
            case .log(let text):
                output += text
            case .failed(let message):
                throw StatusError(message: message)
            case .notice, .finished:
                break
            }
        }
        let status = ServerStatus.parse(output)
        if status.memTotalKB == 0, status.osName.isEmpty {
            throw StatusError(message: L10n.c("svc.statusUnreadable"))
        }
        return status
    }

    /// 把英文错误翻成大白话，并给出下一步怎么办。
    static func friendlyMessage(for error: Error, delegate: TOFUHostKeyDelegate, server: ServerProfile,
                                authDelegate: SSHFallbackAuthDelegate? = nil,
                                keyProblem: String? = nil) -> String {
        if case .mismatched(let stored, let presented) = delegate.outcome {
            return L10n.cf("svc.fingerprintChanged", stored, presented)
        }
        if error is HostKeyMismatchError {
            return L10n.c("svc.fingerprintMismatch")
        }
        if let failed = error as? SSHClient.CommandFailed {
            return L10n.cf("svc.commandExitCode", failed.exitCode)
        }

        let text = String(describing: error).lowercased()
        if text.contains("allauthentication") || text.contains("authentication")
            || (authDelegate?.attemptedKinds.isEmpty == false && text.contains("failed")) {
            return authFailureMessage(authDelegate: authDelegate, keyProblem: keyProblem)
        }
        if text.contains("connecttimeout") || text.contains("timed out") || text.contains("timeout") {
            return L10n.c("svc.timeout")
        }
        if text.contains("connection refused") || text.contains("econnrefused") {
            return L10n.c("svc.refused")
        }
        if text.contains("unknown host") || text.contains("nodename") || text.contains("dns") || text.contains("name resolution") {
            return L10n.c("svc.dnsFailed")
        }
        if text.contains("invalidhostkey") {
            return L10n.c("svc.fingerprintVerifyFailed")
        }
        if text.contains("channel") {
            return L10n.c("svc.channelFailed")
        }
        return L10n.cf("svc.connectOrExecFailed", String(reflecting: error))
    }

    /// 登录失败文案：说清试了哪几种、哪种被服务器关着、下一步查什么。
    static func authFailureMessage(authDelegate: SSHFallbackAuthDelegate?,
                                   keyProblem: String?) -> String {
        let attempted = authDelegate?.attemptedKinds ?? []
        let skipped = authDelegate?.skippedKinds ?? []
        var parts: [String] = []
        if attempted.count > 1 {
            parts.append(L10n.c("svc.authBothRejected"))
        } else if attempted == [.privateKey] {
            parts.append(L10n.c("svc.authKeyRejected"))
        } else if attempted == [.password] {
            parts.append(L10n.c("svc.authPasswordRejected"))
        } else {
            parts.append(L10n.c("svc.authGeneric"))
        }
        if skipped.contains(.privateKey) {
            parts.append(L10n.c("svc.noPublickeyOffered"))
        }
        if skipped.contains(.password) {
            parts.append(L10n.c("svc.noPasswordOffered"))
        }
        if let keyProblem {
            parts.append(L10n.cf("svc.keyAlsoUnusable", keyProblem))
        }
        if attempted.count > 1 {
            parts.append(L10n.c("svc.authCheckHint"))
        }
        return parts.joined(separator: " ")
    }
}
