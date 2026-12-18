//
//  QianchuanController.swift
//  Reynard
//
//  千川计划助手 · 原生数据层。
//
//  GeckoSession 没有 JS 求值接口，所以「抓接口 + 重放请求」仍由内置扩展
//  （qianchuan-helper@local）完成，但它自己不画界面：只把结果通过 native port
//  （qianchuanNative）回传，界面全部是原生 UIKit（QianchuanPanelViewController）。
//

import Foundation
import GeckoView

struct QianchuanPlan {
    let id: String
    let name: String
    let status: String
    let spend: Double?
    let gmv: Double?
    let orders: Double?
    let roi: Double?
    let targetRoi: Double?
    let cpa: Double?
    let isRunning: Bool
}

struct QianchuanNote {
    enum Level {
        case critical
        case warn
        case info

        init(raw: String) {
            switch raw {
            case "critical": self = .critical
            case "warn": self = .warn
            default: self = .info
            }
        }
    }

    let level: Level
    let name: String
    let reason: String
    let hint: String
}

struct QianchuanSnapshot {
    var hasCapture = false
    var capturedAt: Date?
    var updatedAt: Date?

    var totalNum: Int?
    var plans: [QianchuanPlan] = []
    var notes: [QianchuanNote] = []

    var count = 0
    var spend: Double = 0
    var gmv: Double = 0
    var orders: Double = 0
    var roi: Double?

    var runningCount = 0
    var warningCount = 0
    var criticalCount = 0
    var warnCount = 0

    var isQuerying = false
    var page = 0
    var loadedCount = 0

    var captureText: String {
        guard hasCapture, let capturedAt else { return "还没捕获到接口 · 先在千川页面点一次「计划」" }
        return "接口已捕获 · " + QianchuanSnapshot.clock.string(from: capturedAt)
    }

    var updatedText: String {
        guard let updatedAt else { return "" }
        return QianchuanSnapshot.clock.string(from: updatedAt)
    }

    static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static func money(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "-" }
        if abs(value) >= 1000 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.2f", value)
    }

    static func integer(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "-" }
        return String(format: "%.0f", value)
    }

    static func ratio(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "-" }
        return String(format: "%.2f", value)
    }
}

/// 计划详情（详情接口归一化后的字段，扩展里 QC.parseDetail 的口径）。
struct QianchuanDetailInfo {
    var id = ""
    var name = ""
    var status = ""
    var budget: Double? = nil
    var roiTarget: Double? = nil
    var startTime = ""
    var endTime = ""
    var createTime = ""
    var creativeCount = 0
    var productCount = 0

    var isEmpty: Bool { id.isEmpty }
}

/// 计划操作日志的一行。
struct QianchuanLogRow {
    let time: String
    let title: String
    let detail: String
}

/// 捕获到的接口模板（每次 /ad/api/ 请求都会存一份，控制台里用来重放）。
struct QianchuanTemplate {
    let path: String
    let method: String
    let at: Date?
    let body: String
}

final class QianchuanController: NSObject, AddonMessageDelegate, AddonPortDelegate {
    static let shared = QianchuanController()

    static let extensionID = "qianchuan-helper@local"
    static let portName = "qianchuanNative"

    private var ports: [ObjectIdentifier: AddonPort] = [:]

    private(set) var snapshot = QianchuanSnapshot()
    /// 最近一次查询失败的原因（UI 取走后可清空）。
    private(set) var lastError: String?
    /// 内置扩展当前状态（装没装上、启没启用），面板直接显示，省得靠日志猜。
    private(set) var extensionStatus = "扩展：状态未知"
    /// 数据变化回调（主线程）。
    var onUpdate: ((QianchuanSnapshot) -> Void)?

    func setExtensionStatus(_ text: String) {
        extensionStatus = text
        notify()
    }

    // MARK: - 会话挂载

    func registerMessageHandlers(for session: GeckoSession) {
        session.setAddonMessageDelegate(
            self,
            extensionID: Self.extensionID,
            nativeApp: Self.portName
        )
    }

    func port(for session: GeckoSession?) -> AddonPort? {
        guard let session else { return nil }
        return ports[ObjectIdentifier(session)]
    }

    func isConnected(_ session: GeckoSession?) -> Bool {
        port(for: session) != nil
    }

    // MARK: - 请求

    func requestState(for session: GeckoSession?) {
        guard let port = port(for: session) else { return }
        port.postMessage(["action": "state"])
    }

