import Foundation
import WebKit

/// Downloads maintained community blocklists and converts their domain entries
/// into WebKit content-blocker rules. This is request filtering inside I-Bloxd's
/// WKWebViews; it does not change the device's DNS settings.
@MainActor
final class AdBlockListManager {
    static let shared = AdBlockListManager()

    private let ruleIdentifier = "io.xthrx.ibloxd.community-ad-filter.v2"
    private let lastRefreshKey = "io.xthrx.ibloxd.ad-filter.last-refresh"
    private let refreshInterval: TimeInterval = 7 * 24 * 60 * 60
    private let domainsURL = URL(string: "https://raw.githubusercontent.com/badmojr/1Hosts/master/Lite/domains.txt")!
    private let easyListURL = URL(string: "https://easylist.to/easylist/easylist.txt")!
    private let stevenBlackURL = URL(string: "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts")!
    private let haGeZiURL = URL(string: "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/light-onlydomains.txt")!
    private let adGuardDNSURL = URL(string: "https://raw.githubusercontent.com/AdguardTeam/AdGuardSDNSFilter/master/Filters/filter.txt")!
    private let oisdSmallURL = URL(string: "https://small.oisd.nl/domainswild")!
    private let urlHausURL = URL(string: "https://urlhaus.abuse.ch/downloads/hostfile/")!
    private var refreshInProgress = false
    private var controllers: [WeakContentController] = []

    private init() {}

    func install(into controller: WKUserContentController) {
        controllers.removeAll { $0.value == nil }
        if !controllers.contains(where: { $0.value === controller }) {
            controllers.append(WeakContentController(controller))
        }

        guard let store = WKContentRuleListStore.default() else {
            print("I-Bloxd: WebKit content-rule storage is unavailable.")
            return
        }

        store.lookUpContentRuleList(forIdentifier: ruleIdentifier) { [weak self, weak controller] cachedList, error in
            if let cachedList, let controller {
                DispatchQueue.main.async {
                    controller.add(cachedList)
                }
            } else if let error {
                print("I-Bloxd: no cached community blocklist yet: \(error.localizedDescription)")
            }

            Task { @MainActor in
                guard let self else { return }
                let lastRefresh = UserDefaults.standard.double(forKey: self.lastRefreshKey)
                let isDue = lastRefresh == 0 || Date().timeIntervalSince1970 - lastRefresh >= self.refreshInterval
                if cachedList == nil || isDue {
                    self.refresh(using: store)
                }
            }
        }
    }

