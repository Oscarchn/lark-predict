import Foundation

/// Three-tier Feishu IM reaction `emoji_type` catalog:
/// - `officialSpecs`: Full official Feishu Open Platform reaction set (182 codes from `emojis-introduce`)
///   for recognition, group follow-along, telemetry display, and API sending.
/// - `curatedSpecs` (`allSpecs`): 42 mutually-exclusive, workplace-safe curated emojis split into
///   `work` (28, safe for all groups/threads/DMs) and `casual` (14, unlocked in P2P DMs or per-chat overrides).
/// - Dynamic follow-along: safe `extended` official emojis already reacted by colleagues on the latest message
///   are dynamically merged into `gemini-decision-1` candidates for 1-click follow-along.
public enum FeishuReactionCatalog {
    public enum Tier: String, Codable, Equatable, Sendable {
        case work
        case casual
        case extended
    }

    public struct Spec: Equatable, Sendable {
        public let emojiType: String
        public let glyph: String
        public let defaultLabel: String
        public let tier: Tier
        public let criteria: String
        public let allowAutoFollowAlong: Bool

        public init(
            emojiType: String,
            glyph: String,
            defaultLabel: String,
            tier: Tier = .extended,
            criteria: String = "",
            allowAutoFollowAlong: Bool = true
        ) {
            self.emojiType = emojiType
            self.glyph = glyph
            self.defaultLabel = defaultLabel
            self.tier = tier
            self.criteria = criteria.isEmpty ? defaultLabel : criteria
            self.allowAutoFollowAlong = allowAutoFollowAlong
        }
    }

    /// Canonical aliases normalized before lookup (e.g. Feishu desktop `SaluteFace` -> `SALUTE`).
    private static let canonicalAliases: [String: String] = [
        "saluteface": "SALUTE",
    ]

