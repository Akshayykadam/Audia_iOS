//
//  LocalDiscoveryManager.swift
//  Audia
//

import Combine
import Darwin
import Foundation
import Network

@MainActor
final class LocalDiscoveryManager: NSObject, ObservableObject {
    static let serviceType = "_audiasync._tcp"
    static let defaultPort = 8088

    @Published private(set) var discoveredSessions: [DiscoveredSession] = []

    private var browser: NWBrowser?
    private var advertiser: NetService?
    private var resolveConnections: [String: NWConnection] = [:]
    private var probeTask: Task<Void, Never>?
    private var bonjourSessions: [String: DiscoveredSession] = [:]
    private var probedSessions: [String: DiscoveredSession] = [:]

    private static let probeSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2.0
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    // MARK: - Host Advertising (Bonjour / mDNS)

    func advertiseSession(roomCode: String, hostName: String, port: Int, ipAddress: String) {
        stopAdvertising()
        let service = NetService(domain: "local.", type: "\(Self.serviceType).", name: "Audia-\(roomCode)", port: Int32(port))
        let txtDict: [String: Data] = [
            "code": Data(roomCode.utf8),
            "host": Data(hostName.utf8),
            "ip": Data(ipAddress.utf8)
        ]
        service.setTXTRecord(NetService.data(fromTXTRecord: txtDict))
        service.publish()
        advertiser = service
    }

    func stopAdvertising() {
        advertiser?.stop()
        advertiser = nil
    }

    // MARK: - Guest Discovery

