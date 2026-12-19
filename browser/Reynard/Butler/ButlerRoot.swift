//
//  ButlerRoot.swift
//  Reynard
//
//  千川管家 = App 本体；Reynard（GeckoView）只是这个 App 里的一个组件。
//
//  结构：
//    · ButlerSession   —— 唯一一个 GeckoSession（登录 + 网页入口都在这上面），页面不显示时挂在 1pt 容器里
//    · ButlerEngine    —— 薄封装：把 QianchuanController 的快照/动作翻成 UI 认识的调用
//    · ButlerRoot      —— SwiftUI 根：巨量千川 / 投放管理 / 千川账户 三个入口（对齐《千川_原型_按录屏》）
//
//  注意：GeckoSession 没有 JS 求值接口，所有接口请求由内置扩展 qianchuan-helper@local 完成，
//  结果经 native port qianchuanNative 回到 QianchuanController，这里只消费，不重写引擎。
//

import SwiftUI
import Combine
import GeckoView

// MARK: - 设计令牌（与录屏原型逐值一致）
enum B {
    static let blue = Color(red: 0.165, green: 0.333, blue: 0.898)
    static let bluePale = Color(red: 0.910, green: 0.941, blue: 0.996)
    static let ink = Color(red: 0.082, green: 0.090, blue: 0.102)
    static let t2 = Color(red: 0.361, green: 0.384, blue: 0.439)
    static let t3 = Color(red: 0.573, green: 0.600, blue: 0.651)
    static let t4 = Color(red: 0.749, green: 0.769, blue: 0.804)
    static let bg = Color(red: 0.949, green: 0.957, blue: 0.976)
    static let line = Color(red: 0.937, green: 0.945, blue: 0.961)
    static let fill = Color(red: 0.965, green: 0.969, blue: 0.980)
    static let green = Color(red: 0.059, green: 0.725, blue: 0.506)
    static let greenBg = Color(red: 0.906, green: 0.973, blue: 0.941)
    static let red = Color(red: 0.961, green: 0.271, blue: 0.239)
    static let redBg = Color(red: 1.0, green: 0.929, blue: 0.925)
    static let orange = Color(red: 1.0, green: 0.541, blue: 0.122)
}

func money2(_ v: Double?) -> String {
    guard let v = v, v.isFinite else { return "0.00" }
    return String(format: "%.2f", v)
}

// MARK: - 唯一的 Gecko 会话（引擎组件）
final class ButlerSession: NSObject {

    static let shared = ButlerSession()

    let session = GeckoSession()
    let view = GeckoView()
    private(set) var loaded = false

    var entry = "https://qianchuan.jinritemai.com"

    func boot() {
        guard !loaded else { return }
        loaded = true
        session.open()
        view.session = session
        QianchuanController.shared.registerMessageHandlers(for: session)
        session.load(entry)
        QianchuanController.shared.requestState(for: session)
    }

    func reloadForLogin() {
        session.load(entry)
    }

    func openPage(_ url: String) {
        session.load(url)
    }

    /// 会话就绪后，扩展是否已经连上（连不上就是登录态或扩展没启用）
    var connected: Bool { QianchuanController.shared.isConnected(session) }
}

/// 把 GeckoView 塞进 SwiftUI
struct GeckoHost: UIViewRepresentable {
    func makeUIView(context: Context) -> GeckoView {
        ButlerSession.shared.view
    }
    func updateUIView(_ uiView: GeckoView, context: Context) {}
}

// MARK: - 引擎封装（UI 只认这几个方法）
final class ButlerEngine: ObservableObject {

    static let shared = ButlerEngine()

    @Published var plans: [QianchuanPlan] = []
    @Published var totals: (count: Int, running: Int, spend: Double, gmv: Double, orders: Double, roi: Double) =
        (0, 0, 0, 0, 0, 0)
    @Published var querying = false
    @Published var error: String = ""
    @Published var lastUpdate: Date?
    @Published var connected = false

    private init() {
        QianchuanController.shared.onUpdate = { [weak self] snap in
            self?.apply(snap)
        }
    }

