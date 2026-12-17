using System;
using System.Collections.Generic;
using System.Linq;

namespace LarkPredictWin
{
    public enum ReactionTier
    {
        Work,
        Casual,
        Extended
    }

    public sealed class ReactionSpec
    {
        public string EmojiType { get; private set; }
        public string Glyph { get; private set; }
        public string DefaultLabel { get; private set; }
        public ReactionTier Tier { get; private set; }
        public string Criteria { get; private set; }
        public bool AllowAutoFollowAlong { get; private set; }

        public ReactionSpec(
            string emojiType,
            string glyph,
            string defaultLabel,
            ReactionTier tier = ReactionTier.Extended,
            string criteria = "",
            bool allowAutoFollowAlong = true)
        {
            EmojiType = emojiType;
            Glyph = glyph;
            DefaultLabel = defaultLabel;
            Tier = tier;
            Criteria = string.IsNullOrEmpty(criteria) ? defaultLabel : criteria;
            AllowAutoFollowAlong = allowAutoFollowAlong;
        }
    }

    public sealed class ReactionSuggestion
    {
        public string EmojiType { get; set; }
        public string DisplayGlyph { get; set; }
        public string Label { get; set; }

        public ReactionSuggestion()
        {
            EmojiType = "";
            DisplayGlyph = "👍";
            Label = "";
        }

        public ReactionSuggestion(string emojiType, string label = null)
        {
            string canonical = FeishuReactionCatalog.Normalize(emojiType) ?? (emojiType ?? "");
            EmojiType = canonical;
            DisplayGlyph = FeishuReactionCatalog.Glyph(canonical);
            string cleanLabel = (label ?? "").Trim();
            if (cleanLabel.Length > 6) cleanLabel = cleanLabel.Substring(0, 6);
            Label = cleanLabel.Length > 0 ? cleanLabel : FeishuReactionCatalog.DefaultLabel(canonical);
        }
    }

    public sealed class MessageReactionSummary
    {
        public string EmojiType { get; set; }
        public int Count { get; set; }
        public bool IncludesSelf { get; set; }

        public MessageReactionSummary()
        {
            EmojiType = "";
            Count = 1;
        }
    }

    public enum TextTrackStatus
    {
        Idle,
        Loading,
        Ready,
        Failed
    }

    public enum ReactionTrackStatus
    {
        Disabled,
        Loading,
        Ready,
        Failed
    }

    /// <summary>
    /// Decoupled dual-track state allowing text reply pills and emoji reaction droplets
    /// to resolve, render, and fail independently without blocking or cancelling each other.
    /// </summary>
    public sealed class DualTrackOverlayState
    {
        public TextTrackStatus TextStatus { get; set; }
        public List<ReplySuggestion> Suggestions { get; set; }
        public bool UsedVisual { get; set; }
        public bool IsMock { get; set; }

        public ReactionTrackStatus ReactionStatus { get; set; }
        public List<ReactionSuggestion> Reactions { get; set; }

        public DualTrackOverlayState()
        {
            TextStatus = TextTrackStatus.Idle;
            Suggestions = new List<ReplySuggestion>();
            ReactionStatus = ReactionTrackStatus.Disabled;
            Reactions = new List<ReactionSuggestion>();
        }

        public bool HasText { get { return TextStatus == TextTrackStatus.Ready && Suggestions != null && Suggestions.Count > 0; } }
        public bool HasReactions { get { return ReactionStatus == ReactionTrackStatus.Ready && Reactions != null && Reactions.Count > 0; } }
        public bool IsTextLoading { get { return TextStatus == TextTrackStatus.Loading; } }
        public bool IsReactionLoading { get { return ReactionStatus == ReactionTrackStatus.Loading; } }

        public bool ShouldBeVisible
        {
            get { return HasText || HasReactions || IsTextLoading || IsReactionLoading; }
        }
    }

    /// <summary>
    /// Three-tier Feishu IM reaction emoji_type catalog synchronized 1:1 with macOS LarkPredict:
    /// - 182 official Feishu Open Platform reaction codes (recognition, follow-along, API sending).
    /// - 42 curated active pool: 28 work-safe (all groups/threads/DMs) + 14 casual/banter (P2P DMs).
    /// - Safe colleague-reacted extended emojis dynamically join candidates for 1-click follow-along.
    /// </summary>
    public static class FeishuReactionCatalog
    {
        private static readonly Dictionary<string, string> CanonicalAliases =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                { "saluteface", "SALUTE" }
            };

