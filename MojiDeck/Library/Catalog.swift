import Foundation

enum Deck: String, CaseIterable, Identifiable, Sendable {
    case recent, faces, hands, animals, symbols, media, kaomoji

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: "最近"
        case .faces: "笑脸"
        case .hands: "手势"
        case .animals: "动物"
        case .symbols: "爱心"
        case .media: "图库"
        case .kaomoji: "颜文字"
        }
    }

    var symbol: String {
        switch self {
        case .recent: "clock"
        case .faces: "face.smiling"
        case .hands: "hand.wave"
        case .animals: "pawprint"
        case .symbols: "heart"
        case .media: "photo"
        case .kaomoji: "character.bubble"
        }
    }
}

struct DeckItem: Identifiable, Equatable, Sendable {
    let deck: Deck
    let text: String
    let aliases: String
    var media: MediaFile?
    var favorite = false
    var pinned = false
    var tags: [String] = []
    var duplicateCount = 0
    var isCustomKaomoji: Bool { deck == .kaomoji && Catalog.moodByText[text] == nil }

    // Text entries use their exact content as their stable identifier.
    var id: String { media?.id ?? ("builtin:" + text) }
    var name: String { media != nil ? text : String(aliases.prefix { $0 != " " }) }
}

enum KaomojiMood: String, CaseIterable {
    case joy = "开心", sad = "低落", shock = "激动", daily = "日常"
    var symbol: String {
        switch self {
        case .joy: "sun.max"
        case .sad: "cloud.rain"
        case .shock: "bolt"
        case .daily: "cup.and.saucer"
        }
    }
}

enum Catalog {
    static let entries: [DeckItem] = Deck.allCases.flatMap { deck in
        (source[deck] ?? []).map { DeckItem(deck: deck, text: $0.0, aliases: $0.1) }
    }

    private static let source: [Deck: [(String, String)]] = [
        .faces: [
            ("😀", "开心 笑 smile happy"),
            ("😄", "大笑 笑脸 grin"),
            ("😂", "笑哭 哈哈 lol joy"),
            ("🤣", "笑翻 打滚 rofl"),
            ("🥹", "感动 含泪 touched"),
            ("🥰", "喜欢 幸福 love"),
            ("😍", "花痴 心动 heart eyes"),
            ("😘", "飞吻 亲亲 kiss"),
            ("😉", "眨眼 wink"),
            ("🤗", "抱抱 hug"),
            ("🤭", "偷笑 嘻嘻 giggle"),
            ("😎", "酷 墨镜 cool"),
            ("🥳", "庆祝 开心庆祝 party"),
            ("🤩", "崇拜 星星 star"),
            ("🤔", "思考 想想 hmm think"),
            ("🫡", "敬礼 收到 salute"),
            ("😏", "坏笑 smirk"),
            ("🙃", "倒脸 无语 upside"),
            ("😅", "汗 尴尬 sweat"),
            ("😐", "无语 面无表情 neutral"),
            ("🙄", "白眼 无语 roll"),
            ("😮", "惊讶 wow"),
            ("😳", "脸红 害羞 blush"),
            ("🥺", "委屈 求求 please"),
            ("😭", "大哭 伤心 cry"),
            ("😤", "生气 哼 huff"),
            ("😡", "愤怒 angry"),
            ("🤯", "爆炸 震惊 mind"),
            ("😴", "睡觉 困 sleep"),
            ("😵‍💫", "头晕 dizzy"),
            ("🫠", "融化 尴尬 melt"),
            ("🤫", "嘘 安静 shh"),
        ],
        .hands: [
            ("👍", "赞 好 支持 like thumbs up"),
            ("👎", "踩 差 dislike"),
            ("👏", "鼓掌 棒 clap"),
            ("🙌", "万岁 庆祝 hooray"),
            ("🫶", "比心 爱 heart hands"),
            ("🤝", "握手 合作 handshake"),
            ("🙏", "谢谢 拜托 pray thanks"),
            ("💪", "加油 力量 strong"),
            ("👌", "好的 可以 ok"),
            ("✌️", "胜利 耶 victory"),
            ("🤞", "祝福 好运 luck"),
            ("🤟", "爱你 love"),
            ("🤘", "摇滚 rock"),
            ("🤙", "电话 call"),
            ("👋", "再见 你好 wave hello"),
            ("🫰", "比心 手指 heart"),
            ("👀", "看 眼睛 eyes"),
            ("✍️", "写字 记录 write"),
            ("👉", "向右 指 right"),
            ("👈", "向左 指 left"),
            ("👆", "向上 指 up"),
            ("👇", "向下 指 down"),
            ("🤲", "捧手 palms"),
            ("🤌", "捏 手势 pinch"),
            ("👊", "出拳 拳头 fist"),
            ("✊", "握拳 加油 fight"),
            ("🤛", "左拳 left fist"),
            ("🤜", "右拳 right fist"),
            ("👐", "张手 open"),
            ("✋", "举手 停止 stop"),
            ("🫵", "你 指 you"),
            ("🖖", "长寿 vulcan"),
        ],
        .animals: [
            ("🐱", "猫 猫猫 小猫 cat"),
            ("😺", "猫笑 开心 cat"),
            ("😸", "猫猫开心 笑 cat"),
            ("😹", "猫笑哭 哈哈 cat"),
            ("😻", "猫喜欢 心动 cat"),
            ("😼", "猫猫无语 冷笑 cat"),
            ("🙀", "猫震惊 惊讶 cat"),
            ("😿", "猫哭 伤心 cat"),
            ("🐶", "狗 狗狗 dog"),
            ("🐹", "仓鼠 hamster"),
            ("🐰", "兔子 rabbit"),
            ("🦊", "狐狸 fox"),
            ("🐻", "熊 bear"),
            ("🐼", "熊猫 panda"),
            ("🐨", "考拉 koala"),
            ("🐯", "老虎 tiger"),
            ("🐮", "牛 cow"),
            ("🐷", "猪 pig"),
            ("🐸", "青蛙 frog"),
            ("🐵", "猴子 monkey"),
            ("🙈", "捂眼 害羞 see"),
            ("🙉", "捂耳 不听 hear"),
            ("🙊", "捂嘴 不说 speak"),
            ("🐥", "小鸡 chick"),
            ("🐧", "企鹅 penguin"),
            ("🦆", "鸭子 duck"),
            ("🐦", "小鸟 bird"),
            ("🐙", "章鱼 octopus"),
            ("🐳", "鲸鱼 whale"),
            ("🦋", "蝴蝶 butterfly"),
            ("🦄", "独角兽 unicorn"),
            ("🐾", "脚印 爪子 paw"),
        ],
        .symbols: [
            ("❤️", "红心 爱 love heart"),
            ("🧡", "橙心 heart"),
            ("💛", "黄心 heart"),
            ("💚", "绿心 heart"),
            ("💙", "蓝心 heart"),
            ("💜", "紫心 heart"),
            ("🖤", "黑心 heart"),
            ("🤍", "白心 heart"),
            ("💕", "爱心 喜欢 love"),
            ("💖", "闪耀爱心 love"),
            ("💔", "心碎 伤心 broken heart"),
            ("🔥", "火 热 fire"),
            ("✨", "闪亮 星星 sparkles"),
            ("🎉", "开心庆祝 撒花 party"),
            ("🎂", "生日 蛋糕 cake"),
            ("🎁", "礼物 gift"),
            ("🌹", "玫瑰 rose"),
            ("🌸", "樱花 flower"),
            ("🌻", "向日葵 sunflower"),
            ("🌈", "彩虹 rainbow"),
            ("☀️", "太阳 晴天 sun"),
            ("🌙", "月亮 晚安 moon"),
            ("⭐️", "星星 star"),
            ("⚡️", "闪电 lightning"),
            ("☕️", "咖啡 coffee"),
            ("🍵", "喝茶 tea"),
            ("🍻", "干杯 cheers"),
            ("💯", "满分 100"),
            ("✅", "确认 对 勾 done"),
            ("❌", "错误 叉 wrong"),
            ("❓", "问号 question"),
            ("💤", "晚安 睡觉 sleep"),
        ],
        .kaomoji: KaomojiMood.allCases.flatMap { kaomoji[$0] ?? [] }
    ]