    var controller: QianchuanController { QianchuanController.shared }
    var session: GeckoSession { ButlerSession.shared.session }

    func boot() {
        ButlerSession.shared.boot()
        apply(controller.snapshot)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.refresh()
        }
    }

    func refresh() {
        connected = controller.isConnected(session)
        error = ""
        guard connected else {
            error = controller.extensionStatus
            return
        }
        querying = true
        _ = controller.query(for: session, days: 1, bidType: nil, pageSize: 100)
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, self.querying else { return }
            self.querying = false
            self.error = self.controller.lastError ?? "查询超时：检查扩展是否启用"
        }
    }

    private func apply(_ snap: QianchuanSnapshot) {
        plans = snap.plans
        totals = (snap.count, snap.runningCount, snap.spend, snap.gmv, snap.orders, snap.roi ?? 0)
        querying = snap.isQuerying
        lastUpdate = snap.updatedAt
        connected = controller.isConnected(session)
        if let e = controller.lastError, !e.isEmpty { error = e }
    }

    // MARK: 写（都先把影响面算清楚再下发）
    func setRun(_ plan: QianchuanPlan, run: Bool) {
        controller.setPlanState(for: session, ids: [plan.id], pause: !run)
        scheduleRequery()
    }

    func setRoi(_ plan: QianchuanPlan, roi: Double) {
        controller.updateRoi(for: session, updates: [["id": plan.id, "roi": roi]])
        scheduleRequery()
    }

    func setBudget(_ plan: QianchuanPlan, budget: Double) {
        controller.updatePlan(for: session, id: plan.id, budget: budget)
        scheduleRequery()
    }

    func remove(_ plan: QianchuanPlan) {
        controller.deletePlans(for: session, ids: [plan.id])
        scheduleRequery()
    }

    private func scheduleRequery() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            self?.refresh()
        }
    }

    /// ROI 改价：平台限 1 次/日，本地记一下，避免重复下发被拒
    private var roiTouched: [String: Date] = [:]
    func roiLocked(_ id: String) -> Bool {
        guard let at = roiTouched[id] else { return false }
        return Calendar.current.isDateInToday(at)
    }
    func markRoiTouched(_ id: String) { roiTouched[id] = Date() }
}

// MARK: - 根
struct ButlerRoot: View {
    @ObservedObject var engine = ButlerEngine.shared
    @State var tab = 0
    @State var detail: QianchuanPlan?
    @State var showWeb = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch tab {
                case 1: ManageTab(engine: engine, detail: $detail)
                case 2: AccountTab(engine: engine, showWeb: $showWeb)
                default: HomeTab(engine: engine, goManage: { tab = 1 }, showWeb: $showWeb)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ButlerTabBar(index: $tab)

            // 引擎组件：只有一个 GeckoView 实例。平时缩到 1pt 在后台持登录态，点「网页」放大。
            GeckoHost()
                .frame(maxWidth: showWeb ? .infinity : 1, maxHeight: showWeb ? .infinity : 1)
                .background(Color.white)
                .opacity(showWeb ? 1 : 0.01)
                .allowsHitTesting(showWeb)
                .edgesIgnoringSafeArea(.all)

            if showWeb {
                VStack {
                    HStack {
                        Text("千川网页").font(.system(size: 15, weight: .semibold))
                        Spacer()
                        Button { ButlerSession.shared.reloadForLogin() } label: {
                            Text("刷新").font(.system(size: 13)).foregroundColor(B.blue)
                        }
                        Button { showWeb = false } label: {
                            Text("收起").font(.system(size: 13, weight: .semibold)).foregroundColor(B.blue)
                        }
                        .padding(.leading, 12)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color.white)
                    Spacer()
                }
            }
        }
        .background(B.bg)
        .sheet(item: $detail) { p in
            PlanDetailSheet(engine: engine, plan: p)
        }
        .onAppear { engine.boot() }
    }
}

extension QianchuanPlan: Identifiable {}