    func startDiscovery() {
        if browser == nil {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let newBrowser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: params)

            newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor [weak self] in
                    self?.handleBrowseResults(results)
                }
            }

            newBrowser.stateUpdateHandler = { state in
                if case .failed(let error) = state {
                    Log.player.error("SyncPlay Bonjour browser failed: \(error.localizedDescription)")
                }
            }

            browser = newBrowser
            newBrowser.start(queue: .main)
        }

        if probeTask == nil {
            startProbeWorker()
        }
    }

    func stopDiscovery() {
        browser?.cancel()
        browser = nil
        probeTask?.cancel()
        probeTask = nil
        resolveConnections.values.forEach { $0.cancel() }
        resolveConnections.removeAll()
        bonjourSessions.removeAll()
        probedSessions.removeAll()
        discoveredSessions.removeAll()
    }

    /// Probes local hotspot/router gateway IPs directly over HTTP `/info` to discover
    /// Android/iOS local hosts even when mDNS/Bonjour multicast is blocked or delayed.
    func findLocalServerUrl(forRoomCode code: String) async -> String? {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { return nil }

        if let existing = discoveredSessions.first(where: { $0.roomCode.uppercased() == normalized }) {
            return existing.serverUrl
        }

        let candidates = candidateGatewayIps()
        guard !candidates.isEmpty else { return nil }

        let matches = await probeCandidates(candidates, port: Self.defaultPort)
        for session in matches {
            probedSessions[session.roomCode.uppercased()] = session
        }
        publishMergedSessions()

        if let found = matches.first(where: { $0.roomCode.uppercased() == normalized }) {
            return found.serverUrl
        }
        return nil
    }

    private func startProbeWorker() {
        probeTask?.cancel()
        probeTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                let candidates = self.candidateGatewayIps()
                if !candidates.isEmpty {
                    let found = await self.probeCandidates(candidates, port: Self.defaultPort)
                    guard !Task.isCancelled else { break }
                    let nowMs = TimeSyncEngine.currentEpochMs()
                    for session in found {
                        self.probedSessions[session.roomCode.uppercased()] = session
                    }
                    self.probedSessions = self.probedSessions.filter { _, session in
                        nowMs - session.discoveredAtMs <= 8_000
                    }
                    self.publishMergedSessions()
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func probeCandidates(_ ips: [String], port: Int) async -> [DiscoveredSession] {
        let sessionClient = Self.probeSession
        return await withTaskGroup(of: DiscoveredSession?.self) { group in
            for ip in ips {
                group.addTask {
                    await Self.fetchInfoEndpoint(ip: ip, port: port, urlSession: sessionClient)
                }
            }
            var found: [DiscoveredSession] = []
            for await item in group {
                if let item {
                    found.append(item)
                }
            }
            return found
        }
    }

    private func candidateGatewayIps() -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        func appendUnique(_ ip: String) {
            if !ip.isEmpty, seen.insert(ip).inserted {
                result.append(ip)
            }
        }

        // Derive the active subnet `.1` gateway from iOS Wi-Fi / hotspot client IPv4 interfaces
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr {
            defer { freeifaddrs(ifaddr) }
            for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
                let flags = Int32(ptr.pointee.ifa_flags)
                guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                      let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                      let cName = ptr.pointee.ifa_name else { continue }
                let name = String(cString: cName)
                guard name.hasPrefix("en") || name.hasPrefix("bridge") || name.hasPrefix("ap") else { continue }
                var addrCopy = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &addrCopy.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buffer)
                    let parts = ip.split(separator: ".")
                    if parts.count == 4, !ip.hasPrefix("169.254.") {
                        let gateway = "\(parts[0]).\(parts[1]).\(parts[2]).1"
                        if gateway != ip {
                            appendUnique(gateway)
                        }
                    }
                }
            }
        }

        // Common Android / iOS Mobile Hotspot gateway IPs
        for knownGateway in ["192.168.43.1", "192.168.44.1", "192.168.49.1", "192.168.137.1", "172.20.10.1"] {
            appendUnique(knownGateway)
        }
        return result
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var activeKeys = Set<String>()
        var activeCodes = Set<String>()
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint else { continue }
            activeKeys.insert(name)

            var codeFromTxt: String?
            var hostFromTxt: String?
            var ipFromTxt: String?

            if case .bonjour(let txtRecord) = result.metadata {
                let dict = txtRecord.dictionary
                codeFromTxt = dict["code"]
                hostFromTxt = dict["host"]
                ipFromTxt = dict["ip"]
            }

            let derivedCode = (codeFromTxt?.isEmpty == false ? codeFromTxt : nil)
                ?? (name.hasPrefix("Audia-") ? String(name.dropFirst("Audia-".count)) : name)
            activeCodes.insert(derivedCode.uppercased())

            let usableTxtIp: String? = {
                guard let ip = ipFromTxt, !ip.isEmpty, !ip.hasPrefix("127."), !ip.hasPrefix("169.254."), ip != "localhost" else {
                    return nil
                }
                return ip
            }()

            resolveEndpoint(
                result.endpoint,
                serviceName: name,
                fallbackCode: derivedCode,
                fallbackHost: hostFromTxt,
                fallbackIp: usableTxtIp
            )
        }

        bonjourSessions = bonjourSessions.filter { code, _ in
            activeCodes.contains(code) || activeKeys.contains("Audia-\(code)")
        }
        publishMergedSessions()
    }

    private func resolveEndpoint(
        _ endpoint: NWEndpoint,
        serviceName: String,
        fallbackCode: String,
        fallbackHost: String?,
        fallbackIp: String?
    ) {
        if resolveConnections[serviceName] != nil { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let conn = NWConnection(to: endpoint, using: params)
        resolveConnections[serviceName] = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                let remoteEndpoint = conn.currentPath?.remoteEndpoint
                var resolvedIpv4: String?
                var resolvedIpv6: String?
                var resolvedHostName: String?
                var resolvedPort = Self.defaultPort

                if case .hostPort(let host, let port) = remoteEndpoint {
                    resolvedPort = Int(port.rawValue)
                    switch host {
                    case .ipv4(let addr):
                        let raw = addr.debugDescription.components(separatedBy: "%").first ?? ""
                        if !raw.isEmpty, !raw.hasPrefix("127."), !raw.hasPrefix("169.254.") {
                            resolvedIpv4 = raw
                        }
                    case .ipv6(let addr):
                        let raw = addr.debugDescription.components(separatedBy: "%").first ?? ""
                        if !raw.isEmpty, raw != "::1", !raw.lowercased().hasPrefix("fe80:") {
                            resolvedIpv6 = raw
                        }
                    case .name(let hostname, _):
                        if !hostname.isEmpty, hostname != "localhost" {
                            resolvedHostName = hostname
                        }
                    default:
                        break
                    }
                }
                conn.cancel()

                var candidates: [String] = []
                if let v4 = resolvedIpv4 { candidates.append(v4) }
                if let txtIp = fallbackIp, !candidates.contains(txtIp) { candidates.append(txtIp) }
                if let hostName = resolvedHostName, !candidates.contains(hostName) { candidates.append(hostName) }
                if let v6 = resolvedIpv6, !candidates.contains(v6) { candidates.append(v6) }

                Task { @MainActor [weak self] in
                    self?.resolveConnections.removeValue(forKey: serviceName)
                    guard !candidates.isEmpty else { return }
                    let hostLabel = (fallbackHost?.isEmpty == false ? fallbackHost : nil) ?? "Host"
                    await self?.fetchInfoAndStore(
                        candidateIps: candidates,
                        port: resolvedPort,
                        fallbackCode: fallbackCode,
                        fallbackHost: hostLabel
                    )
                }
            } else if case .failed = state {
                conn.cancel()
                Task { @MainActor [weak self] in
                    self?.resolveConnections.removeValue(forKey: serviceName)
                    if let txtIp = fallbackIp {
                        let hostLabel = (fallbackHost?.isEmpty == false ? fallbackHost : nil) ?? "Host"
                        await self?.fetchInfoAndStore(
                            candidateIps: [txtIp],
                            port: Self.defaultPort,
                            fallbackCode: fallbackCode,
                            fallbackHost: hostLabel
                        )
                    }
                }
            }
        }
        conn.start(queue: .global(qos: .userInitiated))
    }

    private func fetchInfoAndStore(
        candidateIps: [String],
        port: Int,
        fallbackCode: String,
        fallbackHost: String
    ) async {
        for ip in candidateIps {
            if let verified = await Self.fetchInfoEndpoint(ip: ip, port: port, urlSession: Self.probeSession) {
                bonjourSessions[verified.roomCode.uppercased()] = verified
                publishMergedSessions()
                return
            }
        }

        // Fallback if TCP/HTTP probe wasn't reachable yet during NSD settle
        if let primaryIp = candidateIps.first {
            let session = DiscoveredSession(
                roomCode: fallbackCode,
                hostName: fallbackHost,
                ipAddress: Self.formatHostForUrl(primaryIp),
                port: port,
                discoveredAtMs: TimeSyncEngine.currentEpochMs()
            )
            bonjourSessions[session.roomCode.uppercased()] = session
            publishMergedSessions()
        }
    }

    private func publishMergedSessions() {
        var merged: [String: DiscoveredSession] = probedSessions
        for (code, session) in bonjourSessions {
            merged[code] = session
        }
        discoveredSessions = merged.values.sorted {
            $0.roomCode.localizedCaseInsensitiveCompare($1.roomCode) == .orderedAscending
        }
    }

    private static func formatHostForUrl(_ host: String) -> String {
        if host.contains(":") && !host.hasPrefix("[") {
            return "[\(host)]"
        }
        return host
    }

    private nonisolated static func fetchInfoEndpoint(
        ip: String,
        port: Int,
        urlSession: URLSession
    ) async -> DiscoveredSession? {
        let hostForUrl = (ip.contains(":") && !ip.hasPrefix("[")) ? "[\(ip)]" : ip
        guard let url = URL(string: "http://\(hostForUrl):\(port)/info") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 1.5)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await urlSession.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = json["roomCode"] as? String, !code.isEmpty else {
            return nil
        }
        let hostName = (json["hostName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Host"
        return DiscoveredSession(
            roomCode: code,
            hostName: hostName,
            ipAddress: hostForUrl,
            port: port,
            discoveredAtMs: TimeSyncEngine.currentEpochMs()
        )
    }
}
