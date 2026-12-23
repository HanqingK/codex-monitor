import Foundation
import MonitorCore

func decoded(_ json: String) throws -> MonitorFeed { try JSONDecoder().decode(MonitorFeed.self, from: Data(json.utf8)) }
func expect(_ value: @autoclosure () -> Bool, _ message: String = "", line: Int = #line) { if !value() { Swift.print("failed line \(line): " + message); exit(1) } }
func check(_ a: Double,_ b: Double,_ eps: Double = 0.001) { expect(abs(a-b) <= eps,"\(a) != \(b)") }
@main struct Tests {
 static func main() throws {
    let json = #"{"now":1700000100,"version":3,"projects":[{"id":"p-a","name":"demo-assets","paths":["/src/data"]},{"id":"p-b","name":"demo-bi","paths":["/src/data"]}],"rows":[{"id":"running","project":"demo-bi","project_id":"p-b","project_path":"/src/data","title":"检查数据","model":"gpt-6.3","effort":"high","turns":[{"status":"inProgress","start":1699999800}],"last":1700000080,"state":"working","quiet":false,"turnState":"returned","label":"等待模型继续","detail":"d","note":"已定位差异，准备验证。","stage":{"seconds":14,"kinds":[],"hint":"h"},"eta":{"low":120,"high":300,"mid":180,"n":20,"same":true}},{"id":"user","project":"demo-bi","project_id":"p-b","title":"等你","turns":[{"status":"inProgress","start":1699999000}],"last":1700000098,"state":"attention","quiet":false,"label":"正在把问题发给你","eta":{"low":120,"high":300,"mid":180,"n":20,"same":true}},{"id":"quiet","project":"demo-assets","project_id":"p-a","title":"待核实","turns":[{"status":"inProgress","start":1699998000}],"last":1699999500,"state":"working","quiet":true},{"id":"done","title":"Done","turns":[{"status":"completed","start":1699998000,"end":1700000000,"duration":2000}]},{"id":"failed","title":"Fail","turns":[{"status":"failed","start":1,"end":2}]}]}"#
    let f=try decoded(json)
    expect(f.version==3);expect(f.rows.count==5);expect(f.rows[0].displayProject=="demo-bi")
    expect(MonitorRules.liveRows(f.rows).map(\.id)==["user","running","quiet"])
    expect(MonitorRules.filtered(f.rows.filter(\.isLive),projectId:"p-b").map(\.id).sorted()==["running","user"])
    let r=f.rows[0];let now=1700000100.0
    expect(r.kind == .working);check(r.phaseElapsed(now:now),34);check(r.elapsed(now:now),300)
    check(r.etaRemaining(now:now)!,160)
    let (from,to)=r.etaRange(now:now)!;check(to.timeIntervalSince(from),180)
    expect(r.phaseTitle(now:now)=="等待模型继续");expect(r.phaseDetail()=="上一项操作已返回，可能在思考、排队或准备上下文。")
    expect(f.rows[1].etaRemaining(now:now) == nil);expect(f.rows[2].etaRemaining(now:now) == nil);expect(f.rows[2].phaseTitle(now:now)=="长时间未确认进展")
    expect(f.rows[1].etaRange(now:now)==nil);expect(!f.rows[3].isLive);expect(f.rows[3].etaRange(now:now)==nil)
    let day=MonitorRules.completedToday(rows:f.rows,now:now);expect(day.count==1);check(day.average!,2000.0)
    expect(MonitorRules.shortDuration(59)=="59秒");expect(MonitorRules.shortDuration(3600)=="1小时");expect(MonitorRules.elapsedClock(65)=="01:05");expect(MonitorRules.elapsedClock(3661)=="1:01:01")
    expect(MonitorRules.remainingPhrase(30)=="不到 1 分钟");expect(MonitorRules.remainingPhrase(120)=="约 2 分钟");expect(MonitorRules.remainingPhrase(7200)=="约 2小时")
    expect(MonitorRules.compactElapsed(55)=="55s");expect(MonitorRules.compactElapsed(125)=="2m");expect(MonitorRules.compactElapsed(3720)=="1h 2m")
    let unknown=try decoded(#"{"now":1700000100,"version":2,"rows":[{"id":"x","title":"X","last":1700000000,"state":"unknown","project_id":null}]}"#)
    expect(unknown.rows[0].kind == .other);expect(unknown.rows[0].displayProject=="未归入项目");expect(MonitorRules.liveRows(unknown.rows).count==1)
    expect(MonitorRules.filtered(unknown.rows,projectId:ProjectFilter.none).count==1)
    expect(MonitorRules.status(feed:unknown,connected:true,starting:false,failedAttempts:0,now:1700000100).tone == .quiet)
    expect(MonitorRules.status(feed:unknown,connected:true,starting:false,failedAttempts:0,now:1700000140).tone == .quiet)
    expect(MonitorRules.status(feed:unknown,connected:true,starting:false,failedAttempts:0,now:1700000200).tone == .offline)
    let jitter=try decoded(#"{"now":100,"version":3,"delayed":10,"rows":[{"id":"x","title":"A","last":98,"state":"working"}]}"#)
    expect(MonitorRules.status(feed:jitter,connected:true,starting:false,failedAttempts:0,now:105).tone == .working)
    let stale=try decoded(#"{"now":100,"version":3,"delayed":35,"rows":[]}"#)
    expect(MonitorRules.status(feed:stale,connected:true,starting:false,failedAttempts:0,now:105).tone == .offline)
    expect((try? decoded("not json")) == nil)
    let fresh=try decoded(#"{"now":100,"version":3,"rows":[]}"#)
    expect(MonitorRules.status(feed:nil,connected:false,starting:true,failedAttempts:0,now:100).tone == .working)
    expect(MonitorRules.status(feed:nil,connected:false,starting:false,failedAttempts:1,now:100).tone == .working)
    expect(MonitorRules.status(feed:nil,connected:false,starting:false,failedAttempts:3,now:100).tone == .offline)
    expect(MonitorRules.status(feed:fresh,connected:false,starting:false,failedAttempts:4,now:100).tone == .offline)
    expect(MonitorRules.status(feed:fresh,connected:true,starting:false,failedAttempts:0,now:100).tone == .idle)
    let delayed=try decoded(#"{"now":100,"version":3,"delayed":15,"rows":[]}"#)
    expect(MonitorRules.status(feed:delayed,connected:true,starting:false,failedAttempts:0,now:100).tone == .idle)
    let severelyDelayed=try decoded(#"{"now":100,"version":3,"delayed":35,"rows":[]}"#)
    expect(MonitorRules.status(feed:severelyDelayed,connected:true,starting:false,failedAttempts:0,now:100).tone == .offline)
    let active=try decoded(#"{"now":100,"version":3,"rows":[{"id":"x","title":"A","last":99,"state":"working","turns":[{"status":"inProgress","start":50}]}]}"#)
    let p=MonitorRules.status(feed:active,connected:true,starting:false,failedAttempts:0,now:100)
    expect(p.title=="1 运行 · 50s");expect(p.tone == .working)
    let wait=try decoded(#"{"now":100,"version":3,"rows":[{"id":"x","title":"A","last":99,"state":"attention","attentionKind":"input"},{"id":"y","title":"B","last":98,"state":"attention","attentionKind":"finishing"}]}"#)
    let w=MonitorRules.status(feed:wait,connected:true,starting:false,failedAttempts:0,now:100)
    expect(w.title=="1 待处理");expect(w.tone == .waiting)
    let quiet=try decoded(#"{"now":100,"version":3,"rows":[{"id":"x","title":"A","last":1,"state":"working","quiet":true}]}"#)
    expect(MonitorRules.status(feed:quiet,connected:true,starting:false,failedAttempts:0,now:100).title=="1 待核实")

    // Sample-time anchoring: a quiet server must not add stale seconds to ETA.
    let anchored = try decoded(#"{"now":100,"version":3,"rows":[{"id":"x","title":"A","last":70,"state":"working","turnState":"returned","eta":{"low":120,"high":300,"mid":180,"n":20,"same":true,"at":100}}]}"#)
    let T0 = 100.0
    let anchoredRow = anchored.rows[0]
    check(anchoredRow.etaRemaining(now: T0)!, 180)
    let anchoredRange = anchoredRow.etaRange(now: T0)!
    check(anchoredRange.1.timeIntervalSince1970 - anchoredRange.0.timeIntervalSince1970, 180)
    check(anchoredRange.0.timeIntervalSince1970, 220)
    // Five minutes later remaining offsets are zero, while absolute bounds stay fixed.
    let laterNow = T0 + 300
    check(anchoredRow.etaRemaining(now: laterNow)!, 0)
    let laterRange = anchoredRow.etaRange(now: laterNow)!
    // Once low bound expires, the window remains a non-degenerate safety band.
    check(laterRange.0.timeIntervalSince1970, 400)
    check(laterRange.1.timeIntervalSince1970, 400)
    expect(anchoredRow.etaSummary(now: T0)!.contains("分钟 · "))
    // Legacy snapshots without `at` keep working from the last event.
    expect(r.etaRange(now: now) != nil)
    // Presentation wording is specific about observable state and never claims to
    // know the content of private reasoning.
    let picked = r.presentation(now: now)
    expect(picked.phase == "思考中"); expect(picked.kind == .working); expect(picked.canEstimate)
    expect(r.phaseSummary(now: now) == "思考 · 等待继续")
    expect(f.rows[1].presentation(now: now).accent == .waiting)
    expect(f.rows[2].presentation(now: now).accent == .quiet)
    let finishing = try decoded(#"{"now":100,"version":3,"rows":[{"id":"f","title":"F","last":99,"state":"attention","attentionKind":"finishing","eta":{"low":1,"high":2,"mid":1,"n":20,"same":true}}]}"#)
    expect(finishing.rows[0].kind == .finishing); expect(finishing.rows[0].etaRemaining(now: 100) == nil)
    expect(finishing.rows[0].phaseSummary(now: 100).contains("等待确认"))
    let operation = try decoded(#"{"now":100,"version":3,"rows":[{"id":"o","title":"O","last":98,"state":"working","turnState":"tool","operation":{"kind":"shell","name":"exec","target":"tests"}}]}"#)
    expect(operation.rows[0].phaseSummary(now: 100) == "执行命令或工具")
    expect(MonitorRules.compactDuration(34) == "34秒"); expect(MonitorRules.compactDuration(59) == "59秒"); expect(MonitorRules.compactDuration(60) == "1分"); expect(MonitorRules.compactDuration(3600) == "1小时"); expect(MonitorRules.compactDuration(3720) == "1时 2分")
    let unknownLive = try decoded(#"{"now":100,"version":3,"rows":[{"id":"u","title":"U","last":100,"state":"unknown"}]}"#)
    expect(MonitorRules.liveRows(unknownLive.rows).count == 1)
    expect(MonitorRules.status(feed:unknownLive,connected:true,starting:false,failedAttempts:0,now:100).title == "1 待核实")
    expect(unknownLive.rows[0].presentation(now: 100).accent == .unknown)
    let receipts = try decoded(#"{"now":100,"version":3,"rows":[{"id":"manual","title":"M","manual_unread":true},{"id":"ordinary","title":"O","unread":true},{"id":"read","title":"R","unread":false,"manual_unread":false},{"id":"legacy","title":"L"}]}"#).rows
    expect(receipts[0].manualUnread == true && receipts[0].unread == nil)
    expect(receipts[1].unread == true && receipts[1].manualUnread == nil)
    expect(receipts[2].unread == false && receipts[2].manualUnread == false)
    expect(receipts[3].unread == nil && receipts[3].manualUnread == nil)
    let idle=try decoded(#"{"now":100,"version":3,"rows":[{"id":"x","title":"A","turns":[{"status":"failed"}]}]}"#)
    expect(MonitorRules.status(feed:idle,connected:true,starting:false,failedAttempts:0,now:100).title=="空闲")
    // Account quota is an independent feed. Legacy task payloads remain valid
    // without it, and a disconnected feed must not erase a usable quota view.
    expect(f.account == nil)
    let accountJSON = #"{"state":"ready","account":{"email":"k***@g***.com","plan":"plus"},"quota":{"limited":false,"windows":[{"slot":"primary","used_percent":90,"duration_minutes":300,"resets_at":1000},{"slot":"secondary","used_percent":50,"duration_minutes":10080,"resets_at":2000}]},"observed_at":940,"stale":false}"#
    let account = try JSONDecoder().decode(AccountSnapshot.self, from: Data(accountJSON.utf8))
    expect(account.isReady && !account.isStale)
    expect(account.account?.email == "k***@g***.com" && account.account?.plan == "plus")
    expect(account.quota?.limited == false && account.quota?.windows.map(\.usedPercent) == [90,50])
    expect(account.quota?.windows.map(\.remainingPercent) == [10,50])
    expect(account.quota?.windows.map(\.title) == ["5 小时额度","周额度"])
    expect(AccountRules.remainingLevel(0) == .low && AccountRules.remainingLevel(10) == .low)
    expect(AccountRules.remainingLevel(11) == .medium && AccountRules.remainingLevel(30) == .medium)
    expect(AccountRules.remainingLevel(31) == .high && AccountRules.remainingLevel(100) == .high)
    expect(AccountRules.remainingCaption(percent:20,limited:false) == "剩余 20%")
    expect(AccountRules.remainingCaption(percent:10,limited:true).contains("额度限制"))
    let exhausted = try JSONDecoder().decode(AccountQuotaWindow.self, from: Data(#"{"slot":"primary","used_percent":100}"#.utf8))
    expect(exhausted.remainingPercent == 0)
    expect(AccountRules.planName("plus") == "Plus" && AccountRules.planName("unknown") == nil)
    expect(AccountRules.resetRemaining(resetsAt:1000,now:970,stale:false) == "<1m")
    expect(AccountRules.resetRemaining(resetsAt:1000,now:2000,stale:false) == "即将重置")
    expect(AccountRules.resetRemaining(resetsAt:1000,now:2000,stale:true) == "等待确认")
    expect(AccountRules.resetRemaining(resetsAt:nil,now:940,stale:false) == "重置未知")
    let staleJSON = accountJSON.replacingOccurrences(of:#""stale":false"#,with:#""stale":true,"message":"官方 Codex 暂时无法读取当前账号额度""#)
    let staleAccount = try JSONDecoder().decode(AccountSnapshot.self, from: Data(staleJSON.utf8))
    expect(staleAccount.isReady && staleAccount.isStale && staleAccount.quota?.windows.first?.usedPercent == 90)
    let missing = try JSONDecoder().decode(AccountSnapshot.self, from: Data(#"{"state":"signed_out","message":"未登录 ChatGPT，请在官方 Codex 登录"}"#.utf8))
    expect(!missing.isReady && missing.account == nil && missing.quota == nil && missing.observedAt == nil)
    print("MonitorTests passed")
 }
}