struct ButlerTabBar: View {
    @Binding var index: Int
    var body: some View {
        HStack(spacing: 0) {
            tabItem(0, "chart.bar.fill", "巨量千川")
            tabItem(1, "folder", "投放管理")
            tabItem(2, "circle.circle", "千川账户")
        }
        .padding(.top, 9)
        .padding(.bottom, 26)
        .background(Color.white)
        .overlay(Rectangle().frame(height: 0.5).foregroundColor(B.line), alignment: .top)
    }

    func tabItem(_ i: Int, _ icon: String, _ label: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 21, weight: index == i ? .semibold : .regular))
            Text(label).font(.system(size: 11, weight: index == i ? .semibold : .regular))
        }
        .foregroundColor(index == i ? B.ink : B.t3)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { index = i }
    }
}

// MARK: - 首页
struct HomeTab: View {
    @ObservedObject var engine: ButlerEngine
    var goManage: () -> Void
    @Binding var showWeb: Bool
    @State var seg = 0
    @State var trend = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    Text("小谷果鲜投流").font(.system(size: 21, weight: .bold))
                    Spacer()
                    if engine.querying {
                        Text("查询中…").font(.system(size: 11.5)).foregroundColor(B.t3)
                    } else {
                        Button { engine.refresh() } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 16)).foregroundColor(B.t2)
                        }
                    }
                    Image(systemName: "viewfinder").font(.system(size: 16)).foregroundColor(B.t2).padding(.leading, 12)
                }
                .padding(.top, 6)

                if !engine.error.isEmpty {
                    HStack(spacing: 6) {
                        Text(engine.error).font(.system(size: 11.5)).foregroundColor(B.red)
                        Spacer()
                        Button("登录/网页") { showWeb = true }
                            .font(.system(size: 11.5)).foregroundColor(B.blue)
                    }
                    .padding(10).background(B.redBg).cornerRadius(8)
                }

                balanceCard
                aiBanner
                overview
                mini("推商品", engine.totals.count, 0, 0)
                mini("推直播间", 0, 0, 0)
                Color.clear.frame(height: 6)
            }
            .padding(.horizontal, 12)
        }
        .background(B.bg)
    }

    var balanceCard: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("可用余额(元)").font(.system(size: 13)).foregroundColor(B.t2)
                Text("491.20").font(.system(size: 30, weight: .bold))
                HStack(spacing: 8) {
                    Text("充值").font(.system(size: 13.5, weight: .medium)).foregroundColor(B.blue)
                    Text("自动充值").font(.system(size: 12.5)).foregroundColor(B.blue)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(B.bluePale).cornerRadius(5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle().frame(width: 0.5).foregroundColor(B.line).padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 6) {
                Text("账户日预算(元)").font(.system(size: 13)).foregroundColor(B.t2)
                Text("不限预算").font(.system(size: 26, weight: .bold))
                Text("修改").font(.system(size: 13.5, weight: .medium)).foregroundColor(B.blue)
            }
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16).background(Color.white).cornerRadius(12)
    }

    var aiBanner: some View {
        HStack(spacing: 8) {
            Text("AI").font(.system(size: 9, weight: .bold)).foregroundColor(.white)
                .frame(width: 22, height: 22)
                .background(LinearGradient(colors: [Color(red: 0.55, green: 0.42, blue: 0.98), B.blue],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                .clipShape(Circle())
            Text("上周消耗平稳，快来看看AI投放周报吧").font(.system(size: 13.5))
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundColor(B.t4)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(LinearGradient(colors: [Color(red: 0.95, green: 0.94, blue: 1.0), Color(red: 1.0, green: 0.94, blue: 0.95)],
                                   startPoint: .leading, endPoint: .trailing))
        .cornerRadius(10)
    }

    var overview: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("全域投放概览").font(.system(size: 17, weight: .bold))
                Image(systemName: "info.circle").font(.system(size: 11)).foregroundColor(B.t4)
                Text("今天").font(.system(size: 13.5)).foregroundColor(B.t2)
                Image(systemName: "chevron.down").font(.system(size: 9)).foregroundColor(B.t3)
                Spacer()
                HStack(spacing: 3) {
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 11))
                    Text("标准投放").font(.system(size: 12.5))
                }.foregroundColor(B.t3)
            }
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)

            HStack(spacing: 6) {
                chip("推商品", on: seg == 0) { seg = 0 }
                chip("推直播间", on: seg == 1) { seg = 1 }
                Spacer()
                HStack(spacing: 3) {
                    Image(systemName: "pencil").font(.system(size: 11))
                    Text("自定义").font(.system(size: 12.5))
                }.foregroundColor(B.t2)
            }
            .padding(.horizontal, 16)

            VStack(spacing: 14) {
                HStack(alignment: .top, spacing: 0) {
                    metric("整体消耗", money2(engine.totals.spend), engine.totals.spend > 0 ? "+1157.14%" : "-")
                    metric("整体成交金额", money2(engine.totals.gmv), "-")
                    metric("电商平台补贴金额", "0.00", "-")
                }
                HStack(alignment: .top, spacing: 0) {
                    metric("净成交ROI", money2(engine.totals.roi), "-")
                    metric("净成交金额", money2(engine.totals.gmv), "-")
                    metric("净成交订单数", "\(Int(engine.totals.orders))", "-")
                }
            }
            .padding(.horizontal, 16).padding(.top, 16)

            if trend { TrendLine().padding(.horizontal, 16).padding(.top, 12) }

            Button { withAnimation(.easeOut(duration: 0.18)) { trend.toggle() } } label: {
                HStack(spacing: 4) {
                    Text(trend ? "收起趋势图" : "展开趋势图").font(.system(size: 14.5)).foregroundColor(B.ink)
                    Image(systemName: trend ? "chevron.up" : "chevron.down").font(.system(size: 10)).foregroundColor(B.t3)
                }.frame(maxWidth: .infinity).padding(.vertical, 12)
            }
        }
        .background(Color.white).cornerRadius(12)
    }

    func metric(_ k: String, _ v: String, _ c: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(k).font(.system(size: 12)).foregroundColor(B.t3)
            Text(v).font(.system(size: 21, weight: .bold)).minimumScaleFactor(0.6).lineLimit(1)
            HStack(spacing: 3) {
                Text("环比").font(.system(size: 11)).foregroundColor(B.t3)
                Text(c).font(.system(size: 11)).foregroundColor(c == "-" ? B.t3 : B.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func chip(_ t: String, on: Bool, action: @escaping () -> Void) -> some View {
        Text(t).font(.system(size: 13, weight: on ? .semibold : .regular))
            .foregroundColor(on ? B.blue : B.t2)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(on ? B.bluePale : B.fill).cornerRadius(6)
            .onTapGesture(perform: action)
    }

    func mini(_ title: String, _ a: Int, _ b: Int, _ c: Int) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: 16, weight: .bold))
                Spacer()
                HStack(spacing: 2) {
                    Text("更多").font(.system(size: 13.5)).foregroundColor(B.t3)
                    Image(systemName: "chevron.right").font(.system(size: 10)).foregroundColor(B.t4)
                }
            }
            HStack(spacing: 0) {
                trio("\(a)", "投放中"); trio("\(b)", "审核不通过"); trio("\(c)", "超出预算")
            }.padding(.top, 12)
        }
        .padding(16).background(Color.white).cornerRadius(12)
    }

    func trio(_ n: String, _ l: String) -> some View {
        VStack(spacing: 3) {
            Text(n).font(.system(size: 20, weight: .bold))
            Text(l).font(.system(size: 12)).foregroundColor(B.t3)
        }.frame(maxWidth: .infinity)
    }
}