    @discardableResult
    func query(for session: GeckoSession?, days: Int, bidType: Int?, pageSize: Int = 50) -> Bool {
        guard let port = port(for: session) else { return false }
        var options: [String: Any] = ["days": days, "pageSize": pageSize]
        if let bidType {
            options["bidType"] = bidType
        }
        snapshot.isQuerying = true
        snapshot.page = 0
        snapshot.loadedCount = 0
        notify()
        port.postMessage(["action": "query", "options": options])
        return true
    }

    // MARK: - 详情 / 写操作 / 模板

    /// 最近一次读到的计划详情。
    private(set) var planDetail: QianchuanDetailInfo?
    /// 详情读完（info 为 nil 时 error 有值）。
    var onDetail: ((QianchuanDetailInfo?, String?) -> Void)?
    /// 操作日志读完。
    var onLogs: ((String, [QianchuanLogRow], String?) -> Void)?
    /// 写操作回执：成功与否 + 给人看的一句话。
    var onAction: ((Bool, String) -> Void)?
    /// 接口模板列表。
    var onTemplates: (([QianchuanTemplate], String?) -> Void)?
    /// 接口控制台重放回执：成功与否 + 原始返回文本。
    var onApiResult: ((Bool, String) -> Void)?

    func loadDetail(for session: GeckoSession?, id: String) {
        guard let port = port(for: session) else { return }
        port.postMessage(["action": "detail", "args": ["id": id]])
    }

    func loadLogs(for session: GeckoSession?, id: String, days: Int = 7) {
        guard let port = port(for: session) else { return }
        port.postMessage(["action": "logs", "args": ["id": id, "days": days]])
    }

    /// 批量改 ROI：一次最多 10 条（扩展侧硬拦）。
    func updateRoi(for session: GeckoSession?, updates: [[String: Any]]) {
        guard let port = port(for: session) else { return }
        port.postMessage(["action": "roi", "args": ["updates": updates]])
    }

    func updatePlan(
        for session: GeckoSession?,
        id: String,
        budget: Double? = nil,
        roi: Double? = nil,
        name: String? = nil
    ) {
        guard let port = port(for: session) else { return }
        var changes: [String: Any] = [:]
        if let budget { changes["budget"] = budget }
        if let roi { changes["roi"] = roi }
        if let name { changes["name"] = name }
        port.postMessage(["action": "update", "args": ["id": id, "changes": changes]])
    }

    func deletePlans(for session: GeckoSession?, ids: [String]) {
        guard let port = port(for: session) else { return }
        port.postMessage(["action": "delete", "args": ["ids": ids]])
    }

    func loadTemplates(for session: GeckoSession?) {
        guard let port = port(for: session) else { return }
        port.postMessage(["action": "apiList"])
    }

    func runApi(for session: GeckoSession?, path: String, method: String, body: String) {
        guard let port = port(for: session) else { return }
        port.postMessage([
            "action": "apiRun",
            "args": ["request": ["path": path, "method": method, "body": body]]
        ])
    }

    // MARK: - AddonPortDelegate

    func addonPortDidConnect(_ port: AddonPort) {
        // 只认这个扩展 + 这个端口名；顶层页面和内容脚本都收
        // （内容脚本的 frameId 有时不在 payload 里，按 isTopLevel 判会把它误杀掉）
        guard port.sender.extensionID == Self.extensionID,
              port.name == Self.portName,
              port.sender.isTopLevel || port.sender.environment == .contentScript else {
            port.disconnect()
            return
        }

        port.delegate = self
        let sessionID = port.sender.sessionIdentifier
        if let existing = ports[sessionID], existing !== port {
            existing.disconnect()
        }
        ports[sessionID] = port
        port.postMessage(["action": "state"])
    }

    func addonPort(_ port: AddonPort, didReceive message: Any) {
        guard let payload = Self.object(message),
              let type = payload["type"] as? String else {
            return
        }

        switch type {
        case "state":
            if let capture = Self.object(payload["capture"]) {
                snapshot.hasCapture = true
                snapshot.capturedAt = Self.date(capture["at"])
            } else {
                snapshot.hasCapture = false
                snapshot.capturedAt = nil
            }
            if let result = Self.object(payload["result"]) {
                apply(result)
            }
            snapshot.isQuerying = Self.bool(payload["running"]) ?? false
            notify()

        case "query":
            snapshot.isQuerying = false
            if Self.bool(payload["ok"]) == true, let result = Self.object(payload["result"]) {
                apply(result)
                lastError = nil
            } else {
                lastError = payload["error"] as? String ?? "查询失败"
            }
            notify()

        case "progress":
            if let progress = Self.object(payload["progress"]) {
                snapshot.page = Self.int(progress["page"]) ?? snapshot.page
                snapshot.loadedCount = Self.int(progress["count"]) ?? snapshot.loadedCount
                snapshot.isQuerying = true
            } else {
                snapshot.isQuerying = false
            }
            notify()

        case "reply":
            handleReply(payload)
            notify()

        default:
            break
        }
    }