    private func refresh(using store: WKContentRuleListStore) {
        guard !refreshInProgress else { return }
        refreshInProgress = true

        Task {
            do {
                // Each feed is independent: an upstream outage must not prevent
                // the other healthy lists from updating the compiled rules.
                async let domainsData = Self.downloadIfAvailable(domainsURL)
                async let easyListData = Self.downloadIfAvailable(easyListURL)
                async let stevenBlackData = Self.downloadIfAvailable(stevenBlackURL)
                async let haGeZiData = Self.downloadIfAvailable(haGeZiURL)
                async let adGuardData = Self.downloadIfAvailable(adGuardDNSURL)
                async let oisdData = Self.downloadIfAvailable(oisdSmallURL)
                async let urlHausData = Self.downloadIfAvailable(urlHausURL)
                let (hostsData, easyData, stevenData, haGeZiDataValue, adGuardDataValue, oisdDataValue, urlHausDataValue) = await (
                    domainsData, easyListData, stevenBlackData, haGeZiData,
                    adGuardData, oisdData, urlHausData
                )

                var domains = Set<String>()
                if let data = hostsData, let text = String(data: data, encoding: .utf8) {
                    domains.formUnion(Self.parseHostsList(text))
                }
                if let data = easyData, let text = String(data: data, encoding: .utf8) {
                    domains.formUnion(Self.parseEasyListDomains(text))
                }
                if let data = stevenData, let text = String(data: data, encoding: .utf8) {
                    domains.formUnion(Self.parseHostsList(text))
                }
                if let data = haGeZiDataValue, let text = String(data: data, encoding: .utf8) {
                    domains.formUnion(Self.parseHostsList(text))
                }
                if let data = adGuardDataValue, let text = String(data: data, encoding: .utf8) {
                    domains.formUnion(Self.parseEasyListDomains(text))
                }
                if let data = oisdDataValue, let text = String(data: data, encoding: .utf8) {
                    domains.formUnion(Self.parseHostsList(text))
                    domains.formUnion(Self.parseEasyListDomains(text))
                }
                if let data = urlHausDataValue, let text = String(data: data, encoding: .utf8) {
                    domains.formUnion(Self.parseHostsList(text))
                }
                domains = Set(domains.filter { !Self.isFirstPartyOrInvalid($0) })

                guard domains.count >= 1_000 else {
                    throw AdBlockError.listTooSmall(domains.count)
                }

                let encodedRules = try Self.makeWebKitRules(for: domains)
                store.removeContentRuleList(forIdentifier: ruleIdentifier) { [weak self] _ in
                    store.compileContentRuleList(
                        forIdentifier: self?.ruleIdentifier ?? "io.xthrx.ibloxd.community-ad-filter.v2",
                        encodedContentRuleList: encodedRules
                    ) { [weak self] compiledList, compileError in
                        guard let self else { return }
                        self.refreshInProgress = false
                        if let compileError {
                            print("I-Bloxd: community blocklist compilation failed: \(compileError.localizedDescription)")
                            return
                        }
                        guard let compiledList else { return }

                        DispatchQueue.main.async {
                            self.controllers.removeAll { $0.value == nil }
                            for entry in self.controllers {
                                entry.value?.add(compiledList)
                            }
                            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: self.lastRefreshKey)
                            print("I-Bloxd: installed \(domains.count) community blocklist domains from available 1Hosts Lite, EasyList, StevenBlack, HaGeZi Light, AdGuard DNS, OISD Small and URLhaus feeds.")
                        }
                    }
                }
            } catch {
                refreshInProgress = false
                print("I-Bloxd: community blocklist refresh failed; keeping the last working rules. \(error.localizedDescription)")
            }
        }
    }

    private static func downloadIfAvailable(_ url: URL) async -> Data? {
        do {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 35
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw AdBlockError.badResponse(url.absoluteString)
            }
            return data
        } catch {
            print("I-Bloxd: skipping unavailable feed \(url.host ?? url.absoluteString): \(error.localizedDescription)")
            return nil
        }
    }

    /// 1Hosts Lite's domains.txt is a domain-per-line list. This parser also
    /// accepts hosts-file lines so upstream format changes fail safely.
    private static func parseHostsList(_ text: String) -> Set<String> {
        var result = Set<String>()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("!") else { continue }
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !fields.isEmpty else { continue }
            // Hosts files start with an IP address followed by one or more
            // hostnames. Domains-only feeds have no address field.
            let candidates = Self.isIPAddress(fields[0]) ? Array(fields.dropFirst()) : fields
            for candidate in candidates {
                if let domain = normalizedDomain(candidate) {
                    result.insert(domain)
                }
            }
        }
        return result
    }

    /// EasyList is a full Adblock Plus filter list. WebKit cannot represent its
    /// cosmetic selectors or all option semantics, so only plain domain-wide
    /// network rules (||host^) are converted. More complex rules are skipped.
    private static func parseEasyListDomains(_ text: String) -> Set<String> {
        var result = Set<String>()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("||"),
                  let separator = line.firstIndex(of: "^") else { continue }
            let suffix = line[line.index(after: separator)...]
            guard suffix.isEmpty else { continue }
            let host = String(line[line.index(line.startIndex, offsetBy: 2)..<separator])
            if let domain = normalizedDomain(host) {
                result.insert(domain)
            }
        }
        return result
    }

    private static func isIPAddress(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { Int($0).map { (0...255).contains($0) } == true }
    }

    private static func normalizedDomain(_ candidate: String) -> String? {
        var value = candidate.lowercased()
        if value.hasPrefix("||") { value.removeFirst(2) }
        if value.hasSuffix("^") { value.removeLast() }
        while value.hasPrefix("*.") { value.removeFirst(2) }
        guard value.count <= 253,
              value.contains("."),
              value.range(of: #"^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$"#, options: .regularExpression) != nil,
              !value.contains(".."),
              !isIPAddress(value) else { return nil }
        return value
    }

    private static func isFirstPartyOrInvalid(_ domain: String) -> Bool {
        let protected = ["bloxd.io", "bloxdhub.com"]
        return protected.contains(where: { domain == $0 || domain.hasSuffix("." + $0) })
    }

    private static func makeWebKitRules(for domains: Set<String>) throws -> String {
        let sortedDomains = domains.sorted()
        let batchSize = 400
        var rules: [[String: Any]] = []
        rules.reserveCapacity((sortedDomains.count + batchSize - 1) / batchSize)

        for start in stride(from: 0, to: sortedDomains.count, by: batchSize) {
            let end = min(start + batchSize, sortedDomains.count)
            var matchDomains: [String] = []
            matchDomains.reserveCapacity((end - start) * 2)
            for domain in sortedDomains[start..<end] {
                matchDomains.append(domain)
                matchDomains.append("*." + domain)
            }
            rules.append([
                "trigger": [
                    "url-filter": ".*",
                    "if-domain": matchDomains
                ],
                "action": ["type": "block"]
            ])
        }

        let data = try JSONSerialization.data(withJSONObject: rules, options: [])
        guard let json = String(data: data, encoding: .utf8) else {
            throw AdBlockError.invalidEncoding
        }
        return json
    }
}

private final class WeakContentController {
    weak var value: WKUserContentController?
    init(_ value: WKUserContentController) { self.value = value }
}

private enum AdBlockError: LocalizedError {
    case invalidEncoding
    case badResponse(String)
    case listTooSmall(Int)

    var errorDescription: String? {
        switch self {
        case .invalidEncoding:
            return "The downloaded filter list was not valid UTF-8."
        case .badResponse(let url):
            return "The filter source returned an unsuccessful response: \(url)"
        case .listTooSmall(let count):
            return "Only \(count) valid domains were parsed; refusing to replace the existing filter."
        }
    }
}