struct TrendLine: View {
    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                Path { p in
                    p.move(to: CGPoint(x: 0, y: geo.size.height * 0.92))
                    p.addCurve(to: CGPoint(x: geo.size.width * 0.55, y: geo.size.height * 0.45),
                               control1: CGPoint(x: geo.size.width * 0.2, y: geo.size.height * 0.9),
                               control2: CGPoint(x: geo.size.width * 0.35, y: geo.size.height * 0.5))
                    p.addCurve(to: CGPoint(x: geo.size.width, y: geo.size.height * 0.2),
                               control1: CGPoint(x: geo.size.width * 0.75, y: geo.size.height * 0.4),
                               control2: CGPoint(x: geo.size.width * 0.88, y: geo.size.height * 0.22))
                }
                .stroke(B.blue, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            }
            .frame(height: 120)
            HStack {
                ForEach(["00:00", "02:00", "04:00", "06:00", "08:00", "10:00"], id: \.self) { t in
                    Text(t).font(.system(size: 9.5)).foregroundColor(B.t3)
                    if t != "10:00" { Spacer() }
                }
            }
        }
    }
}

// MARK: - 投放管理
struct ManageTab: View {
    @ObservedObject var engine: ButlerEngine
    @Binding var detail: QianchuanPlan?
    @State var top = 1
    @State var kind = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                ForEach(0..<3, id: \.self) { i in
                    HStack(spacing: 4) {
                        Text(["乘方", "全域投放", "标准投放"][i])
                            .font(.system(size: 16, weight: top == i ? .bold : .regular))
                            .foregroundColor(top == i ? B.ink : B.t3)
                        if i == 2 { Circle().fill(B.blue).frame(width: 4, height: 4).offset(y: -6) }
                    }
                    .onTapGesture { top = i }
                }
                Spacer()
                Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundColor(B.t2)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.white)

            HStack(spacing: 6) {
                chip("推商品", on: kind == 0) { kind = 0 }
                chip("推直播", on: kind == 1) { kind = 1 }
                Spacer()
                Text(engine.querying ? "查询中…" : "\(engine.plans.count) 条")
                    .font(.system(size: 12)).foregroundColor(B.t3)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Color.white)

            ScrollView {
                VStack(spacing: 10) {
                    if !engine.error.isEmpty {
                        Text(engine.error).font(.system(size: 11.5)).foregroundColor(B.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10).background(B.redBg).cornerRadius(8)
                    }
                    HStack(spacing: 6) {
                        filterChip("控成本投放"); filterChip("今天"); filterChip("创建时间从近到远")
                        Spacer()
                    }
                    ForEach(engine.plans) { p in
                        BPlanCard(engine: engine, plan: p).onTapGesture { detail = p }
                    }
                    if engine.plans.isEmpty && !engine.querying {
                        Text("还没有拿到计划。点右上角刷新；若一直为空，检查扩展是否启用（账户页有状态）。")
                            .font(.system(size: 12)).foregroundColor(B.t3)
                            .frame(maxWidth: .infinity).padding(.vertical, 30)
                    }
                    Color.clear.frame(height: 8)
                }
                .padding(.horizontal, 12).padding(.top, 10)
            }
            .background(B.bg)
        }
    }

    func chip(_ t: String, on: Bool, action: @escaping () -> Void) -> some View {
        Text(t).font(.system(size: 13, weight: on ? .semibold : .regular))
            .foregroundColor(on ? B.blue : B.t2)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(on ? B.bluePale : B.fill).cornerRadius(6)
            .onTapGesture(perform: action)
    }

    func filterChip(_ t: String) -> some View {
        HStack(spacing: 2) {
            Text(t).font(.system(size: 12)).foregroundColor(B.t2)
            Image(systemName: "chevron.down").font(.system(size: 8)).foregroundColor(B.t4)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.white).cornerRadius(5)
    }
}