    /// 详情 / 写操作 / 模板 / 控制台 的统一回执。
    private func handleReply(_ payload: [String: Any]) {
        let action = payload["action"] as? String ?? ""
        let ok = Self.bool(payload["ok"]) ?? false
        let error = payload["error"] as? String ?? ""
        let data = Self.object(payload["data"])

        switch action {
        case "detail":
            if ok, let row = data.flatMap({ Self.object($0["detail"]) }) {
                let info = Self.detailInfo(row)
                planDetail = info
                onDetail?(info, nil)
            } else {
                onDetail?(nil, error.isEmpty ? "详情读取失败" : error)
            }

        case "logs":
            let rows = Self.logRows(data?["rows"])
            let id = (data?["id"] as? String) ?? ""
            onLogs?(id, rows, ok ? nil : (error.isEmpty ? "日志读取失败" : error))

        case "roi", "update", "delete":
            let text = (data?["text"] as? String) ?? (ok ? "已提交" : error)
            if action == "update", let row = data.flatMap({ Self.object($0["detail"]) }) {
                let info = Self.detailInfo(row)
                planDetail = info
                onDetail?(info, nil)
            }
            onAction?(ok, text)

        case "apiList":
            onTemplates?(Self.templates(data?["items"]), ok ? nil : error)

        case "apiRun":
            let text = (data?["text"] as? String) ?? error
            onApiResult?(ok, text)

        default:
            break
        }
    }

    private static func detailInfo(_ row: [String: Any]) -> QianchuanDetailInfo {
        var info = QianchuanDetailInfo()
        info.id = row["id"] as? String ?? ""
        info.name = row["name"] as? String ?? ""
        info.status = row["status"] as? String ?? ""
        info.budget = number(row["budget"])
        info.roiTarget = number(row["roiTarget"])
        info.startTime = row["startTime"] as? String ?? ""
        info.endTime = row["endTime"] as? String ?? ""
        info.createTime = row["createTime"] as? String ?? ""
        info.creativeCount = int(row["creativeCount"]) ?? 0
        info.productCount = array(row["products"])?.count ?? 0
        return info
    }

    private static func logRows(_ any: Any?) -> [QianchuanLogRow] {
        guard let rows = array(any) else { return [] }
        return rows.compactMap { item in
            guard let row = object(item) else { return nil }
            return QianchuanLogRow(
                time: row["time"] as? String ?? "",
                title: row["title"] as? String ?? "",
                detail: row["detail"] as? String ?? ""
            )
        }
    }

    private static func templates(_ any: Any?) -> [QianchuanTemplate] {
        guard let rows = array(any) else { return [] }
        return rows.compactMap { item in
            guard let row = object(item) else { return nil }
            return QianchuanTemplate(
                path: row["path"] as? String ?? "",
                method: row["method"] as? String ?? "POST",
                at: date(row["at"]),
                body: row["body"] as? String ?? ""
            )
        }
    }

    func addonPortDidDisconnect(_ port: AddonPort) {
        let sessionID = port.sender.sessionIdentifier
        if ports[sessionID] === port {
            ports.removeValue(forKey: sessionID)
        }
    }

    // MARK: - 解析