        public static readonly ReactionSpec[] OfficialSpecs = new ReactionSpec[]
        {
            // Tier 1A: Curated Work-Safe Core (28)
            new ReactionSpec("OK", "👌", "收到", ReactionTier.Work, "收到、明白、好的、按你说的办"),
            new ReactionSpec("THUMBSUP", "👍", "点赞", ReactionTier.Work, "点赞、认可、辛苦了、赞同方案或结论"),
            new ReactionSpec("DONE", "✅", "已搞定", ReactionTier.Work, "已搞定、已完成、确认解决或闭环"),
            new ReactionSpec("Get", "💡", "Get", ReactionTier.Work, "Get到了、明白这个关键信息或要点"),
            new ReactionSpec("JIAYI", "➕", "+1", ReactionTier.Work, "+1、附议、我也一样、同感支持"),
            new ReactionSpec("THANKS", "🙏", "感谢", ReactionTier.Work, "感谢对方帮忙、支持或提供信息"),
            new ReactionSpec("OnIt", "🏃", "跟进中", ReactionTier.Work, "我这就去办、正在处理、马上跟进"),
            new ReactionSpec("APPLAUSE", "👏", "鼓掌", ReactionTier.Work, "鼓掌、干得漂亮、赞赏成果或推进顺利"),
            new ReactionSpec("HEART", "❤️", "暖心", ReactionTier.Work, "暖心感谢、感动、非常喜欢或贴心"),
            new ReactionSpec("LGTM", "🚀", "LGTM", ReactionTier.Work, "看起来没问题、评审通过、可以发版推进"),
            new ReactionSpec("OneSecond", "⏳", "稍等", ReactionTier.Work, "稍等一下、我看一眼马上回"),
            new ReactionSpec("SALUTE", "🫡", "致敬", ReactionTier.Work, "致敬、辛苦扛事、带病坚持或打工人敬礼"),
            new ReactionSpec("Yes", "🙆", "同意", ReactionTier.Work, "同意、可以、没问题、确认拍板"),
            new ReactionSpec("SMILE", "😊", "微笑", ReactionTier.Work, "礼貌微笑、温和友好回应"),
            new ReactionSpec("LAUGH", "😄", "开心", ReactionTier.Work, "开心大笑、轻松愉快、好笑好玩"),
            new ReactionSpec("PARTY", "🎉", "庆祝", ReactionTier.Work, "庆祝好消息、发版成功或里程碑达成"),
            new ReactionSpec("MUSCLE", "💪", "加油", ReactionTier.Work, "加油打气、冲、一起拿下"),
            new ReactionSpec("FISTBUMP", "🤜", "碰拳", ReactionTier.Work, "碰拳默契、配合漂亮、击拳致意"),
            new ReactionSpec("HIGHFIVE", "🙌", "击掌", ReactionTier.Work, "击掌庆祝、太棒了、一起赢"),
            new ReactionSpec("THINKING", "🤔", "思考", ReactionTier.Work, "正在思考、有点意思、需要评估琢磨一下"),
            new ReactionSpec("WOW", "😮", "哇", ReactionTier.Work, "惊讶惊叹、没想到、挺厉害的"),
            new ReactionSpec("FACEPALM", "🤦", "捂脸", ReactionTier.Work, "捂脸无奈、踩坑哭笑不得、尴尬好笑"),
            new ReactionSpec("Fire", "🔥", "火", ReactionTier.Work, "太火了、很燃、爆款或高热度好进展"),
            new ReactionSpec("AWESOMEN", "🤙", "666", ReactionTier.Work, "666、牛、操作太强了、佩服"),
            new ReactionSpec("Trophy", "🏆", "奖杯", ReactionTier.Work, "满分战绩、拿奖级别的漂亮成果"),
            new ReactionSpec("Pin", "📌", "记下了", ReactionTier.Work, "记下来了、标记重点、待后续跟进"),
            new ReactionSpec("Coffee", "☕️", "咖啡", ReactionTier.Work, "提神续命、加班辛苦、来杯咖啡歇会儿"),
            new ReactionSpec("BubbleTea", "🧋", "奶茶", ReactionTier.Work, "请喝奶茶、下午茶摸鱼、小确幸犒劳"),

            // Tier 1B: Curated Casual & Banter Pool (14)
            new ReactionSpec("LOL", "😂", "笑哭", ReactionTier.Casual, "笑喷了、太好笑了、笑到流泪的梗"),
            new ReactionSpec("HUSKY", "🐶", "狗头", ReactionTier.Casual, "狗头保命、调侃反讽、懂的都懂、开玩笑"),
            new ReactionSpec("CHUCKLE", "🤭", "偷笑", ReactionTier.Casual, "偷笑、吃瓜看戏、暗爽俏皮"),
            new ReactionSpec("SWEAT", "😅", "流汗", ReactionTier.Casual, "擦汗、略尴尬、苦笑、差点翻车"),
            new ReactionSpec("SPEECHLESS", "😑", "无语", ReactionTier.Casual, "无语、槽多无口、离谱到沉默"),
            new ReactionSpec("SOB", "😭", "大哭", ReactionTier.Casual, "破防大哭、太惨了、夸张吐槽崩溃"),
            new ReactionSpec("WRONGED", "🥺", "委屈", ReactionTier.Casual, "委屈巴巴、求安慰、可怜打工人"),
            new ReactionSpec("HUG", "🤗", "抱抱", ReactionTier.Casual, "抱抱安慰、心疼对方、温暖鼓励"),
            new ReactionSpec("FINGERHEART", "🫰", "比心", ReactionTier.Casual, "熟人比心、爱你、超贴心"),
            new ReactionSpec("SHOCKED", "😱", "震惊", ReactionTier.Casual, "震惊离谱、吓一跳、吃到大瓜"),
            new ReactionSpec("DIZZY", "😵", "晕", ReactionTier.Casual, "晕头转向、信息量太大、被绕晕了"),
            new ReactionSpec("TOASTED", "🫠", "裂开", ReactionTier.Casual, "焦了、裂开了、心态小崩、摆烂吐槽"),
            new ReactionSpec("Shrug", "🤷", "摊手", ReactionTier.Casual, "摊手无奈、我也没办法、随缘吧"),
            new ReactionSpec("ClownFace", "🤡", "小丑", ReactionTier.Casual, "自嘲小丑竟是我自己、反转打脸调侃"),

            // Tier 2: Full Official Feishu Extended Catalog (140)
            new ReactionSpec("BLUSH", "☺️", "害羞", ReactionTier.Extended, "害羞不好意思、腼腆微笑"),
            new ReactionSpec("SMIRK", "😏", "奸笑", ReactionTier.Extended, "坏笑、得意、略带调侃"),
            new ReactionSpec("LOVE", "😍", "爱心眼", ReactionTier.Extended, "超喜欢、心动、眼冒爱心"),
            new ReactionSpec("WINK", "😉", "眨眼", ReactionTier.Extended, "眨眼示意、心照不宣、俏皮"),
            new ReactionSpec("PROUD", "😌", "得意", ReactionTier.Extended, "骄傲得意、自信满满"),
            new ReactionSpec("WITTY", "😜", "机智", ReactionTier.Extended, "机智、灵机一动、俏皮"),
            new ReactionSpec("SMART", "😎", "聪明", ReactionTier.Extended, "机智酷炫、太聪明了"),
            new ReactionSpec("SCOWL", "😠", "皱眉", ReactionTier.Extended, "不满皱眉", false),
            new ReactionSpec("CRY", "😢", "流泪", ReactionTier.Extended, "难过流泪、感动落泪"),
            new ReactionSpec("ERROR", "❌", "报错", ReactionTier.Extended, "错误、报错异常", false),
            new ReactionSpec("NOSEPICK", "🥱", "抠鼻", ReactionTier.Extended, "抠鼻敷衍", false),
            new ReactionSpec("HAUGHTY", "😤", "傲娇", ReactionTier.Extended, "哼、傲娇小得意"),
            new ReactionSpec("SLAP", "💥", "打脸", ReactionTier.Extended, "打脸", false),
            new ReactionSpec("SPITBLOOD", "🩸", "吐血", ReactionTier.Extended, "累吐血", false),
            new ReactionSpec("GLANCE", "👀", "偷瞄", ReactionTier.Extended, "暗中观察、看一眼、吃瓜围观"),
            new ReactionSpec("DULL", "😐", "呆住", ReactionTier.Extended, "呆滞发懵、面无表情"),
            new ReactionSpec("INNOCENTSMILE", "😇", "憨笑", ReactionTier.Extended, "乖巧憨笑、无辜微笑"),
            new ReactionSpec("JOYFUL", "😁", "呲牙", ReactionTier.Extended, "开心呲牙笑、乐呵"),
            new ReactionSpec("TRICK", "👻", "调皮", ReactionTier.Extended, "调皮捣蛋、开个小玩笑"),
            new ReactionSpec("YEAH", "✌️", "耶", ReactionTier.Extended, "比耶、开心顺利、搞定"),
            new ReactionSpec("ENOUGH", "🙅", "够了", ReactionTier.Extended, "别闹了、真够了", false),
            new ReactionSpec("TEARS", "🥲", "笑哭了", ReactionTier.Extended, "含泪微笑、哭笑不得"),
            new ReactionSpec("EMBARRASSED", "😳", "尴尬", ReactionTier.Extended, "尴尬脸红、不好意思"),
            new ReactionSpec("KISS", "😘", "飞吻", ReactionTier.Extended, "飞吻感谢、亲亲", false),
            new ReactionSpec("SMOOCH", "😗", "亲亲", ReactionTier.Extended, "亲亲", false),
            new ReactionSpec("DROOL", "🤤", "流口水", ReactionTier.Extended, "馋了、看着真香"),
            new ReactionSpec("OBSESSED", "🤩", "星星眼", ReactionTier.Extended, "崇拜星星眼、太帅了"),
            new ReactionSpec("MONEY", "🤑", "发财", ReactionTier.Extended, "财迷、暴富、预算到位"),
            new ReactionSpec("TEASE", "😝", "吐舌", ReactionTier.Extended, "吐舌调侃、逗你玩"),
            new ReactionSpec("SHOWOFF", "😎", "酷", ReactionTier.Extended, "炫酷、低调装一下"),
            new ReactionSpec("COMFORT", "🫂", "安慰", ReactionTier.Extended, "摸头安慰、别难过"),
            new ReactionSpec("CLAP", "👏", "拍手", ReactionTier.Extended, "拍手叫好、鼓掌"),
            new ReactionSpec("PRAISE", "🤩", "夸赞", ReactionTier.Extended, "猛夸、太优秀了"),
            new ReactionSpec("STRIVE", "😤", "奋斗", ReactionTier.Extended, "努力奋斗、冲刺拼搏"),
            new ReactionSpec("XBLUSH", "😊", "羞涩", ReactionTier.Extended, "不好意思、红脸害羞"),
            new ReactionSpec("SILENT", "🤐", "闭嘴", ReactionTier.Extended, "闭麦、保密不多说"),
            new ReactionSpec("WAVE", "👋", "挥手", ReactionTier.Extended, "打招呼、再见、拜拜"),
            new ReactionSpec("WHAT", "❓", "黑人问号", ReactionTier.Extended, "一脸问号、啥意思"),
            new ReactionSpec("FROWN", "😟", "发愁", ReactionTier.Extended, "发愁担忧、有点难办"),
            new ReactionSpec("SHY", "🫣", "害羞捂眼", ReactionTier.Extended, "害羞捂脸、不好意思看"),
            new ReactionSpec("LOOKDOWN", "😒", "鄙视", ReactionTier.Extended, "鄙视白眼", false),
            new ReactionSpec("WAIL", "😫", "哀嚎", ReactionTier.Extended, "崩溃哀嚎、太难了"),
            new ReactionSpec("CRAZY", "🤪", "抓狂", ReactionTier.Extended, "抓狂疯了", false),
            new ReactionSpec("WHIMPER", "😿", "抽泣", ReactionTier.Extended, "小声哭泣、好委屈"),
            new ReactionSpec("BLUBBER", "😭", "嚎啕", ReactionTier.Extended, "嚎啕大哭、崩溃"),
            new ReactionSpec("SHHH", "🤫", "嘘", ReactionTier.Extended, "嘘、小声点、保密"),
            new ReactionSpec("SMUG", "😏", "窃喜", ReactionTier.Extended, "小得意、窃喜"),
            new ReactionSpec("ANGRY", "😡", "生气", ReactionTier.Extended, "生气发火", false),
            new ReactionSpec("HAMMER", "🔨", "敲打", ReactionTier.Extended, "敲打", false),
            new ReactionSpec("TERROR", "😨", "害怕", ReactionTier.Extended, "害怕惊恐", false),
            new ReactionSpec("PETRIFIED", "🗿", "石化", ReactionTier.Extended, "当场石化、僵住了"),
            new ReactionSpec("SKULL", "💀", "骷髅", ReactionTier.Extended, "人没了", false),
            new ReactionSpec("SLEEP", "😴", "睡觉", ReactionTier.Extended, "困了、晚安去睡了"),
            new ReactionSpec("DROWSY", "😪", "犯困", ReactionTier.Extended, "好困、迷迷糊糊"),
            new ReactionSpec("YAWN", "🥱", "打哈欠", ReactionTier.Extended, "打哈欠、有点困"),
            new ReactionSpec("SICK", "🤒", "生病", ReactionTier.Extended, "生病不舒服", false),
            new ReactionSpec("PUKE", "🤮", "呕吐", ReactionTier.Extended, "吐了", false),
            new ReactionSpec("BETRAYED", "💔", "背叛", ReactionTier.Extended, "扎心背刺", false),
            new ReactionSpec("HEADSET", "🎧", "听歌", ReactionTier.Extended, "戴耳机、听歌专注中"),
            new ReactionSpec("EatingFood", "🍽️", "干饭", ReactionTier.Extended, "干饭去、吃饭时间"),
            new ReactionSpec("MeMeMe", "🙋", "我我我", ReactionTier.Extended, "选我、我来、举手报名"),
            new ReactionSpec("Sigh", "😮‍💨", "叹气", ReactionTier.Extended, "长叹一口气、无奈"),
            new ReactionSpec("Typing", "⌨️", "正在敲", ReactionTier.Extended, "正在处理、敲字写文档中"),
            new ReactionSpec("Lemon", "🍋", "酸了", ReactionTier.Extended, "我酸了、柠檬精羡慕"),
            new ReactionSpec("VRHeadset", "🥽", "VR", ReactionTier.Extended, "沉浸体验、科技感"),
            new ReactionSpec("YouAreTheBest", "🌟", "你最棒", ReactionTier.Extended, "夸对方最棒、太给力了"),
            new ReactionSpec("SHAKE", "🤝", "握手", ReactionTier.Extended, "握手达成一致、合作愉快"),
            new ReactionSpec("UPPERLEFT", "👀", "暗中观察", ReactionTier.Extended, "暗中观察、默默围观"),
            new ReactionSpec("ThumbsDown", "👎", "踩", ReactionTier.Extended, "反对点踩", false),
            new ReactionSpec("SLIGHT", "🙂", "微微笑", ReactionTier.Extended, "微笑、礼貌围观"),
            new ReactionSpec("TONGUE", "😛", "吐舌头", ReactionTier.Extended, "调皮吐舌"),
            new ReactionSpec("EYESCLOSED", "🙈", "不忍直视", ReactionTier.Extended, "捂眼不敢看、社死回避"),
            new ReactionSpec("RoarForYou", "📣", "打Call", ReactionTier.Extended, "为你打Call、疯狂加油"),
            new ReactionSpec("CALF", "🐮", "牛", ReactionTier.Extended, "太牛了、厉害"),
            new ReactionSpec("BEAR", "🐻", "熊熊", ReactionTier.Extended, "可爱小熊、萌"),
            new ReactionSpec("BULL", "🐂", "牛气", ReactionTier.Extended, "牛气冲天、强"),
            new ReactionSpec("RAINBOWPUKE", "🌈", "彩虹屁", ReactionTier.Extended, "吹彩虹屁、太惊艳好看了"),
            new ReactionSpec("ROSE", "🌹", "玫瑰", ReactionTier.Extended, "送玫瑰、感谢祝福"),
            new ReactionSpec("LIPS", "💋", "红唇", ReactionTier.Extended, "么么哒", false),
            new ReactionSpec("BEER", "🍺", "干杯", ReactionTier.Extended, "干杯庆祝、下班喝一杯"),
            new ReactionSpec("CAKE", "🎂", "蛋糕", ReactionTier.Extended, "生日快乐、庆祝周年"),
            new ReactionSpec("GIFT", "🎁", "礼物", ReactionTier.Extended, "送礼物、惊喜福利"),
            new ReactionSpec("CUCUMBER", "🥒", "黄瓜", ReactionTier.Extended, "吃瓜围观"),
            new ReactionSpec("Drumstick", "🍗", "加鸡腿", ReactionTier.Extended, "必须加鸡腿、干得漂亮"),
            new ReactionSpec("Pepper", "🌶️", "火辣", ReactionTier.Extended, "够辣、猛"),
            new ReactionSpec("CANDIEDHAWS", "🍡", "糖葫芦", ReactionTier.Extended, "吃零食、甜蜜小点心"),
            new ReactionSpec("No", "🙅‍♂️", "不行", ReactionTier.Extended, "不同意、拒绝", false),
            new ReactionSpec("OKR", "🎯", "OKR", ReactionTier.Extended, "对齐目标、达成OKR"),
            new ReactionSpec("CheckMark", "✔️", "打勾", ReactionTier.Extended, "确认无误、勾选完成"),
            new ReactionSpec("CrossMark", "✖️", "叉号", ReactionTier.Extended, "不通过、否决", false),
            new ReactionSpec("MinusOne", "➖", "-1", ReactionTier.Extended, "减一、反对", false),
            new ReactionSpec("Hundred", "💯", "满分", ReactionTier.Extended, "100分、完美满分"),
            new ReactionSpec("Alarm", "⏰", "提醒", ReactionTier.Extended, "定时提醒、注意时间节点"),
            new ReactionSpec("Loudspeaker", "📢", "广播", ReactionTier.Extended, "重要通知、扩散周知"),
            new ReactionSpec("BOMB", "💣", "炸弹", ReactionTier.Extended, "爆炸了", false),
            new ReactionSpec("Music", "🎵", "音乐", ReactionTier.Extended, "放音乐、心情不错"),
            new ReactionSpec("XmasTree", "🎄", "圣诞树", ReactionTier.Extended, "圣诞快乐、节日祝福"),
            new ReactionSpec("Snowman", "⛄️", "雪人", ReactionTier.Extended, "冬天雪人、节日快乐"),
            new ReactionSpec("XmasHat", "🎅", "圣诞帽", ReactionTier.Extended, "圣诞节快乐"),
            new ReactionSpec("FIREWORKS", "🎆", "烟花", ReactionTier.Extended, "放烟花庆祝、新年好消息"),
            new ReactionSpec("2022", "🗓️", "2022", ReactionTier.Extended, "2022年份", false),
            new ReactionSpec("REDPACKET", "🧧", "红包", ReactionTier.Extended, "恭喜发财、谢谢红包"),
            new ReactionSpec("FORTUNE", "💰", "发财", ReactionTier.Extended, "招财进宝、大吉大利"),
            new ReactionSpec("LUCK", "🍀", "好运", ReactionTier.Extended, "接好运、祝顺利"),
            new ReactionSpec("FIRECRACKER", "🧨", "鞭炮", ReactionTier.Extended, "喜庆放鞭炮、开门红"),
            new ReactionSpec("StickyRiceBalls", "🥣", "汤圆", ReactionTier.Extended, "元宵节快乐、团圆"),
            new ReactionSpec("HEARTBROKEN", "💔", "心碎", ReactionTier.Extended, "心碎了、扎心难过"),
            new ReactionSpec("POOP", "💩", "便便", ReactionTier.Extended, "便便", false),
            new ReactionSpec("StatusFlashOfInspiration", "✨", "灵感", ReactionTier.Extended, "灵光一闪、好点子", false),
            new ReactionSpec("18X", "🔞", "18X", ReactionTier.Extended, "18禁", false),
            new ReactionSpec("CLEAVER", "🔪", "菜刀", ReactionTier.Extended, "菜刀", false),
            new ReactionSpec("Soccer", "⚽️", "足球", ReactionTier.Extended, "踢球看球"),
            new ReactionSpec("Basketball", "🏀", "篮球", ReactionTier.Extended, "打篮球看球"),
            new ReactionSpec("GeneralDoNotDisturb", "🔕", "勿扰", ReactionTier.Extended, "勿扰状态", false),
            new ReactionSpec("Status_PrivateMessage", "💬", "私信", ReactionTier.Extended, "私信状态", false),
            new ReactionSpec("GeneralInMeetingBusy", "📅", "开会中", ReactionTier.Extended, "开会中状态", false),
            new ReactionSpec("StatusReading", "📖", "阅读中", ReactionTier.Extended, "阅读状态", false),
            new ReactionSpec("StatusInFlight", "✈️", "飞行中", ReactionTier.Extended, "飞行中状态", false),
            new ReactionSpec("GeneralBusinessTrip", "🧳", "出差中", ReactionTier.Extended, "出差状态", false),
            new ReactionSpec("GeneralWorkFromHome", "🏠", "居家办公", ReactionTier.Extended, "居家办公状态", false),
            new ReactionSpec("StatusEnjoyLife", "🌴", "度假中", ReactionTier.Extended, "休假状态", false),
            new ReactionSpec("GeneralTravellingCar", "🚗", "在路上", ReactionTier.Extended, "驾车出行状态", false),
            new ReactionSpec("StatusBus", "🚌", "通勤中", ReactionTier.Extended, "通勤状态", false),
            new ReactionSpec("GeneralSun", "☀️", "晴天", ReactionTier.Extended, "早安晴朗", false),
            new ReactionSpec("GeneralMoonRest", "🌙", "晚安", ReactionTier.Extended, "休息晚安", false),
            new ReactionSpec("MoonRabbit", "🐇", "玉兔", ReactionTier.Extended, "中秋快乐、玉兔"),
            new ReactionSpec("Mooncake", "🥮", "月饼", ReactionTier.Extended, "中秋快乐、吃月饼"),
            new ReactionSpec("JubilantRabbit", "🐰", "福兔", ReactionTier.Extended, "新年大吉、福兔"),
            new ReactionSpec("TV", "📺", "追剧", ReactionTier.Extended, "看剧吃瓜"),
            new ReactionSpec("Movie", "🎬", "电影", ReactionTier.Extended, "看电影、好戏开场"),
            new ReactionSpec("Pumpkin", "🎃", "南瓜", ReactionTier.Extended, "万圣节快乐"),
            new ReactionSpec("BeamingFace", "😁", "眉开眼笑", ReactionTier.Extended, "眉开眼笑、超开心"),
            new ReactionSpec("Delighted", "🥳", "欣喜", ReactionTier.Extended, "欣喜若狂、非常高兴"),
            new ReactionSpec("ColdSweat", "😰", "冷汗", ReactionTier.Extended, "捏一把冷汗、紧张悬了"),
            new ReactionSpec("FullMoonFace", "🌝", "微笑月亮", ReactionTier.Extended, "蜜汁微笑、懂的都懂"),
            new ReactionSpec("Partying", "🥳", "狂欢", ReactionTier.Extended, "派对狂欢庆祝"),
            new ReactionSpec("GoGoGo", "🚀", "冲冲冲", ReactionTier.Extended, "冲冲冲、立刻出发推进"),
            new ReactionSpec("ThanksFace", "🙏", "谢啦", ReactionTier.Extended, "礼貌感谢、谢啦"),
            new ReactionSpec("SaluteFace", "🫡", "敬礼", ReactionTier.Extended, "敬礼收到、致敬"),
            new ReactionSpec("HappyDragon", "🐲", "龙年大吉", ReactionTier.Extended, "新年大吉、吉祥如意")
        };