    /// Complete official Feishu IM reaction `emoji_type` catalog (synchronized with official `emojis-introduce`).
    public static let officialSpecs: [Spec] = [
        // MARK: - Tier 1A: Curated Work-Safe Core (28 — active in all groups, threads, and P2P chats)
        Spec(emojiType: "OK", glyph: "👌", defaultLabel: "收到", tier: .work,
             criteria: "收到、明白、好的、按你说的办"),
        Spec(emojiType: "THUMBSUP", glyph: "👍", defaultLabel: "点赞", tier: .work,
             criteria: "点赞、认可、辛苦了、赞同方案或结论"),
        Spec(emojiType: "DONE", glyph: "✅", defaultLabel: "已搞定", tier: .work,
             criteria: "已搞定、已完成、确认解决或闭环"),
        Spec(emojiType: "Get", glyph: "💡", defaultLabel: "Get", tier: .work,
             criteria: "Get到了、明白这个关键信息或要点"),
        Spec(emojiType: "JIAYI", glyph: "➕", defaultLabel: "+1", tier: .work,
             criteria: "+1、附议、我也一样、同感支持"),
        Spec(emojiType: "THANKS", glyph: "🙏", defaultLabel: "感谢", tier: .work,
             criteria: "感谢对方帮忙、支持或提供信息"),
        Spec(emojiType: "OnIt", glyph: "🏃", defaultLabel: "跟进中", tier: .work,
             criteria: "我这就去办、正在处理、马上跟进"),
        Spec(emojiType: "APPLAUSE", glyph: "👏", defaultLabel: "鼓掌", tier: .work,
             criteria: "鼓掌、干得漂亮、赞赏成果或推进顺利"),
        Spec(emojiType: "HEART", glyph: "❤️", defaultLabel: "暖心", tier: .work,
             criteria: "暖心感谢、感动、非常喜欢或贴心"),
        Spec(emojiType: "LGTM", glyph: "🚀", defaultLabel: "LGTM", tier: .work,
             criteria: "看起来没问题、评审通过、可以发版推进"),
        Spec(emojiType: "OneSecond", glyph: "⏳", defaultLabel: "稍等", tier: .work,
             criteria: "稍等一下、我看一眼马上回"),
        Spec(emojiType: "SALUTE", glyph: "🫡", defaultLabel: "致敬", tier: .work,
             criteria: "致敬、辛苦扛事、带病坚持或打工人敬礼"),
        Spec(emojiType: "Yes", glyph: "🙆", defaultLabel: "同意", tier: .work,
             criteria: "同意、可以、没问题、确认拍板"),
        Spec(emojiType: "SMILE", glyph: "😊", defaultLabel: "微笑", tier: .work,
             criteria: "礼貌微笑、温和友好回应"),
        Spec(emojiType: "LAUGH", glyph: "😄", defaultLabel: "开心", tier: .work,
             criteria: "开心大笑、轻松愉快、好笑好玩"),
        Spec(emojiType: "PARTY", glyph: "🎉", defaultLabel: "庆祝", tier: .work,
             criteria: "庆祝好消息、发版成功或里程碑达成"),
        Spec(emojiType: "MUSCLE", glyph: "💪", defaultLabel: "加油", tier: .work,
             criteria: "加油打气、冲、一起拿下"),
        Spec(emojiType: "FISTBUMP", glyph: "🤜", defaultLabel: "碰拳", tier: .work,
             criteria: "碰拳默契、配合漂亮、击拳致意"),
        Spec(emojiType: "HIGHFIVE", glyph: "🙌", defaultLabel: "击掌", tier: .work,
             criteria: "击掌庆祝、太棒了、一起赢"),
        Spec(emojiType: "THINKING", glyph: "🤔", defaultLabel: "思考", tier: .work,
             criteria: "正在思考、有点意思、需要评估琢磨一下"),
        Spec(emojiType: "WOW", glyph: "😮", defaultLabel: "哇", tier: .work,
             criteria: "惊讶惊叹、没想到、挺厉害的"),
        Spec(emojiType: "FACEPALM", glyph: "🤦", defaultLabel: "捂脸", tier: .work,
             criteria: "捂脸无奈、踩坑哭笑不得、尴尬好笑"),
        Spec(emojiType: "Fire", glyph: "🔥", defaultLabel: "火", tier: .work,
             criteria: "太火了、很燃、爆款或高热度好进展"),
        Spec(emojiType: "AWESOMEN", glyph: "🤙", defaultLabel: "666", tier: .work,
             criteria: "666、牛、操作太强了、佩服"),
        Spec(emojiType: "Trophy", glyph: "🏆", defaultLabel: "奖杯", tier: .work,
             criteria: "满分战绩、拿奖级别的漂亮成果"),
        Spec(emojiType: "Pin", glyph: "📌", defaultLabel: "记下了", tier: .work,
             criteria: "记下来了、标记重点、待后续跟进"),
        Spec(emojiType: "Coffee", glyph: "☕️", defaultLabel: "咖啡", tier: .work,
             criteria: "提神续命、加班辛苦、来杯咖啡歇会儿"),
        Spec(emojiType: "BubbleTea", glyph: "🧋", defaultLabel: "奶茶", tier: .work,
             criteria: "请喝奶茶、下午茶摸鱼、小确幸犒劳"),

        // MARK: - Tier 1B: Curated Casual & Banter Pool (14 — unlocked in P2P DMs or per-chat overrides)
        Spec(emojiType: "LOL", glyph: "😂", defaultLabel: "笑哭", tier: .casual,
             criteria: "笑喷了、太好笑了、笑到流泪的梗"),
        Spec(emojiType: "HUSKY", glyph: "🐶", defaultLabel: "狗头", tier: .casual,
             criteria: "狗头保命、调侃反讽、懂的都懂、开玩笑"),
        Spec(emojiType: "CHUCKLE", glyph: "🤭", defaultLabel: "偷笑", tier: .casual,
             criteria: "偷笑、吃瓜看戏、暗爽俏皮"),
        Spec(emojiType: "SWEAT", glyph: "😅", defaultLabel: "流汗", tier: .casual,
             criteria: "擦汗、略尴尬、苦笑、差点翻车"),
        Spec(emojiType: "SPEECHLESS", glyph: "😑", defaultLabel: "无语", tier: .casual,
             criteria: "无语、槽多无口、离谱到沉默"),
        Spec(emojiType: "SOB", glyph: "😭", defaultLabel: "大哭", tier: .casual,
             criteria: "破防大哭、太惨了、夸张吐槽崩溃"),
        Spec(emojiType: "WRONGED", glyph: "🥺", defaultLabel: "委屈", tier: .casual,
             criteria: "委屈巴巴、求安慰、可怜打工人"),
        Spec(emojiType: "HUG", glyph: "🤗", defaultLabel: "抱抱", tier: .casual,
             criteria: "抱抱安慰、心疼对方、温暖鼓励"),
        Spec(emojiType: "FINGERHEART", glyph: "🫰", defaultLabel: "比心", tier: .casual,
             criteria: "熟人比心、爱你、超贴心"),
        Spec(emojiType: "SHOCKED", glyph: "😱", defaultLabel: "震惊", tier: .casual,
             criteria: "震惊离谱、吓一跳、吃到大瓜"),
        Spec(emojiType: "DIZZY", glyph: "😵", defaultLabel: "晕", tier: .casual,
             criteria: "晕头转向、信息量太大、被绕晕了"),
        Spec(emojiType: "TOASTED", glyph: "🫠", defaultLabel: "裂开", tier: .casual,
             criteria: "焦了、裂开了、心态小崩、摆烂吐槽"),
        Spec(emojiType: "Shrug", glyph: "🤷", defaultLabel: "摊手", tier: .casual,
             criteria: "摊手无奈、我也没办法、随缘吧"),
        Spec(emojiType: "ClownFace", glyph: "🤡", defaultLabel: "小丑", tier: .casual,
             criteria: "自嘲小丑竟是我自己、反转打脸调侃"),

        // MARK: - Tier 2: Full Official Feishu Extended Catalog (140 codes)
        // Safe extended emojis (`allowAutoFollowAlong: true`) can dynamically join candidates when colleagues react with them.
        Spec(emojiType: "BLUSH", glyph: "☺️", defaultLabel: "害羞", criteria: "害羞不好意思、腼腆微笑"),
        Spec(emojiType: "SMIRK", glyph: "😏", defaultLabel: "奸笑", criteria: "坏笑、得意、略带调侃"),
        Spec(emojiType: "LOVE", glyph: "😍", defaultLabel: "爱心眼", criteria: "超喜欢、心动、眼冒爱心"),
        Spec(emojiType: "WINK", glyph: "😉", defaultLabel: "眨眼", criteria: "眨眼示意、心照不宣、俏皮"),
        Spec(emojiType: "PROUD", glyph: "😌", defaultLabel: "得意", criteria: "骄傲得意、自信满满"),
        Spec(emojiType: "WITTY", glyph: "😜", defaultLabel: "机智", criteria: "机智、灵机一动、俏皮"),
        Spec(emojiType: "SMART", glyph: "😎", defaultLabel: "聪明", criteria: "机智酷炫、太聪明了"),
        Spec(emojiType: "SCOWL", glyph: "😠", defaultLabel: "皱眉", criteria: "不满皱眉", allowAutoFollowAlong: false),
        Spec(emojiType: "CRY", glyph: "😢", defaultLabel: "流泪", criteria: "难过流泪、感动落泪"),
        Spec(emojiType: "ERROR", glyph: "❌", defaultLabel: "报错", criteria: "错误、报错异常", allowAutoFollowAlong: false),
        Spec(emojiType: "NOSEPICK", glyph: "🥱", defaultLabel: "抠鼻", criteria: "抠鼻敷衍", allowAutoFollowAlong: false),
        Spec(emojiType: "HAUGHTY", glyph: "😤", defaultLabel: "傲娇", criteria: "哼、傲娇小得意"),
        Spec(emojiType: "SLAP", glyph: "💥", defaultLabel: "打脸", criteria: "打脸", allowAutoFollowAlong: false),
        Spec(emojiType: "SPITBLOOD", glyph: "🩸", defaultLabel: "吐血", criteria: "累吐血", allowAutoFollowAlong: false),
        Spec(emojiType: "GLANCE", glyph: "👀", defaultLabel: "偷瞄", criteria: "暗中观察、看一眼、吃瓜围观"),
        Spec(emojiType: "DULL", glyph: "😐", defaultLabel: "呆住", criteria: "呆滞发懵、面无表情"),
        Spec(emojiType: "INNOCENTSMILE", glyph: "😇", defaultLabel: "憨笑", criteria: "乖巧憨笑、无辜微笑"),
        Spec(emojiType: "JOYFUL", glyph: "😁", defaultLabel: "呲牙", criteria: "开心呲牙笑、乐呵"),
        Spec(emojiType: "TRICK", glyph: "👻", defaultLabel: "调皮", criteria: "调皮捣蛋、开个小玩笑"),
        Spec(emojiType: "YEAH", glyph: "✌️", defaultLabel: "耶", criteria: "比耶、开心顺利、搞定"),
        Spec(emojiType: "ENOUGH", glyph: "🙅", defaultLabel: "够了", criteria: "别闹了、真够了", allowAutoFollowAlong: false),
        Spec(emojiType: "TEARS", glyph: "🥲", defaultLabel: "笑哭了", criteria: "含泪微笑、哭笑不得"),
        Spec(emojiType: "EMBARRASSED", glyph: "😳", defaultLabel: "尴尬", criteria: "尴尬脸红、不好意思"),
        Spec(emojiType: "KISS", glyph: "😘", defaultLabel: "飞吻", criteria: "飞吻感谢、亲亲", allowAutoFollowAlong: false),
        Spec(emojiType: "SMOOCH", glyph: "😗", defaultLabel: "亲亲", criteria: "亲亲", allowAutoFollowAlong: false),
        Spec(emojiType: "DROOL", glyph: "🤤", defaultLabel: "流口水", criteria: "馋了、看着真香"),
        Spec(emojiType: "OBSESSED", glyph: "🤩", defaultLabel: "星星眼", criteria: "崇拜星星眼、太帅了"),
        Spec(emojiType: "MONEY", glyph: "🤑", defaultLabel: "发财", criteria: "财迷、暴富、预算到位"),
        Spec(emojiType: "TEASE", glyph: "😝", defaultLabel: "吐舌", criteria: "吐舌调侃、逗你玩"),
        Spec(emojiType: "SHOWOFF", glyph: "😎", defaultLabel: "酷", criteria: "炫酷、低调装一下"),
        Spec(emojiType: "COMFORT", glyph: "🫂", defaultLabel: "安慰", criteria: "摸头安慰、别难过"),
        Spec(emojiType: "CLAP", glyph: "👏", defaultLabel: "拍手", criteria: "拍手叫好、鼓掌"),
        Spec(emojiType: "PRAISE", glyph: "🤩", defaultLabel: "夸赞", criteria: "猛夸、太优秀了"),
        Spec(emojiType: "STRIVE", glyph: "😤", defaultLabel: "奋斗", criteria: "努力奋斗、冲刺拼搏"),
        Spec(emojiType: "XBLUSH", glyph: "😊", defaultLabel: "羞涩", criteria: "不好意思、红脸害羞"),
        Spec(emojiType: "SILENT", glyph: "🤐", defaultLabel: "闭嘴", criteria: "闭麦、保密不多说"),
        Spec(emojiType: "WAVE", glyph: "👋", defaultLabel: "挥手", criteria: "打招呼、再见、拜拜"),
        Spec(emojiType: "WHAT", glyph: "❓", defaultLabel: "黑人问号", criteria: "一脸问号、啥意思"),
        Spec(emojiType: "FROWN", glyph: "😟", defaultLabel: "发愁", criteria: "发愁担忧、有点难办"),
        Spec(emojiType: "SHY", glyph: "🫣", defaultLabel: "害羞捂眼", criteria: "害羞捂脸、不好意思看"),
        Spec(emojiType: "LOOKDOWN", glyph: "😒", defaultLabel: "鄙视", criteria: "鄙视白眼", allowAutoFollowAlong: false),
        Spec(emojiType: "WAIL", glyph: "😫", defaultLabel: "哀嚎", criteria: "崩溃哀嚎、太难了"),
        Spec(emojiType: "CRAZY", glyph: "🤪", defaultLabel: "抓狂", criteria: "抓狂疯了", allowAutoFollowAlong: false),
        Spec(emojiType: "WHIMPER", glyph: "😿", defaultLabel: "抽泣", criteria: "小声哭泣、好委屈"),
        Spec(emojiType: "BLUBBER", glyph: "😭", defaultLabel: "嚎啕", criteria: "嚎啕大哭、崩溃"),
        Spec(emojiType: "SHHH", glyph: "🤫", defaultLabel: "嘘", criteria: "嘘、小声点、保密"),
        Spec(emojiType: "SMUG", glyph: "😏", defaultLabel: "窃喜", criteria: "小得意、窃喜"),
        Spec(emojiType: "ANGRY", glyph: "😡", defaultLabel: "生气", criteria: "生气发火", allowAutoFollowAlong: false),
        Spec(emojiType: "HAMMER", glyph: "🔨", defaultLabel: "敲打", criteria: "敲打", allowAutoFollowAlong: false),
        Spec(emojiType: "TERROR", glyph: "😨", defaultLabel: "害怕", criteria: "害怕惊恐", allowAutoFollowAlong: false),
        Spec(emojiType: "PETRIFIED", glyph: "🗿", defaultLabel: "石化", criteria: "当场石化、僵住了"),
        Spec(emojiType: "SKULL", glyph: "💀", defaultLabel: "骷髅", criteria: "人没了", allowAutoFollowAlong: false),
        Spec(emojiType: "SLEEP", glyph: "😴", defaultLabel: "睡觉", criteria: "困了、晚安去睡了"),
        Spec(emojiType: "DROWSY", glyph: "😪", defaultLabel: "犯困", criteria: "好困、迷迷糊糊"),
        Spec(emojiType: "YAWN", glyph: "🥱", defaultLabel: "打哈欠", criteria: "打哈欠、有点困"),
        Spec(emojiType: "SICK", glyph: "🤒", defaultLabel: "生病", criteria: "生病不舒服", allowAutoFollowAlong: false),
        Spec(emojiType: "PUKE", glyph: "🤮", defaultLabel: "呕吐", criteria: "吐了", allowAutoFollowAlong: false),
        Spec(emojiType: "BETRAYED", glyph: "💔", defaultLabel: "背叛", criteria: "扎心背刺", allowAutoFollowAlong: false),
        Spec(emojiType: "HEADSET", glyph: "🎧", defaultLabel: "听歌", criteria: "戴耳机、听歌专注中"),
        Spec(emojiType: "EatingFood", glyph: "🍽️", defaultLabel: "干饭", criteria: "干饭去、吃饭时间"),
        Spec(emojiType: "MeMeMe", glyph: "🙋", defaultLabel: "我我我", criteria: "选我、我来、举手报名"),
        Spec(emojiType: "Sigh", glyph: "😮‍💨", defaultLabel: "叹气", criteria: "长叹一口气、无奈"),
        Spec(emojiType: "Typing", glyph: "⌨️", defaultLabel: "正在敲", criteria: "正在处理、敲字写文档中"),
        Spec(emojiType: "Lemon", glyph: "🍋", defaultLabel: "酸了", criteria: "我酸了、柠檬精羡慕"),
        Spec(emojiType: "VRHeadset", glyph: "🥽", defaultLabel: "VR", criteria: "沉浸体验、科技感"),
        Spec(emojiType: "YouAreTheBest", glyph: "🌟", defaultLabel: "你最棒", criteria: "夸对方最棒、太给力了"),
        Spec(emojiType: "SHAKE", glyph: "🤝", defaultLabel: "握手", criteria: "握手达成一致、合作愉快"),
        Spec(emojiType: "UPPERLEFT", glyph: "👀", defaultLabel: "暗中观察", criteria: "暗中观察、默默围观"),
        Spec(emojiType: "ThumbsDown", glyph: "👎", defaultLabel: "踩", criteria: "反对点踩", allowAutoFollowAlong: false),
        Spec(emojiType: "SLIGHT", glyph: "🙂", defaultLabel: "微微笑", criteria: "微笑、礼貌围观"),
        Spec(emojiType: "TONGUE", glyph: "😛", defaultLabel: "吐舌头", criteria: "调皮吐舌"),
        Spec(emojiType: "EYESCLOSED", glyph: "🙈", defaultLabel: "不忍直视", criteria: "捂眼不敢看、社死回避"),
        Spec(emojiType: "RoarForYou", glyph: "📣", defaultLabel: "打Call", criteria: "为你打Call、疯狂加油"),
        Spec(emojiType: "CALF", glyph: "🐮", defaultLabel: "牛", criteria: "太牛了、厉害"),
        Spec(emojiType: "BEAR", glyph: "🐻", defaultLabel: "熊熊", criteria: "可爱小熊、萌"),
        Spec(emojiType: "BULL", glyph: "🐂", defaultLabel: "牛气", criteria: "牛气冲天、强"),
        Spec(emojiType: "RAINBOWPUKE", glyph: "🌈", defaultLabel: "彩虹屁", criteria: "吹彩虹屁、太惊艳好看了"),
        Spec(emojiType: "ROSE", glyph: "🌹", defaultLabel: "玫瑰", criteria: "送玫瑰、感谢祝福"),
        Spec(emojiType: "LIPS", glyph: "💋", defaultLabel: "红唇", criteria: "么么哒", allowAutoFollowAlong: false),
        Spec(emojiType: "BEER", glyph: "🍺", defaultLabel: "干杯", criteria: "干杯庆祝、下班喝一杯"),
        Spec(emojiType: "CAKE", glyph: "🎂", defaultLabel: "蛋糕", criteria: "生日快乐、庆祝周年"),
        Spec(emojiType: "GIFT", glyph: "🎁", defaultLabel: "礼物", criteria: "送礼物、惊喜福利"),
        Spec(emojiType: "CUCUMBER", glyph: "🥒", defaultLabel: "黄瓜", criteria: "吃瓜围观"),
        Spec(emojiType: "Drumstick", glyph: "🍗", defaultLabel: "加鸡腿", criteria: "必须加鸡腿、干得漂亮"),
        Spec(emojiType: "Pepper", glyph: "🌶️", defaultLabel: "火辣", criteria: "够辣、猛"),
        Spec(emojiType: "CANDIEDHAWS", glyph: "🍡", defaultLabel: "糖葫芦", criteria: "吃零食、甜蜜小点心"),
        Spec(emojiType: "No", glyph: "🙅‍♂️", defaultLabel: "不行", criteria: "不同意、拒绝", allowAutoFollowAlong: false),
        Spec(emojiType: "OKR", glyph: "🎯", defaultLabel: "OKR", criteria: "对齐目标、达成OKR"),
        Spec(emojiType: "CheckMark", glyph: "✔️", defaultLabel: "打勾", criteria: "确认无误、勾选完成"),
        Spec(emojiType: "CrossMark", glyph: "✖️", defaultLabel: "叉号", criteria: "不通过、否决", allowAutoFollowAlong: false),
        Spec(emojiType: "MinusOne", glyph: "➖", defaultLabel: "-1", criteria: "减一、反对", allowAutoFollowAlong: false),
        Spec(emojiType: "Hundred", glyph: "💯", defaultLabel: "满分", criteria: "100分、完美满分"),
        Spec(emojiType: "Alarm", glyph: "⏰", defaultLabel: "提醒", criteria: "定时提醒、注意时间节点"),
        Spec(emojiType: "Loudspeaker", glyph: "📢", defaultLabel: "广播", criteria: "重要通知、扩散周知"),
        Spec(emojiType: "BOMB", glyph: "💣", defaultLabel: "炸弹", criteria: "爆炸了", allowAutoFollowAlong: false),
        Spec(emojiType: "Music", glyph: "🎵", defaultLabel: "音乐", criteria: "放音乐、心情不错"),
        Spec(emojiType: "XmasTree", glyph: "🎄", defaultLabel: "圣诞树", criteria: "圣诞快乐、节日祝福"),
        Spec(emojiType: "Snowman", glyph: "⛄️", defaultLabel: "雪人", criteria: "冬天雪人、节日快乐"),
        Spec(emojiType: "XmasHat", glyph: "🎅", defaultLabel: "圣诞帽", criteria: "圣诞节快乐"),
        Spec(emojiType: "FIREWORKS", glyph: "🎆", defaultLabel: "烟花", criteria: "放烟花庆祝、新年好消息"),
        Spec(emojiType: "2022", glyph: "🗓️", defaultLabel: "2022", criteria: "2022年份", allowAutoFollowAlong: false),
        Spec(emojiType: "REDPACKET", glyph: "🧧", defaultLabel: "红包", criteria: "恭喜发财、谢谢红包"),
        Spec(emojiType: "FORTUNE", glyph: "💰", defaultLabel: "发财", criteria: "招财进宝、大吉大利"),
        Spec(emojiType: "LUCK", glyph: "🍀", defaultLabel: "好运", criteria: "接好运、祝顺利"),
        Spec(emojiType: "FIRECRACKER", glyph: "🧨", defaultLabel: "鞭炮", criteria: "喜庆放鞭炮、开门红"),
        Spec(emojiType: "StickyRiceBalls", glyph: "🥣", defaultLabel: "汤圆", criteria: "元宵节快乐、团圆"),
        Spec(emojiType: "HEARTBROKEN", glyph: "💔", defaultLabel: "心碎", criteria: "心碎了、扎心难过"),
        Spec(emojiType: "POOP", glyph: "💩", defaultLabel: "便便", criteria: "便便", allowAutoFollowAlong: false),
        Spec(emojiType: "StatusFlashOfInspiration", glyph: "✨", defaultLabel: "灵感", criteria: "灵光一闪、好点子", allowAutoFollowAlong: false),
        Spec(emojiType: "18X", glyph: "🔞", defaultLabel: "18X", criteria: "18禁", allowAutoFollowAlong: false),
        Spec(emojiType: "CLEAVER", glyph: "🔪", defaultLabel: "菜刀", criteria: "菜刀", allowAutoFollowAlong: false),
        Spec(emojiType: "Soccer", glyph: "⚽️", defaultLabel: "足球", criteria: "踢球看球"),
        Spec(emojiType: "Basketball", glyph: "🏀", defaultLabel: "篮球", criteria: "打篮球看球"),
        Spec(emojiType: "GeneralDoNotDisturb", glyph: "🔕", defaultLabel: "勿扰", criteria: "勿扰状态", allowAutoFollowAlong: false),
        Spec(emojiType: "Status_PrivateMessage", glyph: "💬", defaultLabel: "私信", criteria: "私信状态", allowAutoFollowAlong: false),
        Spec(emojiType: "GeneralInMeetingBusy", glyph: "📅", defaultLabel: "开会中", criteria: "开会中状态", allowAutoFollowAlong: false),
        Spec(emojiType: "StatusReading", glyph: "📖", defaultLabel: "阅读中", criteria: "阅读状态", allowAutoFollowAlong: false),
        Spec(emojiType: "StatusInFlight", glyph: "✈️", defaultLabel: "飞行中", criteria: "飞行中状态", allowAutoFollowAlong: false),
        Spec(emojiType: "GeneralBusinessTrip", glyph: "🧳", defaultLabel: "出差中", criteria: "出差状态", allowAutoFollowAlong: false),
        Spec(emojiType: "GeneralWorkFromHome", glyph: "🏠", defaultLabel: "居家办公", criteria: "居家办公状态", allowAutoFollowAlong: false),
        Spec(emojiType: "StatusEnjoyLife", glyph: "🌴", defaultLabel: "度假中", criteria: "休假状态", allowAutoFollowAlong: false),
        Spec(emojiType: "GeneralTravellingCar", glyph: "🚗", defaultLabel: "在路上", criteria: "驾车出行状态", allowAutoFollowAlong: false),
        Spec(emojiType: "StatusBus", glyph: "🚌", defaultLabel: "通勤中", criteria: "通勤状态", allowAutoFollowAlong: false),
        Spec(emojiType: "GeneralSun", glyph: "☀️", defaultLabel: "晴天", criteria: "早安晴朗", allowAutoFollowAlong: false),
        Spec(emojiType: "GeneralMoonRest", glyph: "🌙", defaultLabel: "晚安", criteria: "休息晚安", allowAutoFollowAlong: false),
        Spec(emojiType: "MoonRabbit", glyph: "🐇", defaultLabel: "玉兔", criteria: "中秋快乐、玉兔"),
        Spec(emojiType: "Mooncake", glyph: "🥮", defaultLabel: "月饼", criteria: "中秋快乐、吃月饼"),
        Spec(emojiType: "JubilantRabbit", glyph: "🐰", defaultLabel: "福兔", criteria: "新年大吉、福兔"),
        Spec(emojiType: "TV", glyph: "📺", defaultLabel: "追剧", criteria: "看剧吃瓜"),
        Spec(emojiType: "Movie", glyph: "🎬", defaultLabel: "电影", criteria: "看电影、好戏开场"),
        Spec(emojiType: "Pumpkin", glyph: "🎃", defaultLabel: "南瓜", criteria: "万圣节快乐"),
        Spec(emojiType: "BeamingFace", glyph: "😁", defaultLabel: "眉开眼笑", criteria: "眉开眼笑、超开心"),
        Spec(emojiType: "Delighted", glyph: "🥳", defaultLabel: "欣喜", criteria: "欣喜若狂、非常高兴"),
        Spec(emojiType: "ColdSweat", glyph: "😰", defaultLabel: "冷汗", criteria: "捏一把冷汗、紧张悬了"),
        Spec(emojiType: "FullMoonFace", glyph: "🌝", defaultLabel: "微笑月亮", criteria: "蜜汁微笑、懂的都懂"),
        Spec(emojiType: "Partying", glyph: "🥳", defaultLabel: "狂欢", criteria: "派对狂欢庆祝"),
        Spec(emojiType: "GoGoGo", glyph: "🚀", defaultLabel: "冲冲冲", criteria: "冲冲冲、立刻出发推进"),
        Spec(emojiType: "ThanksFace", glyph: "🙏", defaultLabel: "谢啦", criteria: "礼貌感谢、谢啦"),
        Spec(emojiType: "SaluteFace", glyph: "🫡", defaultLabel: "敬礼", criteria: "敬礼收到、致敬"),
        Spec(emojiType: "HappyDragon", glyph: "🐲", defaultLabel: "龙年大吉", criteria: "新年大吉、吉祥如意"),
    ]

