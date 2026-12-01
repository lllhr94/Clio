import AgentKit
import Craft
import SwiftUI
import UserNotifications
import UIKit

extension TeamModel {
    // MARK: Demo

    func showDemo() {
        phase = .demo
        bots = [
            BotInfo(id: "chief", name: "团子", role: "贴身助理", color: "orange", main: true, preview: "明早 8 点叫你起床，记得带伞哦", lastAt: Now.ms - 600_000),
            BotInfo(id: "scout", name: "小探", role: "查资料 · 逛网页", color: "magenta"),
            BotInfo(id: "writer", name: "墨墨", role: "写东西 · 改稿子", color: "violet"),
            BotInfo(id: "chef", name: "饭团", role: "吃什么 · 怎么做", color: "green"),
        ]
        settings.mainBotId = "chief"
        rooms = [RoomInfo(id: "trip", name: "周末去哪玩", preview: "小探：查到三个地方", members: ["chief", "scout"])]
        approvals = [
            Approval(id: "a1", botId: "chief", tool: "新建日程", reason: "周六 10:00  和朋友去磁器口", detail: .init(text: "提前 60 分钟提醒"), at: Now.ms, answerable: true),
            Approval(id: "a2", botId: "chef", tool: "添加提醒事项", reason: "今晚 18:30  泡黄豆", at: Now.ms, answerable: true),
        ]
        doing = [Self.key(bot: "scout"): "搜索：周末天气"]
        if Shots.name == "services" || Shots.name == "service-detail" || Shots.name == "manage-models" {
            let magpie = Endpoint(
                id: "demo-magpie",
                name: "Magpie（喜鹊）",
                kind: .openaiResponses,
                baseURL: "http://192.168.1.8:3425/v1",
                models: ["gpt-5.3-codex", "claude-sonnet-4-5", "gemini-2.5-pro"],
                service: "magpie"
            )
            var magpieWithCatalog = magpie
            magpieWithCatalog.listed = [
                "gpt-5.3-codex", "gpt-5", "o3-mini",
                "claude-sonnet-4-5", "claude-opus-4-1", "claude-haiku-4-5",
                "gemini-2.5-pro", "gemini-2.5-flash",
                "deepseek-v4-pro", "deepseek-flash",
            ]
            let claude = Endpoint(
                id: "demo-claude",
                name: "Claude",
                kind: .anthropic,
                baseURL: "https://api.anthropic.com",
                models: ["claude-sonnet-4-5", "claude-opus-4-1"],
                service: "claude"
            )
            let kimi = Endpoint(
                id: "demo-kimi",
                name: "Kimi Code",
                kind: .openai,
                baseURL: "https://api.kimi.com/coding/v1",
                models: ["kimi-for-coding", "k3"],
                service: "kimi-code"
            )
            let deepseek = Endpoint(
                id: "demo-deepseek",
                name: "DeepSeek",
                kind: .openai,
                baseURL: "https://api.deepseek.com",
                models: ["deepseek-v4-pro", "deepseek-flash"],
                service: "deepseek"
            )
            settings.endpoints = [magpieWithCatalog, claude, kimi, deepseek]
            settings.defaultModel = "demo-magpie/gpt-5.3-codex"
            ServiceExtras.setPaused(false, for: "demo-magpie")
            ServiceExtras.setPaused(false, for: "demo-claude")
            ServiceExtras.setPaused(false, for: "demo-kimi")
            ServiceExtras.setPaused(true, for: "demo-deepseek")
        }
        if Shots.name == "sidebar-past" {
            let key = Self.key(bot: "chief")
            pinned = [key]
            leafBook[key] = [
                Leaf(id: "shot-old-route", title: "周末路线和雨天备选", at: Now.ms - 86_400_000, count: 7),
                Leaf(id: "shot-old-list", title: "带给同行朋友的清单", at: Now.ms - 172_800_000, count: 4),
            ]
        }
    }

    func fillDemoError() {
        let key = Self.key(bot: "chief")
        let advice = Explain.model(ProviderError(status: 429, "slow down"), service: "演示服务")
        append(Entry(id: UUID().uuidString, at: Now.ms - 1_000, message: .user("帮我看看周末的天气。")), to: key)
        append(Entry(id: UUID().uuidString, at: Now.ms,
                     message: .assistant(advice.title + "\n" + advice.detail),
                     note: true, next: advice.next?.rawValue), to: key)
    }