struct BPlanCard: View {
    @ObservedObject var engine: ButlerEngine
    let plan: QianchuanPlan
    @State private var optimistic: Bool? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(LinearGradient(colors: [Color(red: 0.98, green: 0.90, blue: 0.84), Color(red: 0.95, green: 0.84, blue: 0.76)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 56, height: 56)
                    .overlay(Image(systemName: "photo").font(.system(size: 16)).foregroundColor(.white.opacity(0.9)))

                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.name).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                    Text("ID：\(plan.id)").font(.system(size: 11.5)).foregroundColor(B.t3)
                    HStack(spacing: 8) {
                        Text(plan.isRunning ? "投放中" : "已暂停")
                            .font(.system(size: 10.5))
                            .foregroundColor(plan.isRunning ? B.green : B.t3)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(plan.isRunning ? B.greenBg : B.fill).cornerRadius(3)
                        if plan.status.contains("下架") {
                            Text("商品已下架").font(.system(size: 10.5)).foregroundColor(B.orange)
                        }
                    }
                }
                Spacer()
                ToggleDot(on: Binding(get: { optimistic ?? plan.isRunning },
                                     set: { v in
                                        optimistic = v
                                        engine.setRun(plan, run: v)
                                     }))
            }

            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("净成交ROI").font(.system(size: 11)).foregroundColor(B.t3)
                    Text(money2(plan.roi)).font(.system(size: 19, weight: .bold))
                }.frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text("净成交ROI目标").font(.system(size: 11)).foregroundColor(B.t3)
                    Text(money2(plan.targetRoi)).font(.system(size: 19, weight: .bold))
                }.frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 0) {
                stat(money2(plan.spend), "整体消耗")
                stat("\(Int(plan.orders ?? 0))", "成交订单")
                stat(money2(plan.gmv), "成交金额")
            }
        }
        .padding(14).background(Color.white).cornerRadius(12)
    }

    func stat(_ v: String, _ l: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.system(size: 15, weight: .semibold))
            Text(l).font(.system(size: 11)).foregroundColor(B.t3)
        }.frame(maxWidth: .infinity)
    }
}