    /// Fast O(1) case-insensitive lookup table across all 182 official Feishu emoji specs.
    private static let specByLowercasedType: [String: Spec] = {
        var map: [String: Spec] = [:]
        map.reserveCapacity(officialSpecs.count)
        for spec in officialSpecs {
            map[spec.emojiType.lowercased()] = spec
        }
        return map
    }()

    /// Curated active recommendation specs (42 mutually-exclusive emojis: 28 work-safe + 14 casual/DM).
    public static let curatedSpecs: [Spec] = officialSpecs.filter { $0.tier == .work || $0.tier == .casual }

    /// Work-safe curated specs (28 emojis safe for formal work groups & threads).
    public static let workCuratedSpecs: [Spec] = officialSpecs.filter { $0.tier == .work }

    /// Backward-compatible alias pointing to the 42 curated active specs.
    public static var allSpecs: [Spec] { curatedSpecs }

    /// Schema-safe curated enum list (42 types — well below Gemini/OpenRouter responseSchema enum limits).
    public static let allowedEmojiTypes: [String] = curatedSpecs.map(\.emojiType)

    /// Complete official Feishu emoji type list (all 182 official API codes).
    public static let allOfficialEmojiTypes: [String] = officialSpecs.map(\.emojiType)

    /// Returns true for private / 1-on-1 chat types that unlock casual banter emojis.
    public static func isCasualChatType(_ chatType: String) -> Bool {
        let lower = chatType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "p2p" || lower == "single" || lower == "dm" || lower == "private"
    }

