import NeoBiliDomain
import Foundation

extension BiliAPI {
    /// 观看历史按游标翻页：首页 max=0 / view_at=0，之后带上上一页返回的游标。
    func historyPage(max: Int, viewAt: Int) async throws -> HistoryCursorPage {
        try await client.get(
            path: "x/web-interface/history/cursor",
            params: [
                "type": "archive",
                "ps": "20",
                "max": String(max),
                "view_at": String(viewAt)
            ]
        )
    }

    /// Cookie 登录使用的网页观看心跳。UGC type=3，played_time 为秒数，播完传 -1；缺少 CSRF 时跳过。
    func reportWatchProgress(bvid: String, cid: Int, playedTime: Double,
                             expectedSessionID: UUID) async throws {
        guard !bvid.isEmpty, cid > 0, playedTime.isFinite,
              playedTime == -1 || (playedTime >= 1 && playedTime < Double(Int.max)) else { return }
        let account = await identity.authenticatedRequestSnapshot()
        guard account.sessionID == expectedSessionID, account.isLoggedIn,
              let csrf = account.csrfToken, !csrf.isEmpty else { return }
        try await client.post(
            path: "x/click-interface/web/heartbeat",
            form: [
                "bvid": bvid,
                "cid": String(cid),
                "type": "3",
                "played_time": String(Int(playedTime.rounded(.down))),
                "csrf": csrf
            ],
            expectedSessionID: expectedSessionID
        )
    }

    /// 删除单条观看历史，kid 使用「业务名_条目号」。
    func deleteHistory(kid: String, expectedSessionID: UUID? = nil) async throws {
        let csrf = await identity.csrfToken ?? ""
        try await client.post(
            path: "x/v2/history/delete",
            form: ["kid": kid, "jsonp": "jsonp", "csrf": csrf], expectedSessionID: expectedSessionID
        )
    }
}

extension PlaybackWatchReport {
    var mobileParameters: [String: String] { AppWatchProtocol.mobileParameters(self) }
}

extension BiliAPI {
    /// App 授权存在时使用移动心跳与独立历史同步，不再同时发网页心跳。
    @discardableResult
    func reportAppWatch(bvid: String, aid: Int, cid: Int, report: PlaybackWatchReport,
                        expectedSessionID: UUID) async throws -> Int? {
        guard aid > 0, cid > 0, report.watchedTime.isFinite,
              (report.delivery == .start ? report.watchedTime == 0 : report.watchedTime > 0),
              report.position.isFinite,
              report.position == -1 || (report.position >= 0 && report.position < Double(Int.max)) else { return nil }
        let account = try await client.appAccount(expectedSessionID: expectedSessionID)
        guard account.mid != nil else { return nil }
        guard account.accessKey?.isEmpty == false else {
            guard report.delivery != .start else { return nil }
            // Cookie-only 登录仍保留旧的历史同步通道。
            try await reportWatchProgress(bvid: bvid, cid: cid, playedTime: report.position,
                                          expectedSessionID: expectedSessionID)
            return nil
        }
        var form = report.mobileParameters
        form["aid"] = String(aid); form["cid"] = String(cid)
        if let mid = account.mid { form["mid"] = String(mid) }
        let playbackSession = report.playbackSession.isEmpty
            ? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() : report.playbackSession
        form["session"] = playbackSession
        form["sessionID"] = playbackSession
        if report.delivery == .start {
            // Zero start is mobile-only; it must not reset an existing history position.
            let response: AppWatchAcknowledgement = try await client.postAppData(path: "x/report/heartbeat/mobile", form: form,
                expectedSessionID: expectedSessionID, usesAPIHost: true, headers: [:])
            return response.ts.flatMap { $0 > 0 ? $0 : nil }
        }
        let history = AppWatchProtocol.historyParameters(aid: aid, cid: cid, report: report,
            deviceTimestamp: Int(Date().timeIntervalSince1970))
        if report.delivery == .checkpoint {
            try await client.postApp(path: "x/v2/history/report", form: history,
                expectedSessionID: expectedSessionID, usesAPIHost: true, headers: [:])
            return nil
        }
        // 心跳和历史同步互相独立，并行发送降低离场延迟；任一失败不影响另一条上报。
        let mobileForm = form
        async let mobileResult: Result<Int?, Error> = {
            do {
                let response: AppWatchAcknowledgement = try await client.postAppData(path: "x/report/heartbeat/mobile", form: mobileForm,
                    expectedSessionID: expectedSessionID, usesAPIHost: true, headers: [:])
                return .success(response.ts.flatMap { $0 > 0 ? $0 : nil })
            } catch { return .failure(error) }
        }()
        async let historyError: Error? = {
            do {
                try await client.postApp(path: "x/v2/history/report", form: history,
                    expectedSessionID: expectedSessionID, usesAPIHost: true, headers: [:])
                return nil
            } catch { return error }
        }()
        let (mobile, histErr) = await (mobileResult, historyError)
        switch mobile {
        case .success(let serverTimestamp):
            if let histErr { throw histErr }
            return serverTimestamp
        case .failure(let mobileErr):
            throw mobileErr
        }
    }
}

struct AppWatchAcknowledgement: Decodable { let ts: Int? }