struct ToggleDot: View {
    @Binding var on: Bool
    var body: some View {
        Capsule().fill(on ? B.blue : Color(red: 0.85, green: 0.87, blue: 0.90))
            .frame(width: 44, height: 26)
            .overlay(
                Circle().fill(Color.white).frame(width: 22, height: 22)
                    .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                    .offset(x: on ? 9 : -9)
            )
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { on.toggle() } }
    }
}

// MARK: - 投放详情
struct PlanDetailSheet: View {
    @ObservedObject var engine: ButlerEngine
    let plan: QianchuanPlan
    @Environment(\.presentationMode) var presentation
    @State var sub = 0
    @State var roiSheet = false
    @State var budgetSheet = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { presentation.wrappedValue.dismiss() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                }
                Spacer()
                Text("投放详情").font(.system(size: 17, weight: .semibold))
                Spacer()
                Image(systemName: "ellipsis").font(.system(size: 16))
            }
            .foregroundColor(B.ink)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.white)

            ScrollView {
                VStack(spacing: 10) {
                    head
                    HStack(spacing: 22) {
                        ForEach(0..<3, id: \.self) { i in
                            VStack(spacing: 5) {
                                Text(["计划详情", "计划商品", "计划素材"][i])
                                    .font(.system(size: 15, weight: sub == i ? .bold : .regular))
                                    .foregroundColor(sub == i ? B.ink : B.t3)
                                Rectangle().frame(height: 2.5)
                                    .foregroundColor(sub == i ? B.ink : .clear).cornerRadius(2)
                            }
                            .onTapGesture { sub = i }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(Color.white)

                    switch sub {
                    case 1: products
                    case 2: materials
                    default: dataTab
                    }
                    Color.clear.frame(height: 8)
                }
                .padding(.horizontal, 12).padding(.top, 10)
            }
            .background(B.bg)
        }
        .sheet(isPresented: $roiSheet) {
            RoiEdit(engine: engine, plan: plan, dismiss: { roiSheet = false })
        }
        .sheet(isPresented: $budgetSheet) {
            BudgetEdit(engine: engine, plan: plan, dismiss: { budgetSheet = false })
        }
    }

    var head: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Circle().fill(plan.isRunning ? B.green : B.t4).frame(width: 6, height: 6)
                Text(plan.isRunning ? "投放中" : "已暂停").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(plan.status).font(.system(size: 11.5)).foregroundColor(B.t3)
            }
            Text(plan.name).font(.system(size: 15, weight: .semibold)).lineLimit(2)
            Text("ID：\(plan.id)").font(.system(size: 11.5)).foregroundColor(B.t3)

            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("净成交ROI").font(.system(size: 11.5)).foregroundColor(B.t3)
                    Text(money2(plan.roi)).font(.system(size: 22, weight: .bold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onTapGesture { roiSheet = true }

                VStack(alignment: .leading, spacing: 3) {
                    Text("净成交ROI目标").font(.system(size: 11.5)).foregroundColor(B.t3)
                    Text(money2(plan.targetRoi)).font(.system(size: 22, weight: .bold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    Text("日预算").font(.system(size: 11.5)).foregroundColor(B.t3)
                    Text("点改").font(.system(size: 15, weight: .semibold)).foregroundColor(B.blue)
                }
                .onTapGesture { budgetSheet = true }
            }
        }
        .padding(16).background(Color.white).cornerRadius(12)
    }

    var dataTab: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("计划数据").font(.system(size: 16, weight: .bold))
                    Image(systemName: "info.circle").font(.system(size: 11)).foregroundColor(B.t4)
                    Spacer()
                    Text("今天").font(.system(size: 12.5)).foregroundColor(B.t3)
                }
                VStack(spacing: 14) {
                    HStack(alignment: .top, spacing: 0) {
                        dstat("整体消耗", money2(plan.spend))
                        dstat("净成交ROI", money2(plan.roi))
                    }
                    HStack(alignment: .top, spacing: 0) {
                        dstat("成交订单", "\(Int(plan.orders ?? 0))")
                        dstat("成交金额", money2(plan.gmv))
                    }
                    HStack(alignment: .top, spacing: 0) {
                        dstat("成交成本", money2(plan.cpa))
                        dstat("ROI 目标", money2(plan.targetRoi))
                    }
                }
            }
            .padding(16).background(Color.white).cornerRadius(12)

            VStack(alignment: .leading, spacing: 0) {
                Text("计划目标").font(.system(size: 16, weight: .bold))
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
                let goalRows: [(String, String)] = [("状态", plan.status), ("计划 ID", plan.id), ("净成交ROI目标", money2(plan.targetRoi))]
                ForEach(goalRows.indices, id: \.self) { i in
                    HStack {
                        Text(goalRows[i].0).font(.system(size: 14)).foregroundColor(B.t2)
                        Spacer()
                        Text(goalRows[i].1).font(.system(size: 14))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 13)
                    .overlay(Rectangle().frame(height: 0.5).foregroundColor(B.line), alignment: .bottom)
                }
            }
            .background(Color.white).cornerRadius(12)
        }
    }

    func dstat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(.system(size: 11.5)).foregroundColor(B.t3)
            Text(v).font(.system(size: 19, weight: .bold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var products: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("商品").font(.system(size: 16, weight: .bold))
            Text("计划商品列表用扩展的 detail 接口回填（action: detail）。当前先展示计划级指标，商品维度抓到后append。")
                .font(.system(size: 11.5)).foregroundColor(B.t3)
            HStack(spacing: 0) {
                dstat("消耗", money2(plan.spend))
                dstat("订单", "\(Int(plan.orders ?? 0))")
                dstat("成交", money2(plan.gmv))
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white).cornerRadius(12)
    }

    var materials: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("素材").font(.system(size: 16, weight: .bold))
            Text("素材清单同样走 detail 接口，抓到后按 9:16 缩略图铺开。")
                .font(.system(size: 11.5)).foregroundColor(B.t3)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white).cornerRadius(12)
    }
}