        private static readonly Dictionary<string, ReactionSpec> ByLower = BuildIndex();
        public static readonly ReactionSpec[] CuratedSpecs = OfficialSpecs.Where(s => s.Tier == ReactionTier.Work || s.Tier == ReactionTier.Casual).ToArray();
        public static readonly ReactionSpec[] WorkCuratedSpecs = OfficialSpecs.Where(s => s.Tier == ReactionTier.Work).ToArray();
        public static readonly string[] AllowedEmojiTypes = CuratedSpecs.Select(s => s.EmojiType).ToArray();

        private static Dictionary<string, ReactionSpec> BuildIndex()
        {
            var map = new Dictionary<string, ReactionSpec>(StringComparer.OrdinalIgnoreCase);
            foreach (var s in OfficialSpecs)
            {
                if (!map.ContainsKey(s.EmojiType)) map[s.EmojiType] = s;
            }
            return map;
        }

        public static bool IsCasualChatType(string chatType)
        {
            string lower = (chatType ?? "").Trim().ToLowerInvariant();
            return lower == "p2p" || lower == "single" || lower == "dm" || lower == "private";
        }

        public static ReactionSpec[] CuratedSpecsForChatType(string chatType)
        {
            return IsCasualChatType(chatType) ? CuratedSpecs : WorkCuratedSpecs;
        }