    private func apply(_ result: [String: Any]) {
        var next = QianchuanSnapshot()
        next.hasCapture = snapshot.hasCapture
        next.capturedAt = snapshot.capturedAt
        next.updatedAt = Self.date(result["at"]) ?? Date()
        next.totalNum = Self.int(result["totalNum"])

        if let summary = Self.object(result["summary"]) {
            next.count = Self.int(summary["count"]) ?? 0
            next.spend = Self.number(summary["spend"]) ?? 0
            next.gmv = Self.number(summary["gmv"]) ?? 0
            next.orders = Self.number(summary["orders"]) ?? 0
            next.roi = Self.number(summary["roi"])
            next.runningCount = Self.int(summary["running"]) ?? 0
            next.warningCount = Self.int(summary["warning"]) ?? 0
        }

        if let rows = Self.array(result["plans"]) {
            next.plans = rows.compactMap { row in
                Self.object(row).map(Self.parsePlan)
            }
        }
        if next.count == 0 {
            next.count = next.plans.count
        }

        if let diagnosis = Self.object(result["diagnosis"]) {
            next.criticalCount = Self.int(diagnosis["critical"]) ?? 0
            next.warnCount = Self.int(diagnosis["warn"]) ?? 0
            if let rows = Self.array(diagnosis["rows"]) {
                next.notes = rows.compactMap { row in
                    guard let row = Self.object(row) else { return nil }
                    return QianchuanNote(
                        level: QianchuanNote.Level(raw: row["level"] as? String ?? "info"),
                        name: row["name"] as? String ?? "",
                        reason: row["reason"] as? String ?? "",
                        hint: row["hint"] as? String ?? ""
                    )
                }
            }
        }

        snapshot = next
    }

    private static func parsePlan(_ row: [String: Any]) -> QianchuanPlan {
        let status = row["status"] as? String ?? "未知"
        return QianchuanPlan(
            id: row["id"] as? String ?? UUID().uuidString,
            name: row["name"] as? String ?? "未命名计划",
            status: status,
            spend: number(row["spend"]),
            gmv: number(row["gmv"]),
            orders: number(row["orders"]),
            roi: number(row["roi"]),
            targetRoi: number(row["roiTarget"]),
            cpa: number(row["cpa"]),
            isRunning: (row["kind"] as? String) == "running" || status.contains("投放中")
        )
    }

    private func notify() {
        onUpdate?(snapshot)
    }

    // MARK: - JS 值转换

    /// Gecko 回传的值是 `[String: Any?]`，里面可能套着多层 Optional，
    /// 这里统一拆成纯 `[String: Any]` / `[Any]`，避免 Optional 套娃导致解析失败。
    static func unwrap(_ value: Any) -> Any? {
        if value is NSNull {
            return nil
        }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let child = mirror.children.first else { return nil }
            return unwrap(child.value)
        }
        if let dictionary = value as? NSDictionary {
            var output: [String: Any] = [:]
            for (key, item) in dictionary {
                guard let key = key as? String else { continue }
                if let unwrapped = unwrap(item) {
                    output[key] = unwrapped
                }
            }
            return output
        }
        if let array = value as? NSArray {
            return array.compactMap { unwrap($0 as Any) }
        }
        if let dictionary = value as? [String: Any?] {
            var output: [String: Any] = [:]
            for (key, item) in dictionary {
                guard let item else { continue }
                if let unwrapped = unwrap(item) {
                    output[key] = unwrapped
                }
            }
            return output
        }
        if let dictionary = value as? [String: Any] {
            var output: [String: Any] = [:]
            for (key, item) in dictionary {
                if let unwrapped = unwrap(item) {
                    output[key] = unwrapped
                }
            }
            return output
        }
        if let array = value as? [Any] {
            return array.compactMap { unwrap($0) }
        }
        return value
    }

    static func object(_ any: Any?) -> [String: Any]? {
        guard let any else { return nil }
        return unwrap(any) as? [String: Any]
    }

    static func array(_ any: Any?) -> [Any]? {
        guard let any else { return nil }
        return unwrap(any) as? [Any]
    }

    static func number(_ any: Any?) -> Double? {
        guard let any else { return nil }
        let value = unwrap(any) ?? any
        switch value {
        case let value as NSNumber:
            return value.doubleValue
        case let value as Double:
            return value
        case let value as Int:
            return Double(value)
        case let value as String:
            return Double(value)
        default:
            return nil
        }
    }

    static func int(_ any: Any?) -> Int? {
        number(any).map { Int($0) }
    }

    static func bool(_ any: Any?) -> Bool? {
        guard let any else { return nil }
        let value = unwrap(any) ?? any
        switch value {
        case let value as Bool:
            return value
        case let value as NSNumber:
            return value.boolValue
        default:
            return nil
        }
    }

    static func date(_ any: Any?) -> Date? {
        guard let millis = number(any), millis > 0 else { return nil }
        return Date(timeIntervalSince1970: millis > 100_000_000_000 ? millis / 1000 : millis)
    }
}