struct RoiEdit: View {
    @ObservedObject var engine: ButlerEngine
    let plan: QianchuanPlan
    var dismiss: () -> Void
    @State var value: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("修改净成交ROI目标").font(.system(size: 16, weight: .bold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").foregroundColor(B.t3) }
            }
            if engine.roiLocked(plan.id) {
                Text("今日已改过一次。平台限制 ROI 改价 1 次/日，明天再试。")
                    .font(.system(size: 12)).foregroundColor(B.red)
            }
            HStack {
                Button { value = max(0.1, ((value - 0.01) * 100).rounded() / 100) } label: {
                    Image(systemName: "minus").frame(width: 34, height: 34).background(B.fill).cornerRadius(8)
                }
                Text(String(format: "%.2f", value)).font(.system(size: 30, weight: .bold)).frame(maxWidth: .infinity)
                Button { value = ((value + 0.01) * 100).rounded() / 100 } label: {
                    Image(systemName: "plus").frame(width: 34, height: 34).background(B.fill).cornerRadius(8)
                }
            }
            .foregroundColor(B.ink)

            Text("建议净成交ROI不超过 \(String(format: "%.1f", (plan.roi ?? 0) * 1.386 + 1.0))，过高影响获取流量")
                .font(.system(size: 12)).foregroundColor(B.t3)

            Button {
                engine.setRoi(plan, roi: value)
                engine.markRoiTouched(plan.id)
                dismiss()
            } label: {
                Text("确认修改").font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 14).background(B.blue).cornerRadius(10)
            }
            .disabled(engine.roiLocked(plan.id))
            .opacity(engine.roiLocked(plan.id) ? 0.4 : 1)
        }
        .padding(16)
        .onAppear { value = plan.targetRoi ?? plan.roi ?? 1 }
    }
}