        public static string Normalize(string raw)
        {
            string trimmed = (raw ?? "").Trim();
            if (trimmed.Length == 0) return null;
            string alias;
            if (CanonicalAliases.TryGetValue(trimmed, out alias)) return alias;
            ReactionSpec spec;
            if (ByLower.TryGetValue(trimmed, out spec)) return spec.EmojiType;
            return null;
        }

        public static ReactionSpec SpecFor(string emojiType)
        {
            string canonical = Normalize(emojiType);
            if (canonical == null) return null;
            ReactionSpec spec;
            return ByLower.TryGetValue(canonical, out spec) ? spec : null;
        }

        public static string Glyph(string emojiType)
        {
            var spec = SpecFor(emojiType);
            return spec != null ? spec.Glyph : "👍";
        }

        public static string DefaultLabel(string emojiType)
        {
            var spec = SpecFor(emojiType);
            return spec != null ? spec.DefaultLabel : (emojiType ?? "");
        }

        public static bool IsAutoFollowAlongAllowed(string emojiType)
        {
            var spec = SpecFor(emojiType);
            return spec != null && spec.AllowAutoFollowAlong;
        }

        public static List<ReactionSpec> BuildCandidatePool(
            string chatType,
            List<string> preferredEmojis,
            List<string> perChatPreferredEmojis,
            List<string> colleagueEmojis)
        {
            bool isCasual = IsCasualChatType(chatType);
            var result = new List<ReactionSpec>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (var spec in CuratedSpecsForChatType(chatType))
            {
                if (seen.Add(spec.EmojiType)) result.Add(spec);
            }
            if (preferredEmojis != null)
            {
                foreach (var raw in preferredEmojis)
                {
                    var spec = SpecFor(raw);
                    if (spec == null || seen.Contains(spec.EmojiType)) continue;
                    if (!isCasual && spec.Tier == ReactionTier.Casual) continue;
                    if (seen.Add(spec.EmojiType)) result.Add(spec);
                }
            }
            if (perChatPreferredEmojis != null)
            {
                foreach (var raw in perChatPreferredEmojis)
                {
                    var spec = SpecFor(raw);
                    if (spec == null || seen.Contains(spec.EmojiType)) continue;
                    if (seen.Add(spec.EmojiType)) result.Add(spec);
                }
            }
            int added = 0;
            if (colleagueEmojis != null)
            {
                foreach (var raw in colleagueEmojis)
                {
                    if (added >= 8) break;
                    var spec = SpecFor(raw);
                    if (spec == null || !spec.AllowAutoFollowAlong || seen.Contains(spec.EmojiType)) continue;
                    if (seen.Add(spec.EmojiType))
                    {
                        result.Add(spec);
                        added++;
                    }
                }
            }
            return result;
        }

