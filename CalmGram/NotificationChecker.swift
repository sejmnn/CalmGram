import Foundation
import WebKit
import UserNotifications
import BackgroundTasks

/// Instagram only pushes to its own app, so CalmGram checks in the background
/// instead: iOS wakes the app now and then (it decides when, usually every
/// 15–60 min), and new messages, followers and follow requests become local
/// notifications. It asks the same endpoints instagram.com uses, with your
/// own login cookies from the web view.
enum NotificationChecker {
    static let taskID = "com.simon.calmgram.refresh"
    private static let defaults = UserDefaults.standard
    private static let baselineKey = "calm.notify.baseline"
    private static let seenDMKey = "calm.notify.dm"
    private static let seenActivityKey = "calm.notify.activity"

    // MARK: Scheduling

    /// Must run before the app finishes launching.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            Task { @MainActor in handle(task) }
        }
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        schedule() // keep the chain going
        let work = Task { @MainActor in
            _ = await check(notify: true)
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }

    static func requestPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    // MARK: Checking

    /// Looks for new things. With `notify: false` it only records the current
    /// state (used when you leave the app: what you saw there is not news).
    @discardableResult
    static func check(notify: Bool) async -> String {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            .filter { $0.domain.hasSuffix("instagram.com") }
        guard cookies.contains(where: { $0.name == "sessionid" }) else { return "not logged in" }

        let firstRun = defaults.object(forKey: baselineKey) == nil
        var requests: [UNNotificationRequest] = []
        var log: [String] = []
        var unread: Int?

        // Direct messages: the web no longer has a JSON inbox, so a hidden web
        // view opens the inbox and reads which conversations are unread (bold).
        if let rows = await InboxReader.unreadThreads() {
            var seen = Set(defaults.stringArray(forKey: seenDMKey) ?? [])
            for row in rows {
                let key = row.name + "|" + row.preview
                guard seen.insert(key).inserted else { continue }
                requests.append(request(id: "dm-\(key.hashValue)", title: row.name,
                                        body: row.preview.isEmpty ? "Nová zpráva" : row.preview, info: ["dm": "1"]))
            }
            defaults.set(Array(seen.suffix(400)), forKey: seenDMKey)
            unread = rows.count
            log.append("dm unread=\(rows.count)")
        } else {
            log.append("dm read failed")
        }

        // New followers and follow requests (activity feed)
        var seenActivity = Set(defaults.stringArray(forKey: seenActivityKey) ?? [])
        if let json = try? await get("/api/v1/news/inbox/", cookies: cookies) {
            let stories = (json["new_stories"] as? [[String: Any]] ?? []) + (json["old_stories"] as? [[String: Any]] ?? []).prefix(15)
            var found = 0
            for story in stories {
                let args = story["args"] as? [String: Any] ?? [:]
                let text = (args["text"] as? String) ?? ""
                guard isFollowActivity(text) else { continue }
                let id = string(args["tuuid"]).isEmpty ? text + string(args["timestamp"]) : string(args["tuuid"])
                guard seenActivity.insert("a-" + id).inserted else { continue }
                found += 1
                let isRequest = text.lowercased().contains("request") || text.lowercased().contains("žádost")
                    || text.lowercased().contains("chce")
                requests.append(request(id: "act-\(id.hashValue)", title: isRequest ? "Žádost o sledování" : "Nový sledující",
                                        body: text, info: ["activity": "1"]))
            }
            log.append("activity new=\(found)")
        } else {
            log.append("activity fetch failed")
        }

        // Pending follow requests (private accounts)
        if let json = try? await get("/api/v1/friendships/pending/", cookies: cookies),
           let users = json["users"] as? [[String: Any]] {
            for user in users {
                let pk = string(user["pk"])
                guard !pk.isEmpty, seenActivity.insert("req-" + pk).inserted else { continue }
                let name = (user["username"] as? String) ?? "Někdo"
                requests.append(request(id: "req-\(pk)", title: "Žádost o sledování",
                                        body: "\(name) tě chce sledovat", info: ["activity": "1"]))
            }
            log.append("requests=\(users.count)")
        }
        defaults.set(Array(seenActivity.suffix(400)), forKey: seenActivityKey)

        if firstRun {
            defaults.set(Date(), forKey: baselineKey) // remember today's state, announce nothing
            requests.removeAll()
        }
        if notify {
            for r in requests { try? await UNUserNotificationCenter.current().add(r) }
        }
        if let unread { try? await UNUserNotificationCenter.current().setBadgeCount(unread) }
        log.append("posted=\(notify ? requests.count : 0) firstRun=\(firstRun)")
        return log.joined(separator: " ")
    }

    // MARK: Helpers

    private static func get(_ path: String, cookies: [HTTPCookie]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://www.instagram.com" + path)!)
        r.httpShouldHandleCookies = false
        r.timeoutInterval = 20
        r.setValue(HTTPCookie.requestHeaderFields(with: cookies)["Cookie"], forHTTPHeaderField: "Cookie")
        r.setValue("936619743392459", forHTTPHeaderField: "X-IG-App-ID") // instagram.com's web client
        if let csrf = cookies.first(where: { $0.name == "csrftoken" })?.value {
            r.setValue(csrf, forHTTPHeaderField: "X-CSRFToken")
        }
        r.setValue(CalmWebView.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("https://www.instagram.com/", forHTTPHeaderField: "Referer")
        r.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        let (data, response) = try await URLSession.shared.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            #if DEBUG
            print("CALM notify HTTP", (response as? HTTPURLResponse)?.statusCode ?? -1, path,
                  String(decoding: data.prefix(300), as: UTF8.self))
            #endif
            throw URLError(.badServerResponse)
        }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private static func string(_ value: Any?) -> String {
        guard let value else { return "" }
        if let s = value as? String { return s }
        return "\(value)"
    }

    private static func isFollowActivity(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["follow", "sledovat", "sleduje", "sledování"].contains { t.contains($0) }
    }

    private static func request(id: String, title: String, body: String, info: [String: String]) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = info
        if let thread = info["thread"] { content.threadIdentifier = thread }
        return UNNotificationRequest(identifier: id, content: content, trigger: nil)
    }
}

