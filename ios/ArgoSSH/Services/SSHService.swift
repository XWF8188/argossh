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
            throw SSHCredentialError(message: "这台服务器还没存登录凭据。回服务器列表点编辑，填 SSH 密码或粘贴私钥（可两个都填）再来。")
        }
        return credentials
    }

    /// 连接服务器并流式执行命令（凭据自动从 Keychain 读）。
    static func run(server: ServerProfile, command: String) -> AsyncStream<SSHRunEvent> {
        do {
            return run(server: server, credentials: try credentials(for: server), command: command)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "登录凭据读取失败。"
            return AsyncStream { continuation in
                continuation.yield(.failed(message))
                continuation.finish()
            }
        }
    }

    /// 连接服务器并流式执行命令。取消订阅（界面点断开）会断开 SSH。
    /// 命令统一用 bash -c 包一层，保证 <(curl ...) 进程替换在任何登录 shell 下都能跑。
    /// 登录按凭据优先顺序尝试，第一种被拒绝自动回退第二种。
    static func run(server: ServerProfile, credentials: SSHCredentials, command: String) -> AsyncStream<SSHRunEvent> {
        AsyncStream { continuation in
            let task = Task {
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
                            ?? "私钥解析失败。"
                    }
                }
                let hasPassword = !(credentials.password ?? "").isEmpty
                if parsedKey == nil, keyProblem != nil, !hasPassword {
                    continuation.yield(.failed(keyProblem ?? "私钥解析失败。"))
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
                        continuation.yield(.notice("保存的私钥用不了（\(keyProblem)），本次改用密码登录。回编辑页检查私钥。"))
                    } else if credentials.orderedKinds.count > 1 {
                        let first = credentials.orderedKinds[0].displayName
                        let second = credentials.orderedKinds[1].displayName
                        continuation.yield(.notice("登录方式：\(first)优先，失败自动回退\(second)。"))
                    }
                    continuation.yield(.notice("正在连接 \(server.host):\(server.port) …"))
                    let connected = try await SSHClient.connect(to: settings)
                    client = connected

                    switch delegate.outcome {
                    case .firstSeen(let fingerprint):
                        continuation.yield(.notice("首次连接，已记录服务器指纹 \(fingerprint)，以后指纹变了会拒绝连接。"))
                    case .matched(let fingerprint):
                        continuation.yield(.notice("服务器指纹核对通过 \(fingerprint)"))
                    case .mismatched, .none:
                        break
                    }
                    let attempted = authDelegate.attemptedKinds
                    if attempted.count > 1, let used = attempted.last {
                        let failed = attempted.dropLast().map(\.displayName).joined(separator: "、")
                        continuation.yield(.notice("\(failed)登录未成功，已回退\(used.displayName)登录。"))
                    } else if let used = attempted.last, credentials.orderedKinds.count > 1 {
                        continuation.yield(.notice("已用\(used.displayName)登录。"))
                    }

                    continuation.yield(.notice("已连接，开始执行…"))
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
                    continuation.yield(.finished)
                } catch is CancellationError {
                    continuation.yield(.failed("已断开。注意：服务器上的脚本可能还在继续跑，断开只是关掉这边的连接。"))
                } catch {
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
                            ?? "私钥解析失败。"
                    }
                }
                let hasPassword = !(credentials.password ?? "").isEmpty
                if parsedKey == nil, keyProblem != nil, !hasPassword {
                    onEnd(keyProblem ?? "私钥解析失败。")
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
                    onNotice("保存的私钥用不了（\(keyProblem)），本次改用密码登录。")
                }
                onNotice("正在连接 \(server.host):\(server.port) …")
                let connected = try await SSHClient.connect(to: settings)
                client = connected
                if case .firstSeen(let fingerprint) = hostDelegate.outcome {
                    onNotice("首次连接，已记录服务器指纹 \(fingerprint)。")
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
                    connection.attach(writer: outbound)
                    onNotice("已连接")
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
                onEnd("已断开连接。")
            } catch {
                if let delegate {
                    onEnd(friendlyMessage(
                        for: error, delegate: delegate, server: server,
                        authDelegate: authDelegate, keyProblem: keyProblem))
                } else {
                    onEnd((error as? LocalizedError)?.errorDescription
                        ?? "连接失败：\(String(reflecting: error))")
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
        for await event in run(server: server, command: ServerStatus.probeCommand) {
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
            throw StatusError(message: "没读到服务器状态，可能是系统不支持 /proc（只支持 Linux）。")
        }
        return status
    }

    /// 把英文错误翻成大白话，并给出下一步怎么办。
    static func friendlyMessage(for error: Error, delegate: TOFUHostKeyDelegate, server: ServerProfile,
                                authDelegate: SSHFallbackAuthDelegate? = nil,
                                keyProblem: String? = nil) -> String {
        if case .mismatched(let stored, let presented) = delegate.outcome {
            return """
            服务器指纹变了，已拒绝连接。
            之前记录的指纹：\(stored)
            这次出示的指纹：\(presented)
            如果是你重装了系统或换了机器，这是正常的：在服务器列表里删掉这台重新添加，就会重新记录指纹。如果不是你操作的，先别连，检查一下 IP 是不是填错或服务器被动过。
            """
        }
        if error is HostKeyMismatchError {
            return "服务器指纹和之前记录的不一致，已拒绝连接。确认是重装系统后，在服务器列表删掉重加即可重新记录。"
        }
        if let failed = error as? SSHClient.CommandFailed {
            return "命令执行完了，但脚本返回了错误码 \(failed.exitCode)。看上面的日志最后几行，一般会写明原因（比如端口被占用、下载失败）。"
        }

        let text = String(describing: error).lowercased()
        if text.contains("allauthentication") || text.contains("authentication")
            || (authDelegate?.attemptedKinds.isEmpty == false && text.contains("failed")) {
            return authFailureMessage(authDelegate: authDelegate, keyProblem: keyProblem)
        }
        if text.contains("connecttimeout") || text.contains("timed out") || text.contains("timeout") {
            return "连接超时：20 秒没连上。检查 IP 和 SSH 端口对不对、服务器开没开机、防火墙有没有放行这个端口。"
        }
        if text.contains("connection refused") || text.contains("econnrefused") {
            return "连接被拒绝：这个端口上没有 SSH 服务。检查 SSH 端口填对没有（不一定是 22）。"
        }
        if text.contains("unknown host") || text.contains("nodename") || text.contains("dns") || text.contains("name resolution") {
            return "域名解析失败：主机名写错了，或者手机当前网络解析不了。换成 IP 试试。"
        }
        if text.contains("invalidhostkey") {
            return "服务器指纹校验没通过，已拒绝连接。确认是重装系统后，在服务器列表删掉重加即可重新记录。"
        }
        if text.contains("channel") {
            return "SSH 通道打开失败，可能是服务器限制了会话数或算法不兼容。稍等一会儿重试，还不行把日志截图发我看。"
        }
        return "连接或执行失败：\(String(reflecting: error))。检查网络和服务器状态后重试。"
    }

    /// 登录失败文案：说清试了哪几种、哪种被服务器关着、下一步查什么。
    static func authFailureMessage(authDelegate: SSHFallbackAuthDelegate?,
                                   keyProblem: String?) -> String {
        let attempted = authDelegate?.attemptedKinds ?? []
        let skipped = authDelegate?.skippedKinds ?? []
        var parts: [String] = []
        if attempted.count > 1 {
            parts.append("登录失败：私钥和密码都被服务器拒绝了。")
        } else if attempted == [.privateKey] {
            parts.append("登录失败：私钥被服务器拒绝。确认对应公钥已加入服务器该用户的 authorized_keys，用户名填对，服务器允许 publickey 登录。")
        } else if attempted == [.password] {
            parts.append("登录失败：密码被服务器拒绝。检查用户名和密码，服务器是否允许密码登录。")
        } else {
            parts.append("登录失败：保存的凭据没能登进去。")
        }
        if skipped.contains(.privateKey) {
            parts.append("服务器没有提供私钥（publickey）登录方式。")
        }
        if skipped.contains(.password) {
            parts.append("服务器没有提供密码登录方式（可能只开密钥登录）。")
        }
        if let keyProblem {
            parts.append("另外，保存的私钥本身用不了：\(keyProblem)")
        }
        if attempted.count > 1 {
            parts.append("检查用户名、公钥是否已加入 authorized_keys、密码是否正确。")
        }
        return parts.joined()
    }
}