        /// <summary>
        /// Filters and pads candidate reactions matching Mac's `PredictionCoordinator.finalizeReactions`:
        /// - Deduplicates and skips emojis already reacted by self.
        /// - Respects chat-type safety (blocks casual emojis in work groups unless explicitly per-chat preferred or colleague follow-along).
        /// - When `alwaysShow` is true, pads up to `maxReactions` using preferred + curated defaults.
        /// </summary>
        public static List<ReactionSuggestion> FinalizeReactions(
            List<ReactionSuggestion> raw,
            string chatType,
            List<MessageReactionSummary> lastMessageReactions,
            EffectiveChatPolicy policy)
        {
            var result = new List<ReactionSuggestion>();
            if (policy == null || !policy.ReactionEnabled) return result;
            int maxCount = Math.Max(1, Math.Min(3, policy.MaxReactions));
            bool isCasual = IsCasualChatType(chatType);

            var selfReacted = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var colleagueReacted = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (lastMessageReactions != null)
            {
                foreach (var r in lastMessageReactions)
                {
                    string c = Normalize(r.EmojiType);
                    if (c == null) continue;
                    if (r.IncludesSelf) selfReacted.Add(c);
                    else if (IsAutoFollowAlongAllowed(c)) colleagueReacted.Add(c);
                }
            }

            var perChatSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (policy.PerChatPreferredReactionEmojis != null)
            {
                foreach (var rawE in policy.PerChatPreferredReactionEmojis)
                {
                    string c = Normalize(rawE);
                    if (c != null) perChatSet.Add(c);
                }
            }

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            Action<string, string> tryAdd = (rawType, lbl) =>
            {
                if (result.Count >= maxCount) return;
                var spec = SpecFor(rawType);
                if (spec == null) return;
                if (selfReacted.Contains(spec.EmojiType) || seen.Contains(spec.EmojiType)) return;
                if (!isCasual && spec.Tier == ReactionTier.Casual && !perChatSet.Contains(spec.EmojiType) && !colleagueReacted.Contains(spec.EmojiType))
                    return;
                if (spec.Tier == ReactionTier.Extended && !colleagueReacted.Contains(spec.EmojiType) && !perChatSet.Contains(spec.EmojiType))
                    return;
                seen.Add(spec.EmojiType);
                result.Add(new ReactionSuggestion(spec.EmojiType, lbl));
            };

            if (raw != null)
            {
                foreach (var item in raw)
                {
                    if (item == null) continue;
                    tryAdd(item.EmojiType, item.Label);
                }
            }

            if (policy.AlwaysShowReactions && result.Count < maxCount)
            {
                foreach (var e in colleagueReacted) tryAdd(e, null);
                if (policy.PreferredReactionEmojis != null)
                {
                    foreach (var e in policy.PreferredReactionEmojis) tryAdd(e, null);
                }
                foreach (var spec in CuratedSpecsForChatType(chatType))
                {
                    if (result.Count >= maxCount) break;
                    tryAdd(spec.EmojiType, null);
                }
            }

            return result;
        }
    }
}