    /// For screenshots: one conversation with every kind of thing a reply can hold (steps, sources, 心绪,
    /// thinking, a heading, a list, a table, code, files written), and a checklist under way.
    func fillDemoChat() {
        let key = Self.key(bot: "chief")
        guard history(key).isEmpty else { return }
        var at = Now.ms - 300_000
        func add(_ message: Message, label: String? = nil, pulse: String? = nil, tokens: Int? = nil) {
            at += 4_000
            var entry = Entry(id: UUID().uuidString, at: at, message: message, speaker: message.role == .user ? nil : "chief", photos: [], label: label)
            entry.pulse = pulse
            entry.tokens = tokens
            append(entry, to: key)
        }
        add(.user("这周六想带朋友在重庆转一天，帮我看看天气，排个不太累的路线"))
        let search = ToolCall(id: "c1", name: "web_search", arguments: #"{"query":"重庆 周六 天气"}"#)
        add(.assistant("", toolCalls: [search], reasoning: "先查周六的天气，再按天气决定室内还是室外。"))
        add(.toolResult("周六 多云转小雨 14–19°C，下午 3 点后有雨。来源：https://www.weather.com.cn/weather/101040100.shtml", for: search), label: "搜索：重庆 周六 天气")
        let read = ToolCall(id: "c2", name: "web_read", arguments: #"{"url":"https://www.mafengwo.cn/travel-scenic-spot/mafengwo/10208.html"}"#)
        add(.assistant("", toolCalls: [read]))
        add(.toolResult("磁器口古镇……鹅岭二厂……重庆中国三峡博物馆…… https://www.mafengwo.cn/travel-scenic-spot/mafengwo/10208.html https://www.dianping.com/chongqing", for: read), label: "读网页：mafengwo.cn")
        let write = ToolCall(id: "c3", name: "write_file", arguments: #"{"path":"行程/周六.md"}"#)
        add(.assistant("", toolCalls: [write]))
        add(.toolResult("写好了：行程/周六.md", for: write), label: "书案：写 行程/周六.md")
        add(.assistant("""
        ## 周六路线：上午在外面，下午躲雨

        周六**多云转小雨**，下午三点后有雨，所以把要走路的放上午，下午进室内。

        1. **10:00 鹅岭二厂**：拍照的地方多，人还不挤
        2. **12:30 午饭**：附近的小面和豆花饭，吃完歇一会
        3. **14:30 三峡博物馆**：下雨也不怕，看完大概两小时

        | 时段 | 去哪 | 走路 |
        | :-- | :-- | --: |
        | 上午 | 鹅岭二厂 | 约 3 千步 |
        | 下午 | 三峡博物馆 | 约 4 千步 |

        记得带伞。路线我存进了 `行程/周六.md`，想改哪一段直接告诉我。
        """), pulse: "感受：想让这一天别被雨搅了\n回响：\n  - 上午的光适合拍照\n  - 博物馆比商场更像出来玩\n  - 豆花饭是重庆的底气\n读到：\n  - 朋友可能不常来重庆\n  - 「不太累」比「去得多」重要\n  - 也许想留点时间聊天\n想要：\n  - 把雨变成去博物馆的理由\n  - 让路线有余地", tokens: 2380)
        add(.user("再帮我把要带的东西列个清单"))
        setPlan(key, [
            PlanStep(text: "看一下周六下午的降雨时段", state: "done"),
            PlanStep(text: "按路线列出要带的东西", state: "doing"),
            PlanStep(text: "存进行程文件，加到提醒事项", state: "todo"),
        ])
    }

    func fillDemoVisualsChat() {
        let key = Self.key(bot: "chief")
        guard history(key).isEmpty else { return }
        if settings.endpoints.isEmpty {
            let demoEP = Endpoint(
                id: "demo-ds",
                name: "DeepSeek 演示",
                kind: .openai,
                baseURL: "https://api.deepseek.com/v1",
                models: ["deepseek-v4.1-flash", "deepseek-chat"]
            )
            settings.endpoints = [demoEP]
            settings.defaultModel = "demo-ds/deepseek-v4.1-flash"
        }
        var at = Now.ms - 180_000
        func add(_ message: Message, tokens: Int? = nil) {
            at += 4_000
            var entry = Entry(id: UUID().uuidString, at: at, message: message, speaker: message.role == .user ? nil : "chief", photos: [])
            entry.tokens = tokens
            append(entry, to: key)
        }
        add(.user("帮我梳理半导体洁净室与存储扩产板块的核心逻辑、公司对比和产业链传导"))
        add(.assistant("""
        ## 一、板块受益逻辑与语义对照

        按照 A 股红涨绿跌的习惯标注：

        | 细分方向 | 影响 | 核心逻辑 |
        | :-- | :-- | :-- |
        | 半导体设备 | 强利好 | 扩产必须购买设备 |
        | 洁净室工程 | 利好 | 新建晶圆厂刚需 |
        | DRAM 原厂 | 先好后分化 | 销量增加，价格见顶风险 |
        | NAND 原厂 | 偏利空 | 供过于求、价格下跌 |

        ```clio-visual
        {"type":"kpi","items":[{"label":"前三季度营收","value":"203.77 亿","delta":"同比 -9.81%","tone":"negative"},{"label":"三季度末在手订单","value":"38.22 亿","delta":"同比 +72.64%","tone":"positive"}],"source":"同花顺财经"}
        ```

        ```clio-visual
        {"type":"chart","chartKind":"line","title":"2026年在手订单变化（亿元）","unit":"亿元","series":[{"name":"在手订单","points":[{"x":"一季度末","y":22.1},{"x":"二季度末","y":29.4},{"x":"三季度末","y":38.22}]}],"footnote":"今年以来在手订单持续增长。","source":"新浪财经"}
        ```

        ```clio-visual
        {"type":"ranking","title":"2027年题材逻辑关注排序","maxScore":5,"ranking":[{"label":"半导体核心设备","score":5,"tone":"positive"},{"label":"洁净室及高纯工艺系统","score":4,"tone":"positive"},{"label":"封装测试","score":3,"tone":"positive"},{"label":"存储芯片及模组","score":2,"tone":"positive"}],"footnote":"主观产业逻辑评级，不代表上涨概率。"}
        ```

        ```mermaid
        flowchart LR
          A[存储涨价] --> B[晶圆厂扩产]
          B --> C[洁净室建设]
          B --> D[设备订单落地]
        ```
        """), tokens: 3420)
    }

    func leaveDemo() {
        doing = [:]
        loading = true
        startup = Task.detached(priority: .userInitiated) { InitialData.read() }
        Task { await prepare() }
    }
}