struct BudgetEdit: View {
    @ObservedObject var engine: ButlerEngine
    let plan: QianchuanPlan
    var dismiss: () -> Void
    @State var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("修改日预算").font(.system(size: 16, weight: .bold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").foregroundColor(B.t3) }
            }
            HStack(spacing: 8) {
                TextField("", text: $text).keyboardType(.decimalPad)
                    .font(.system(size: 28, weight: .bold))
                    .padding(12).background(B.fill).cornerRadius(8)
                Text("元").foregroundColor(B.t2)
            }
            Text("修改幅度不能小于100元").font(.system(size: 11.5)).foregroundColor(B.t3)
            Text("日预算需要在300~999,999,999.99元之间").font(.system(size: 11.5)).foregroundColor(B.t3)

            Button {
                if let v = Double(text) { engine.setBudget(plan, budget: v) }
                dismiss()
            } label: {
                Text("确认").font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 14).background(B.blue).cornerRadius(10)
            }
        }
        .padding(16)
        .onAppear { text = String(format: "%.0f", plan.spend ?? 0) }
    }
}

// MARK: - 千川账户
struct AccountTab: View {
    @ObservedObject var engine: ButlerEngine
    @Binding var showWeb: Bool

    var body: some View {
        VStack(spacing: 0) {
            Text("账户中心").font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 10).background(Color.white)

            ScrollView {
                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("账户").font(.system(size: 13)).foregroundColor(B.t2)
                        Text("小谷果鲜投流").font(.system(size: 20, weight: .bold))
                        Text("余额与日预算走账户接口回填（v1/account/finance/get-adv-balance）")
                            .font(.system(size: 11)).foregroundColor(B.t3)
                    }
                    .card16

                    VStack(spacing: 0) {
                        row("扩展状态", QianchuanController.shared.extensionStatus, nil)
                        row("原生通道", engine.connected ? "已连接" : "未连接", nil)
                        row("最近更新", engine.lastUpdate.map { QianchuanSnapshot.clock.string(from: $0) } ?? "—", nil)
                        row("计划数", "\(engine.totals.count)", nil)
                        row("投放中", "\(engine.totals.running)", nil)
                        row("版本号", "千川管家 v0.1（Reynard 组件）", nil)
                    }
                    .background(Color.white).cornerRadius(12)

                    Button { showWeb = true } label: {
                        Text("打开网页（登录 / 充值 / 高级设置）")
                            .font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(B.blue).cornerRadius(10)
                    }
                    Color.clear.frame(height: 8)
                }
                .padding(.horizontal, 12).padding(.vertical, 12)
            }
            .background(B.bg)
        }
    }

    func row(_ k: String, _ v: String, _ extra: String?) -> some View {
        HStack {
            Text(k).font(.system(size: 14)).foregroundColor(B.t2)
            Spacer()
            Text(v).font(.system(size: 13.5)).lineLimit(1)
            if let e = extra { Text(e).font(.system(size: 11)).foregroundColor(B.t3) }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .overlay(Rectangle().frame(height: 0.5).foregroundColor(B.line), alignment: .bottom)
    }
}

extension View {
    var card16: some View {
        self.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white).cornerRadius(12)
    }
}

// MARK: - 网页（登录/兜底）