    static let moodByText = Dictionary(uniqueKeysWithValues: kaomoji.flatMap { mood, entries in
        entries.map { ($0.0, mood) }
    })

    private static let kaomoji: [KaomojiMood: [(String, String)]] = [
        .joy: [
            ("(≧▽≦)", "开心 笑 happy"),
            ("(｡･ω･｡)", "可爱 卖萌 cute"),
            ("ヾ(≧∇≦)ﾉ", "开心庆祝 万岁 party"),
            ("(๑•̀ㅂ•́)و✧", "加油 努力 fight"),
            ("(づ｡◕‿‿◕｡)づ", "抱抱 hug"),
            ("(｡♥‿♥｡)", "爱 喜欢 love"),
            ("(˶ᵔᵕᵔ˶)", "微笑 smile"),
            ("(⁄⁄•⁄ω⁄•⁄⁄)", "害羞 blush"),
            ("(=^･ω･^=)", "猫猫 cat"),
        ],
        .sad: [
            ("(눈_눈)", "无语 鄙视 stare"),
            ("¯\\_(ツ)_/¯", "摊手 无奈 shrug"),
            ("(；一_一)", "尴尬 无语 awkward"),
            ("(╥﹏╥)", "哭 伤心 cry"),
            ("(つ﹏⊂)", "捂脸 难过 sad"),
            ("(´･_･`)", "委屈 sad"),
        ],
        .shock: [
            ("(╯°□°)╯︵┻━┻", "掀桌 生气 flip"),
            ("(＃￣ω￣)", "生气 哼 angry"),
            ("Σ(ﾟДﾟ)", "震惊 惊讶 wow"),
        ],
        .daily: [
            ("(￣▽￣)ノ", "再见 你好 hello"),
            ("m(_　_)m", "道歉 谢谢 sorry"),
            ("(￣o￣)zzZ", "睡觉 晚安 sleep"),
            ("(๑´ڡ`๑)", "美味 好吃 yum"),
            ("(•̀ᴗ•́)و", "收到 好 ok"),
            ("(｡･∀･)ﾉﾞ", "嗨 招手 wave"),
        ],
    ]
}