/// Opens instagram.com/direct/inbox/ off-screen and lists the unread chats.
@MainActor
final class InboxReader: NSObject, WKNavigationDelegate {
    struct Row { let name: String; let preview: String }
    private static var current: InboxReader?

    private let web: WKWebView
    private var done: CheckedContinuation<[Row]?, Never>?

    private init(_ c: CheckedContinuation<[Row]?, Never>) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 402, height: 874), configuration: config)
        web.customUserAgent = CalmWebView.userAgent
        done = c
        super.init()
    }

    static func unreadThreads(timeout: Double = 20) async -> [Row]? {
        guard current == nil else { return nil }
        return await withCheckedContinuation { c in
            let reader = InboxReader(c)
            current = reader
            reader.web.load(URLRequest(url: URL(string: "https://www.instagram.com/direct/inbox/")!))
            reader.poll(until: Date().addingTimeInterval(timeout))
        }
    }

    private static let script = """
    (() => {
      if (document.getElementById('splash-screen')) return null;
      const rows = [...document.querySelectorAll('[role="button"], a[href^="/direct/t/"]')].filter((r) =>
        r.getBoundingClientRect().height > 50 && r.getBoundingClientRect().height < 110 && r.querySelector('img'));
      if (!rows.length) return null;
      const out = [];
      for (const r of rows) {
        const spans = [...r.querySelectorAll('span')].filter((s) => s.children.length === 0 && s.textContent.trim());
        if (spans.length < 2) continue;
        const bold = spans.filter((s) => parseInt(getComputedStyle(s).fontWeight, 10) >= 600);
        // Unread: the preview line is bold too (not just the name).
        if (bold.length >= 2 || r.querySelector('[aria-label*="nread"], [aria-label*="epřečten"]')) {
          const name = spans[0].textContent.trim();
          const preview = spans.slice(1).map((s) => s.textContent.trim()).filter((t) => t !== '·' && !/^\\d+ ?(min|h|d|t|w|s)$/.test(t))[0] || '';
          out.push([name, preview]);
        }
      }
      return [rows.length, out];
    })()
    """

    private func poll(until deadline: Date) {
        guard done != nil else { return }
        web.evaluateJavaScript(Self.script) { [weak self] result, _ in
            guard let self else { return }
            if let pair = result as? [Any], pair.count == 2, let list = pair[1] as? [[String]] {
                #if DEBUG
                print("CALM notify inbox rows=\(pair[0]) unread=\(list.count)")
                #endif
                self.finish(list.map { Row(name: $0.first ?? "", preview: $0.count > 1 ? $0[1] : "") })
            } else if Date() > deadline {
                self.finish(nil)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.poll(until: deadline) }
            }
        }
    }

    private func finish(_ rows: [Row]?) {
        done?.resume(returning: rows)
        done = nil
        web.stopLoading()
        Self.current = nil
    }
}