    /// Returns the curated active pool for a given chat type (28 work-safe for groups/threads, 42 full curated for P2P).
    public static func curatedSpecs(forChatType chatType: String) -> [Spec] {
        isCasualChatType(chatType) ? curatedSpecs : workCuratedSpecs
    }

    /// Normalizes any official Feishu `emoji_type` (case-insensitive + aliases); returns `nil` for unknown strings.
    public static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if let alias = canonicalAliases[lower] {
            return alias
        }
        return specByLowercasedType[lower]?.emojiType
    }

    public static func spec(for emojiType: String) -> Spec? {
        guard let canonical = normalize(emojiType) else { return nil }
        return specByLowercasedType[canonical.lowercased()]
    }

    public static func glyph(for emojiType: String) -> String {
        spec(for: emojiType)?.glyph ?? "👍"
    }

    public static func defaultLabel(for emojiType: String) -> String {
        spec(for: emojiType)?.defaultLabel ?? emojiType
    }

    public static func isAutoFollowAlongAllowed(_ emojiType: String) -> Bool {
        spec(for: emojiType)?.allowAutoFollowAlong ?? false
    }

    /// Default 42-way semantic criteria map for `gemini-decision-1`.
    public static func decisionCriteriaMap() -> [String: String] {
        var map: [String: String] = [:]
        map.reserveCapacity(curatedSpecs.count)
        for spec in curatedSpecs {
            map[spec.emojiType] = "\(spec.criteria)（\(spec.glyph)）"
        }
        return map
    }

    /// Context-aware semantic criteria map for `gemini-decision-1`:
    /// - Starts with the chat-appropriate curated pool (28 work-safe for groups/threads, 42 for P2P).
    /// - Merges safe global `preferredEmojis` (without leaking P2P-only `.casual` emojis into formal groups).
    /// - Always merges explicit `perChatPreferredEmojis` for that specific chat.
    /// - Dynamically merges up to 8 safe official emojis already reacted by colleagues on the latest message ("跟队破圈").
    public static func decisionCriteriaMap(
        chatType: String,
        preferredEmojis: [String] = [],
        perChatPreferredEmojis: [String] = [],
        colleagueEmojis: [String] = []
    ) -> [String: String] {
        let isCasual = isCasualChatType(chatType)
        let base = curatedSpecs(forChatType: chatType)
        var map: [String: String] = [:]
        map.reserveCapacity(base.count + 12)
        for spec in base {
            map[spec.emojiType] = "\(spec.criteria)（\(spec.glyph)）"
        }
        for raw in preferredEmojis {
            guard let spec = spec(for: raw), map[spec.emojiType] == nil else { continue }
            if !isCasual && spec.tier == .casual { continue }
            map[spec.emojiType] = "\(spec.criteria)（\(spec.glyph)）"
        }
        for raw in perChatPreferredEmojis {
            guard let spec = spec(for: raw), map[spec.emojiType] == nil else { continue }
            map[spec.emojiType] = "\(spec.criteria)（\(spec.glyph)）"
        }
        var dynamicAdded = 0
        for raw in colleagueEmojis {
            guard dynamicAdded < 8,
                  let spec = spec(for: raw),
                  spec.allowAutoFollowAlong,
                  map[spec.emojiType] == nil else {
                continue
            }
            map[spec.emojiType] = "\(spec.criteria)（\(spec.glyph)｜同事已点可跟队）"
            dynamicAdded += 1
        }
        return map
    }
}
