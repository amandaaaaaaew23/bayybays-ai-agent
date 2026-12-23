import Foundation
import os

/// Logger sistem aman berbasis OSLogPrivacy.private (nol kebocoran PII/token ke Console publik).
enum AppSecureLogger {
    private static let logger = os.Logger(subsystem: "com.bayybays.mandyagent", category: "security")

    static func info(_ event: String, detail: String = "") {
        if detail.isEmpty {
            logger.info("\(event, privacy: .public)")
        } else {
            logger.info("\(event, privacy: .public): \(detail, privacy: .private)")
        }
    }

    static func warning(_ event: String, detail: String = "") {
        if detail.isEmpty {
            logger.warning("\(event, privacy: .public)")
        } else {
            logger.warning("\(event, privacy: .public): \(detail, privacy: .private)")
        }
    }
}

// MARK: - Privacy Sensitivity Gate & Secret Pattern Scanner

enum PrivacyRouteDecision: Equatable {
    case allowStandard
    case rerouteToPCOllama(PCProfile)
    case blockedSecret(String)
}

enum PrivacyGate {
    private static let tokenPrefixes: [(prefix: String, label: String)] = [
        ("sk-ant-", "Anthropic API Key"),
        ("sk-proj-", "OpenAI Project Key"),
        ("sk-or-v1-", "OpenRouter API Key"),
        ("sk-", "API Secret Key (sk-)"),
        ("ghp_", "GitHub Personal Access Token"),
        ("github_pat_", "GitHub Fine-Grained PAT"),
        ("gho_", "GitHub OAuth Token"),
        ("AIzaSy", "Google / Gemini API Key"),
        ("gsk_", "Groq API Key"),
        ("xoxb-", "Slack Bot Token"),
        // RONDE161: prefix yang sebelumnya hanya dikenal
        // detektor governor terpisah kini masuk detektor
        // kanonik PrivacyGate agar satu sumber kebenaran
        // tidak kehilangan cakupan.
        ("xoxa-", "Slack Token"),
        ("xoxp-", "Slack Token"),
        ("xoxr-", "Slack Token"),
        ("xoxs-", "Slack Token"),
        ("AKIA", "AWS Access Key ID"),
        ("sk_live_", "Stripe Secret Key"),
        ("rk_live_", "Stripe Restricted Key"),
        ("ghu_", "GitHub User-to-Server Token"),
        ("ghs_", "GitHub Server-to-Server Token"),
        ("ghr_", "GitHub Refresh Token"),
        ("ntn_", "Notion Integration Secret"),
        ("-----BEGIN PRIVATE KEY", "Private Key PEM"),
        ("-----BEGIN RSA PRIVATE KEY", "RSA Private Key"),
        ("-----BEGIN OPENSSH PRIVATE KEY", "SSH Private Key"),
    ]

    private static let commonBIP39Words: Set<String> = [
        "abandon", "ability", "able", "about", "above", "absent", "absorb", "abstract", "account", "acid",
        "acoustic", "acquire", "across", "action", "actor", "adapt", "address", "adjust", "admit", "adult",
        "advance", "advice", "alpha", "always", "amount", "anchor", "ancient", "anger", "angle", "animal",
        "apple", "approve", "april", "arch", "arctic", "area", "arena", "argue", "armor", "army",
        "around", "arrive", "arrow", "asset", "atom", "attack", "attend", "audit", "august", "autumn",
        "average", "avocado", "avoid", "awake", "aware", "balance", "bamboo", "banana", "banner", "barrel",
        "basic", "basket", "battle", "beach", "beauty", "because", "become", "before", "begin", "behind",
        "believe", "below", "bench", "benefit", "betray", "better", "between", "beyond", "bicycle", "biology",
        "bitter", "black", "blade", "blanket", "blast", "blind", "blood", "blossom", "board", "bonus",
        "border", "borrow", "bottom", "bounce", "bracket", "brain", "brand", "brave", "bread", "breeze",
        "bridge", "bright", "bring", "broken", "bronze", "brother", "brown", "bubble", "budget", "build",
        "bundle", "burden", "business", "butter", "camera", "camp", "canal", "cancel", "candy", "canvas",
        "capital", "captain", "carbon", "cargo", "carpet", "carry", "castle", "catalog", "catch", "category",
        "cattle", "cause", "caution", "ceiling", "celery", "cement", "census", "century", "cereal", "certain",
        "change", "chaos", "chapter", "charge", "chase", "cheap", "check", "cheese", "cherry", "chest",
        "chicken", "chief", "child", "choice", "choose", "chronic", "circle", "citizen", "civil", "claim",
        "client", "cliff", "climb", "clinic", "clock", "close", "cloud", "cluster", "coach", "coast",
        "coconut", "coffee", "collect", "color", "column", "combine", "comfort", "comic", "common", "company",
        "concert", "conduct", "confirm", "connect", "consider", "control", "convince", "copper", "coral", "corner",
        "correct", "cotton", "country", "couple", "course", "cousin", "cover", "coyote", "crack", "cradle",
        "craft", "crane", "crash", "crater", "crawl", "crazy", "cream", "credit", "creek", "crew",
        "cricket", "crime", "crisp", "critic", "crop", "cross", "crouch", "crowd", "crucial", "cruel",
        "cruise", "crumble", "crunch", "crush", "crystal", "culture", "cupboard", "curious", "current", "curtain",
        "custom", "cycle", "damage", "dance", "danger", "daring", "daughter", "debate", "decade", "December",
        "decide", "decline", "decorate", "decrease", "defense", "define", "defy", "degree", "delay", "deliver",
        "demand", "demise", "denial", "dentist", "depart", "depend", "deposit", "depth", "deputy", "derive",
        "describe", "desert", "design", "desk", "despair", "destroy", "detail", "detect", "develop", "device",
        "devote", "diagram", "dial", "diamond", "diary", "diesel", "diet", "differ", "digital", "dignity",
        "dilemma", "dinner", "dinosaur", "direct", "dirt", "disagree", "discover", "disease", "dish", "dismiss",
        "disorder", "display", "distance", "divert", "divide", "divorce", "dizzy", "doctor", "document", "dolphin",
        "domain", "donate", "donkey", "donor", "double", "dragon", "drama", "drastic", "dream", "dress",
        "drift", "drink", "drive", "drop", "drum", "duck", "dumb", "dune", "during", "dust",
        "dynamic", "eager", "eagle", "early", "earth", "easily", "east", "echo", "ecology", "economy",
        "edge", "edit", "educate", "effort", "eight", "either", "elbow", "elder", "electric", "elegant",
        "element", "elephant", "elevator", "elite", "else", "embark", "embody", "embrace", "emerge", "emotion",
        "employ", "empower", "empty", "enable", "enact", "endless", "endorse", "enemy", "energy", "enforce",
        "engage", "engine", "enhance", "enjoy", "enlist", "enough", "enrich", "enroll", "ensure", "enter",
        "entire", "entry", "envelope", "episode", "equal", "equip", "era", "erase", "erode", "erosion",
        "error", "erupt", "escape", "essay", "essence", "estate", "eternal", "ethics", "evidence", "evil",
        "evoke", "evolve", "exact", "example", "excess", "exchange", "excite", "exclude", "excuse", "execute",
        "exercise", "exhaust", "exhibit", "exile", "exist", "exit", "exotic", "expand", "expect", "expire",
        "explain", "expose", "express", "extend", "extra", "eyebrow", "fabric", "face", "faculty", "fade",
        "faint", "faith", "fall", "false", "fame", "family", "famous", "fancy", "fantasy", "farm",
        "fashion", "father", "fatigue", "fault", "favorite", "feature", "february", "federal", "female", "fence",
        "festival", "fetch", "fever", "fiber", "fiction", "field", "figure", "filter", "final", "find",
        "finger", "finish", "fire", "firm", "first", "fiscal", "fitness", "flame", "flash", "flavor",
        "flight", "flip", "float", "flock", "floor", "flower", "fluid", "flush", "focus", "follow",
        "forest", "forget", "fork", "fortune", "forum", "forward", "fossil", "foster", "found", "fragile",
        "frame", "frequent", "fresh", "friend", "fringe", "frost", "frozen", "fruit", "fuel", "funny",
        "furnace", "fury", "future", "gadget", "gain", "galaxy", "gallery", "game", "garage", "garbage",
        "garden", "garlic", "garment", "gather", "gauge", "gaze", "general", "genius", "genre", "gentle",
        "genuine", "gesture", "ghost", "giant", "gift", "giggle", "ginger", "giraffe", "girl", "give",
        "glad", "glance", "glare", "glass", "glide", "glimpse", "globe", "gloom", "glory", "glove",
        "glow", "glue", "goat", "goddess", "gold", "good", "goose", "gorilla", "gospel", "gossip",
        "govern", "gown", "grab", "grace", "grain", "grant", "grape", "grass", "gravity", "great",
        "green", "grid", "grief", "grit", "grocery", "group", "grow", "grunt", "guard", "guess",
        "guide", "guilt", "guitar", "habit", "hammer", "hamster", "hand", "happy", "harbor", "hard",
        "harsh", "harvest", "hazard", "head", "health", "heart", "heavy", "hedgehog", "height", "hello",
        "helmet", "help", "hen", "hero", "hidden", "high", "hill", "hint", "hip", "hire",
        "history", "hobby", "hockey", "hold", "hole", "holiday", "hollow", "home", "honey", "hood",
        "hope", "horn", "horror", "horse", "hospital", "host", "hotel", "hour", "hover", "hub",
        "huge", "human", "humble", "humor", "hundred", "hungry", "hunt", "hurdle", "hurry", "hurt",
        "husband", "hybrid", "ice", "icon", "idea", "identify", "idle", "ignore", "ill", "illegal",
        "illness", "image", "imitate", "immense", "immune", "impact", "impose", "improve", "impulse", "inch",
        "include", "income", "increase", "index", "indicate", "indoor", "industry", "infant", "inflict", "inform",
        "inhale", "inherit", "initial", "inject", "injury", "inmate", "inner", "innocent", "input", "inquiry",
        "insane", "insect", "inside", "inspire", "install", "intact", "interest", "into", "invest", "invite",
        "involve", "iron", "island", "isolate", "issue", "item", "ivory", "jacket", "jaguar", "jar",
        "jazz", "jealous", "jeans", "jelly", "jewel", "job", "join", "joke", "journey", "joy",
        "judge", "juice", "jump", "jungle", "junior", "junk", "just", "kangaroo", "keen", "keep",
        "ketchup", "key", "kick", "kid", "kidney", "kind", "kingdom", "kiss", "kit", "kitchen",
        "kite", "kitten", "kiwi", "knee", "knife", "knock", "know", "lab", "label", "labor",
        "ladder", "lady", "lake", "lamp", "language", "laptop", "large", "later", "latin", "laugh",
        "laundry", "lava", "law", "lawn", "lawsuit", "layer", "lazy", "leader", "leaf", "learn",
        "leave", "lecture", "left", "leg", "legal", "legend", "leisure", "lemon", "lend", "length",
        "lens", "leopard", "lesson", "letter", "level", "liar", "liberty", "library", "license", "life",
        "lift", "light", "like", "limb", "limit", "link", "lion", "liquid", "list", "little",
        "live", "lizard", "load", "loan", "lobster", "local", "lock", "logic", "lonely", "long",
        "loop", "lottery", "loud", "lounge", "love", "loyal", "lucky", "luggage", "lumber", "lunar",
        "lunch", "luxury", "lyrics", "machine", "mad", "magic", "magnet", "maid", "mail", "main",
        "major", "make", "mammal", "man", "manage", "mandate", "mango", "mansion", "manual", "maple",
        "marble", "march", "margin", "marine", "market", "marriage", "mask", "mass", "master", "match",
        "material", "math", "matrix", "matter", "maximum", "maze", "meadow", "mean", "measure", "meat",
        "mechanic", "medal", "media", "melody", "melt", "member", "memory", "mention", "menu", "mercy",
        "merge", "merit", "merry", "mesh", "message", "metal", "method", "middle", "midnight", "milk",
        "million", "mimic", "mind", "minimum", "minor", "minute", "miracle", "mirror", "misery", "miss",
        "mistake", "mix", "mixed", "mixture", "mobile", "model", "modify", "mom", "moment", "monitor",
        "monkey", "monster", "month", "moon", "moral", "more", "morning", "mosquito", "mother", "motion",
        "motor", "mountain", "mouse", "move", "movie", "much", "muffin", "mule", "multiply", "muscle",
        "museum", "mushroom", "music", "must", "mutual", "myself", "mystery", "myth", "naive", "name",
        "napkin", "narrow", "nasty", "nation", "nature", "near", "neck", "need", "negative", "neglect",
        "neither", "nephew", "nerve", "nest", "net", "network", "neutral", "never", "news", "next",
        "nice", "night", "noble", "noise", "nominee", "noodle", "normal", "north", "nose", "notable",
        "note", "nothing", "notice", "novel", "now", "nuclear", "number", "nurse", "nut", "oak",
        "obey", "object", "oblige", "obscure", "observe", "obtain", "obvious", "occur", "ocean", "october",
        "odor", "off", "offer", "office", "often", "oil", "okay", "old", "olive", "olympic",
        "omit", "once", "one", "onion", "online", "only", "open", "opera", "opinion", "oppose",
        "option", "orange", "orbit", "orchard", "order", "ordinary", "organ", "orient", "original", "orphan",
        "ostrich", "other", "outdoor", "outer", "output", "outside", "oval", "oven", "over", "own",
        "owner", "oxygen", "oyster", "ozone", "pact", "paddle", "page", "pair", "palace", "palm",
        "panda", "panel", "panic", "panther", "paper", "parade", "parent", "park", "parrot", "party",
        "pass", "patch", "path", "patient", "patrol", "pattern", "pause", "pave", "payment", "peace",
        "peanut", "pear", "peasant", "pelican", "pen", "penalty", "pencil", "people", "pepper", "perfect",
        "permit", "person", "pet", "phone", "photo", "phrase", "physical", "piano", "picnic", "picture",
        "piece", "pig", "pigeon", "pill", "pilot", "pink", "pioneer", "pipe", "pistol", "pitch",
        "pizza", "place", "planet", "plastic", "plate", "play", "please", "pledge", "pluck", "plug",
        "plunge", "poem", "poet", "point", "polar", "pole", "police", "pond", "pony", "pool",
        "popular", "portion", "position", "possible", "post", "potato", "pottery", "poverty", "powder", "power",
        "practice", "praise", "predict", "prefer", "prepare", "present", "pretty", "prevent", "price", "pride",
        "primary", "print", "priority", "prison", "private", "prize", "problem", "process", "produce", "profit",
        "program", "project", "promote", "proof", "property", "prosper", "protect", "proud", "provide", "public",
        "pudding", "pull", "pulp", "pulse", "pumpkin", "punch", "pupil", "puppy", "purchase", "purity",
        "purpose", "purse", "push", "put", "puzzle", "pyramid", "quality", "quantum", "quarter", "question",
        "quick", "quit", "quiz", "quote", "rabbit", "raccoon", "race", "rack", "radar", "radio",
        "rail", "rain", "raise", "rally", "ramp", "ranch", "random", "range", "rapid", "rare",
        "rate", "rather", "raven", "raw", "razor", "ready", "real", "reason", "rebel", "rebuild",
        "recall", "receive", "recipe", "record", "recycle", "reduce", "reflect", "reform", "refuse", "region",
        "regret", "regular", "reject", "relax", "release", "relief", "rely", "remain", "remember", "remind",
        "remove", "render", "renew", "rent", "reopen", "repair", "repeat", "replace", "report", "require",
        "rescue", "resemble", "resist", "resource", "response", "result", "retire", "retreat", "return", "reunion",
        "reveal", "review", "reward", "rhythm", "rib", "ribbon", "rice", "rich", "ride", "ridge",
        "rifle", "right", "rigid", "ring", "riot", "ripple", "risk", "ritual", "rival", "river",
        "road", "roast", "robot", "robust", "rocket", "romance", "roof", "rookie", "room", "rose",
        "rotate", "rough", "round", "route", "royal", "rubber", "rude", "rug", "rule", "run",
        "runway", "rural", "sad", "saddle", "sadness", "safe", "sail", "salad", "salmon", "salon",
        "salt", "salute", "same", "sample", "sand", "satisfy", "satoshi", "sauce", "sausage", "save",
        "say", "scale", "scan", "scare", "scatter", "scene", "scheme", "school", "science", "scissors",
        "scorpion", "scout", "scrap", "screen", "script", "scrub", "sea", "search", "season", "seat",
        "second", "secret", "section", "security", "seed", "seek", "segment", "select", "sell", "seminar",
        "senior", "sense", "sentence", "series", "service", "session", "settle", "setup", "seven", "shadow",
        "shaft", "shallow", "share", "shed", "shell", "sheriff", "shield", "shift", "shine", "ship",
        "shiver", "shock", "shoe", "shoot", "shop", "short", "shoulder", "shove", "shrimp", "shrug",
        "shuffle", "shy", "sibling", "sick", "side", "siege", "sight", "sign", "silent", "silk",
        "silly", "silver", "similar", "simple", "since", "sing", "siren", "sister", "situate", "six",
        "size", "skate", "sketch", "ski", "skill", "skin", "skirt", "skull", "slab", "slam",
        "sleep", "slender", "slice", "slide", "slight", "slim", "slogan", "slot", "slow", "slush",
        "small", "smart", "smile", "smoke", "smooth", "snack", "snake", "snap", "sniff", "snow",
        "soap", "soccer", "social", "sock", "soda", "soft", "solar", "soldier", "solid", "solution",
        "solve", "someone", "song", "soon", "sorry", "sort", "soul", "sound", "soup", "source",
        "south", "space", "spare", "spatial", "spawn", "speak", "special", "speed", "spell", "spend",
        "sphere", "spice", "spider", "spike", "spin", "spirit", "split", "spoil", "sponsor", "spoon",
        "sport", "spot", "spray", "spread", "spring", "spy", "square", "squeeze", "squirrel", "stable",
        "stadium", "staff", "stage", "stairs", "stamp", "stand", "start", "state", "stay", "steak",
        "steel", "stem", "step", "stereo", "stick", "still", "sting", "stock", "stomach", "stone",
        "stool", "story", "stove", "strategy", "street", "strike", "strong", "struggle", "student", "stuff",
        "stumble", "style", "subject", "submit", "subway", "success", "such", "sudden", "suffer", "sugar",
        "suggest", "suit", "summer", "sun", "sunny", "sunset", "super", "supply", "supreme", "sure",
        "surface", "surge", "surprise", "surround", "survey", "suspect", "sustain", "swallow", "swamp", "swap",
        "swarm", "swear", "sweet", "swift", "swim", "swing", "switch", "sword", "symbol", "symptom",
        "syrup", "system", "table", "tackle", "tag", "tail", "talent", "talk", "tank", "tape",
        "target", "task", "taste", "tattoo", "taxi", "teach", "team", "tell", "ten", "tenant",
        "tennis", "tent", "term", "test", "text", "thank", "that", "theme", "then", "theory",
        "there", "they", "thing", "this", "thought", "three", "thrive", "throw", "thumb", "thunder",
        "ticket", "tide", "tiger", "tilt", "timber", "time", "tiny", "tip", "tired", "tissue",
        "title", "toast", "tobacco", "today", "toddler", "toe", "together", "toilet", "token", "tomato",
        "tomorrow", "tone", "tongue", "tonight", "tool", "tooth", "top", "topic", "topple", "torch",
        "tornado", "tortoise", "toss", "total", "tourist", "toward", "tower", "town", "toy", "track",
        "trade", "traffic", "tragic", "train", "transfer", "trap", "trash", "travel", "tray", "treat",
        "tree", "trend", "trial", "tribe", "trick", "trigger", "trim", "trip", "trophy", "trouble",
        "truck", "true", "truly", "trumpet", "trust", "truth", "try", "tube", "tuition", "tumble",
        "tuna", "tunnel", "turkey", "turn", "turtle", "twelve", "twenty", "twice", "twin", "twist",
        "two", "type", "typical", "ugly", "umbrella", "unable", "unaware", "uncle", "uncover", "under",
        "undo", "unfair", "unfold", "unhappy", "uniform", "unique", "unit", "universe", "unknown", "unlock",
        "until", "unusual", "unveil", "update", "upgrade", "uphold", "upon", "upper", "upset", "urban",
        "urge", "usage", "use", "used", "useful", "useless", "usual", "utility", "vacant", "vacuum",
        "vague", "valid", "valley", "valve", "van", "vanish", "vapor", "various", "vast", "vault",
        "vehicle", "velvet", "vendor", "venture", "venue", "verb", "verify", "version", "very", "vessel",
        "veteran", "viable", "vibrant", "vicious", "victory", "video", "view", "village", "vintage", "violin",
        "virtual", "virus", "visa", "visit", "visual", "vital", "vivid", "vocal", "voice", "void",
        "volcano", "volume", "vote", "voyage", "wage", "wagon", "wait", "walk", "wall", "walnut",
        "want", "warfare", "warm", "warrior", "wash", "wasp", "waste", "water", "wave", "way",
        "wealth", "weapon", "wear", "weasel", "weather", "web", "wedding", "weekend", "weird", "welcome",
        "west", "wet", "whale", "what", "wheat", "wheel", "when", "where", "whip", "whisper",
        "wide", "width", "wife", "wild", "will", "win", "window", "wine", "wing", "wink",
        "winner", "winter", "wire", "wisdom", "wise", "wish", "witness", "wolf", "woman", "wonder",
        "wood", "wool", "word", "work", "world", "worry", "worth", "wrap", "wreck", "wrestle",
        "wrist", "write", "wrong", "yard", "year", "yellow", "you", "young", "youth", "zebra",
        "zero", "zone", "zoo",
    ]

    /// Deteksi daftar pola rahasia (API key, PAT, private key, seed phrase 12/24 kata).
    static func detectSecrets(in text: String) -> [String] {
        var hits: [String] = []
        for item in tokenPrefixes where text.contains(item.prefix) {
            if !hits.contains(item.label) {
                hits.append(item.label)
            }
        }
        // Telegram Bot token pattern: 123456789:AA...
        // RONDE161: tanpa \b sebelum digit agar bentuk URL
        // bot<token> (huruf menempel digit) tertangkap;
        // lookbehind digit mencegah potongan angka panjang.
        if text.range(of: #"(?<!\d)\d{8,11}:[A-Za-z0-9_-]{32,38}\b"#, options: .regularExpression) != nil {
            hits.append("Telegram Bot Token")
        }
        // JWT 3-segmen (eyJ...)
        if text.range(of: #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#, options: .regularExpression) != nil {
            hits.append("JSON Web Token (JWT)")
        }
        // Header Authorization Bearer panjang (bukan 'unused')
        if text.range(of: #"(?i)\bBearer\s+(?!unused\b)[A-Za-z0-9._\-]{20,}"#, options: .regularExpression) != nil {
            hits.append("Bearer Auth Token")
        }
        // EVM / Crypto 64-hex private key
        if text.range(of: #"\b0x[0-9a-fA-F]{64}\b"#, options: .regularExpression) != nil {
            hits.append("Wallet Hex Private Key (0x…)")
        }
        // Cookie sesi sensitif
        if text.range(of: #"(?i)\b(sessionid|session_token|auth_token|cf_clearance|connect\.sid)\s*=\s*[^\s;]{12,}"#, options: .regularExpression) != nil {
            hits.append("Cookie Sesi Login")
        }
        // RONDE166: password polos tanpa assignment
        // ("password akun saya <nilai>", "sandi wifi: <nilai>"
        // sudah tertangkap assignment). Nilai wajib mirip
        // kredensial (digit/simbol/campuran huruf) dan bukan
        // kata umum, agar "apa itu password manager" dan
        // "password yang kuat itu ..." tidak false positive.
        if containsPlainPassword166(text) {
            hits.append("Password Polos166")
        }
        // Ronde 29 (C3): assignment tanpa kutip berkunci sensitif.
        if redactUnquotedSensitiveAssignments(text) != text {
            hits.append("Assignment Secret Tanpa Kutip")
        }
        // Deteksi Seed Phrase 12 atau 24 kata BIP-39 berurutan
        if looksLikeSeedPhrase(text) {
            hits.append("Seed Phrase / Mnemonic Wallet (12/24 kata)")
        }
        return hits
    }

    /// RONDE166: "password/sandi/passwd/passphrase" diikuti
    /// penghubung pendek lalu nilai mirip kredensial.
    static func containsPlainPassword166(_ text: String) -> Bool {
        let pattern = #"(?i)\b(?:password|passwd|passphrase|kata\s+sandi|sandi)\b(?:\s+(?:akun|wifi|wi-fi|saya|ku|mu|nya|adalah|is|untuk|login|email|gmail|instagram|bank))*(?:\s*[:=]\s*|\s+)([^\s,;]{6,128})"#
        guard let regex = try? NSRegularExpression(pattern: pattern)
        else { return false }
        let ns = text as NSString
        let common: Set<String> = [
            "manager", "adalah", "yang", "untuk", "dengan",
            "kuat", "aman", "saya", "kamu", "tidak", "bisa",
            "harus", "jangan", "lupa", "baru", "lama", "salah",
            "benar", "tersimpan", "terenkripsi", "placeholder",
            "redacted", "[redacted]", "unused", "contoh",
            "example", "minimal", "maksimal", "panjang",
        ]
        for match in regex.matches(
            in: text, range: NSRange(location: 0, length: ns.length))
        where match.numberOfRanges > 1 {
            let value = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "\"'`.)]}"))
            let lower = value.lowercased()
            if common.contains(lower) || value.hasPrefix("{{")
                || lower.hasPrefix("[redacted") { continue }
            let hasDigit = value.contains(where: { $0.isNumber })
            let hasSymbol = value.contains {
                !$0.isLetter && !$0.isNumber
            }
            let mixedCase = value.contains(where: { $0.isUppercase })
                && value.contains(where: { $0.isLowercase })
            if hasDigit || hasSymbol
                || (mixedCase && value.count >= 10) {
                return true
            }
        }
        return false
    }

    static func looksLikeSeedPhrase(_ text: String) -> Bool {
        let lower = text.lowercased()
        let lines = lower.components(separatedBy: .newlines)
        for line in lines {
            let cleaned = line.replacingOccurrences(of: #"^\s*[\d\.\-\*\)]+\s*"#, with: "", options: .regularExpression)
            let words = cleaned.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
            if words.count == 12 || words.count == 24 {
                let allAlpha = words.allSatisfy { w in
                    w.count >= 3 && w.count <= 8 && w.allSatisfy(\.isLetter)
                }
                if allAlpha {
                    let bipMatches = words.filter { commonBIP39Words.contains($0) }.count
                    if bipMatches >= (words.count == 12 ? 9 : 18) {
                        return true
                    }
                }
            }
        }
        // Cek sliding window 12 kata BIP-39 berturut-turut dalam paragraf
        let allTokens = lower.split(whereSeparator: \.isWhitespace).map {
            $0.trimmingCharacters(in: .punctuationCharacters)
        }
        if allTokens.count >= 12 {
            var streak = 0
            for tok in allTokens {
                // RONDE54_SEED_NUMBERED: token penomoran murni
                // ("1", "2.", "3)") tidak memutus streak BIP39.
                if tok.range(of: #"^\d{1,2}$"#, options: .regularExpression) != nil {
                    continue
                }
                if tok.count >= 3 && tok.count <= 8 && commonBIP39Words.contains(tok) {
                    streak += 1
                    if streak >= 12 { return true }
                } else {
                    streak = 0
                }
            }
        }
        return false
    }

    /// Validasi keras rute pengiriman berdasarkan mode privasi chat.
    static func evaluateRoute(
        chatPrivacy: PrivacyLevel,
        settings: AppSettings,
        pcHasOnlineOllama: Bool
    ) -> PrivacyRouteDecision {
        guard chatPrivacy == .secret else {
            return .allowStandard
        }

        // Mode SECRET: DILARANG KERAS ke gateway gratis publik!
        if settings.modelMode == "free" {
            if let pc = settings.activePC, pcHasOnlineOllama {
                return .rerouteToPCOllama(pc)
            }
            // Cek apakah profil aktif di Use Model API kebetulan sudah siap untuk Secret
            let prof = settings.activeProfile
            let hasKey = !(KeychainStore.loadStatus(account: prof.keychainAccount).value ?? "").isEmpty
            if prof.isLocalOrPrivateEndpoint || (prof.allowSecretMode && hasKey) {
                return .blockedSecret("Chat ini bermode 🔒 Secret dan tidak boleh dikirim ke Gateway Gratis publik. Ketuk pil model di atas untuk beralih ke Use Model API (\(prof.name)) atau nyalakan Ollama di PC Ubuntu Daemon.")
            }
            return .blockedSecret("Chat ini bermode 🔒 Secret! Pengiriman ke Gateway Gratis publik diblokir demi privasimu. Hubungkan Ollama lokal via PC Daemon atau gunakan Use Model API milikmu sendiri (aktifkan izin Secret di profil provider).")
        } else {
            // Mode Custom API ("Use Model API")
            let prof = settings.activeProfile
            if prof.canHandleSecretChat {
                return .allowStandard
            }
            if let pc = settings.activePC, pcHasOnlineOllama {
                return .rerouteToPCOllama(pc)
            }
            return .blockedSecret("Chat bermode 🔒 Secret, tetapi profil '\(prof.name)' belum diizinkan untuk data Secret. Aktifkan toggle 'Izinkan untuk Chat Secret' di Pengaturan > Provider & API, atau gunakan endpoint lokal / Ollama PC Daemon.")
        }
    }

    /// Ronde 32 (temuan 9): ronde32-multiline-secret-import-scan.
    /// Indeks baris yang termasuk blok secret multi-baris: blok PEM
    /// private key (termasuk tanpa END sampai EOF) dan seed phrase
    /// yang tersebar antar baris (streak >=12 kata BIP-39 berurutan
    /// melewati batas baris / daftar bernomor per kata).
    static func multilineSecretLineIndices(lines: [String]) -> Set<Int> {
        var marked = Set<Int>()
        var inPEM = false
        for (i, line) in lines.enumerated() {
            let upper = line.uppercased()
            if upper.contains("-----BEGIN")
                && upper.contains("PRIVATE KEY-----") {
                inPEM = true
            }
            if inPEM { marked.insert(i) }
            if inPEM, upper.contains("-----END")
                && upper.contains("PRIVATE KEY-----") {
                inPEM = false
            }
        }
        var streakLines: [Int] = []
        var streak = 0
        for (i, line) in lines.enumerated() {
            let words = line.lowercased()
                .split(whereSeparator: { $0.isWhitespace || $0 == "," })
                .map { $0.trimmingCharacters(in: .punctuationCharacters) }
                .filter { !$0.isEmpty }
            if words.isEmpty { continue }
            for word in words {
                // RONDE54_SEED_NUMBERED: penomoran per baris dilewati.
                if word.range(of: #"^\d{1,2}$"#, options: .regularExpression) != nil {
                    continue
                }
                if word.count >= 3 && word.count <= 8
                    && commonBIP39Words.contains(word) {
                    streak += 1
                    if streakLines.last != i { streakLines.append(i) }
                    if streak >= 12 {
                        marked.formUnion(streakLines)
                    }
                } else {
                    streak = 0
                    streakLines = []
                }
            }
        }
        return marked
    }

    /// Menyensor pola secret dari baris teks saat impor Markdown.
    static func redactLine(_ line: String) -> (text: String, hadSecret: Bool) {
        let detected = detectSecrets(in: line)
        guard !detected.isEmpty else {
            let unquoted = redactUnquotedSensitiveAssignments(line)
            return (unquoted, unquoted != line)
        }
        let out = applySecretRegexRedactions(to: line)
        if looksLikeSeedPhrase(out) {
            return ("[DILEWATI: Baris terdeteksi sebagai Seed Phrase / Mnemonic]", true)
        }
        return (out, true)
    }

    /// Egress redaction gate deterministik sebelum output tool/DOM/file dikirim ke gateway model gratis publik.
    static func redactForFreeGatewayEgress(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = applySecretRegexRedactions(to: text)
        // Sensor pasangan Cookie / Set-Cookie & field password/secret JSON/form yang terbawa dari DOM atau HTTP
        out = out.replacingOccurrences(
            of: #"(?im)^(set-cookie|cookie)\s*:\s*[^\r\n]+"#,
            with: "$1: [REDACTED_COOKIE]",
            options: .regularExpression
        )
        out = out.replacingOccurrences(
            of: #"(?i)("?(?:password|passwd|secret|client_secret|access_token|refresh_token|api_key|apikey|private_key)"?\s*[:=]\s*")([^"\r\n]{6,})(")"#,
            with: "$1[REDACTED_SECRET]$3",
            options: .regularExpression
        )
        if looksLikeSeedPhrase(out) {
            let safeLines = out.components(separatedBy: .newlines).map { line -> String in
                looksLikeSeedPhrase(line) ? "[REDACTED_SEED_PHRASE]" : line
            }
            out = safeLines.joined(separator: "\n")
            if looksLikeSeedPhrase(out) {
                return "[REDACTED: Konten mengandung pola Seed Phrase / Mnemonic Wallet dan ditahan dari gateway gratis]"
            }
        }
        return out
    }

    /// Redactor wajib untuk ekspor log debug, payload, SSE, atau laporan aktivitas.
    static func redactForDiagnosticExport(_ text: String) -> String {
        var out = redactForFreeGatewayEgress(text)
        out = out.replacingOccurrences(
            of: #"(?im)^(authorization|x-api-key|x-goog-api-key)\s*:\s*[^\r\n]+"#,
            with: "$1: [REDACTED_HEADER]",
            options: .regularExpression
        )
        return out
    }

    /// Ronde 29 (C3): sensor assignment TANPA kutip berkunci sensitif
    /// (api_key/apikey/secret/password/passwd/pwd/access_token/
    /// refresh_token/auth_token/private_key/client_secret, termasuk
    /// berprefix OPENAI_API_KEY/db_password) diikuti = atau : nilai
    /// non-spasi 8-256 -> [REDACTED]. Literal non-rahasia dikecualikan
    /// (true/false/null/nil/none/string/int/bool/angka murni/
    /// {{...}}/[REDACTED]); "let password: String" dan
    /// token_count=1024 tidak disensor.
    static func redactUnquotedSensitiveAssignments(_ input: String) -> String {
        let pattern = #"(?i)(?<![A-Za-z0-9_"'])((?:[A-Za-z0-9]+[_-])*(?:api_key|apikey|secret|password|passwd|pwd|access_token|refresh_token|auth_token|private_key|client_secret)(?:[_-][A-Za-z0-9]+)*)(\s*[:=]\s*)([^\s,;\]})"']{8,256})(?![^\s,;\]})"'])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return input
        }
        let ns = input as NSString
        let matches = regex.matches(
            in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        let nonSecretLiterals: Set<String> = [
            "true", "false", "null", "nil", "none",
            "string", "int", "bool", "[redacted]",
        ]
        var out = input
        for match in matches.reversed() {
            guard match.numberOfRanges > 3 else { continue }
            let value = ns.substring(with: match.range(at: 3))
            let lowerValue = value.lowercased()
            if nonSecretLiterals.contains(lowerValue)
                || lowerValue.hasPrefix("[redacted")
                || value.hasPrefix("{{")
                || value.range(of: #"^[0-9]+(\.[0-9]+)?$"#,
                               options: .regularExpression) != nil {
                continue
            }
            if let range = Range(match.range(at: 3), in: out) {
                out.replaceSubrange(range, with: "[REDACTED]")
            }
        }
        return out
    }

    private static func applySecretRegexRedactions(to input: String) -> String {
        var out = redactUnquotedSensitiveAssignments(input)
        // Blok PEM private key multi-baris
        out = out.replacingOccurrences(
            of: #"(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
            with: "[REDACTED_PRIVATE_KEY_PEM]",
            options: .regularExpression
        )
        // RONDE54_PEM_TRUNCATED_REDACT: BEGIN tanpa END (terpotong
        // output tool/file) diredaksi sampai akhir teks.
        out = out.replacingOccurrences(
            of: #"(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*$"#,
            with: "[REDACTED_PRIVATE_KEY_PEM]",
            options: .regularExpression
        )
        out = out.replacingOccurrences(of: #"(sk-[A-Za-z0-9_-]{12,})"#, with: "[REDACTED_KEY]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(ghp_[A-Za-z0-9]{16,})"#, with: "[REDACTED_GITHUB_PAT]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(github_pat_[A-Za-z0-9_]{16,})"#, with: "[REDACTED_GITHUB_PAT]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(gho_[A-Za-z0-9]{16,})"#, with: "[REDACTED_GITHUB_TOKEN]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(AIzaSy[A-Za-z0-9_-]{20,})"#, with: "[REDACTED_GOOGLE_KEY]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(gsk_[A-Za-z0-9]{16,})"#, with: "[REDACTED_GROQ_KEY]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(ntn_[A-Za-z0-9]{16,})"#, with: "[REDACTED_NOTION_KEY]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(xoxb-[A-Za-z0-9-]{16,})"#, with: "[REDACTED_SLACK_TOKEN]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#, with: "[REDACTED_JWT]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?i)\bBearer\s+(?!unused\b)[A-Za-z0-9._\-]{20,}"#, with: "Bearer [REDACTED_TOKEN]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\b0x[0-9a-fA-F]{64}\b"#, with: "[REDACTED_HEX_KEY]", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?<!\d)\d{8,11}:[A-Za-z0-9_-]{32,38}\b"#, with: "[REDACTED_BOT_TOKEN]", options: .regularExpression)
        out = out.replacingOccurrences(
            of: #"(?i)\b(sessionid|session_token|auth_token|cf_clearance|connect\.sid)\s*=\s*[^\s;\"']{10,}"#,
            with: "$1=[REDACTED_COOKIE]",
            options: .regularExpression
        )
        return out
    }
}

// MARK: - Memory Manager (5 Lapis, Relevansi, Impor/Ekspor Markdown & JSON)

/// Ronde156: satu otorisasi recall untuk semua jalur.
/// Public->Public, Personal->Public+Personal, Secret->tanpa
/// recall gateway umum (hanya rute secret terotorisasi lokal/API).
/// Data tanpa label = Personal fail-closed, bukan Public.
enum PrivacyRecallAuthorization156 {
    static func allows(chatPrivacy: PrivacyLevel,
                       sensitivity: PrivacyLevel,
                       canHandleSecretChat: Bool = false) -> Bool {
        switch chatPrivacy {
        case .publicMode: return sensitivity == .publicMode
        case .personal: return sensitivity == .publicMode || sensitivity == .personal
        case .secret: return canHandleSecretChat
        }
    }
    static func allowsUnlabeled(chatPrivacy: PrivacyLevel,
                                canHandleSecretChat: Bool = false) -> Bool {
        allows(chatPrivacy: chatPrivacy, sensitivity: .personal,
               canHandleSecretChat: canHandleSecretChat)
    }
    static func maxRank(chatPrivacy: PrivacyLevel,
                        canHandleSecretChat: Bool = false) -> Int {
        switch chatPrivacy {
        case .publicMode: return 0
        case .personal: return 1
        case .secret: return canHandleSecretChat ? 2 : -1
        }
    }
}

enum MemoryManager {
    private static let stopWords: Set<String> = [
        "yang", "dan", "di", "ke", "dari", "untuk", "pada", "dengan", "adalah", "ini", "itu",
        "atau", "juga", "saya", "aku", "kamu", "bisa", "ada", "tidak", "apa", "the", "and", "for", "with",
    ]

    private static let tokenCacheLock = NSLock()
    private static var tokenCache: [UUID: (updatedAt: Date, tokens: Set<String>)] = [:]

    static func tokenize(_ text: String) -> Set<String> {
        let parts = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(parts.filter { $0.count >= 2 && !stopWords.contains($0) })
    }

    static func cachedTokens(for item: MemoryItem) -> Set<String> {
        tokenCacheLock.lock()
        if let hit = tokenCache[item.id], hit.updatedAt == item.updatedAt {
            tokenCacheLock.unlock()
            return hit.tokens
        }
        tokenCacheLock.unlock()

        let computed = tokenize(item.content)
        tokenCacheLock.lock()
        if tokenCache.count > 8_000 {
            tokenCache.removeAll(keepingCapacity: true)
        }
        tokenCache[item.id] = (item.updatedAt, computed)
        tokenCacheLock.unlock()
        return computed
    }

    /// Panaskan indeks token memori di background thread agar cold start & pencarian instan.
    nonisolated static func prewarmIndexInBackground(items: [MemoryItem]) {
        guard !items.isEmpty else { return }
        Task.detached(priority: .utility) {
            for item in items where item.sensitivity != .secret {
                _ = cachedTokens(for: item)
            }
        }
    }

    /// Ronde 29 (A3): rank sensitivitas memori.
    static func sensitivityRank(_ level: PrivacyLevel) -> Int {
        switch level {
        case .publicMode: return 0
        case .personal: return 1
        case .secret: return 2
        }
    }

    /// Ronde 29 (A3): rank izin rute — Secret (2) hanya untuk chat
    /// Secret pada rute canHandleSecretChat; rute lain maks Personal.
    static func routePermissionRank(chatPrivacy: PrivacyLevel,
                                    canHandleSecretChat: Bool,
                                    sendingToFreeGateway: Bool = true)
        -> Int {
        // RONDE166: chat public di rute custom milik user
        // (bukan gateway gratis) berhak recall personal:
        // isi chat itu sendiri memang dikirim ke provider
        // pilihan user. Secret tetap hanya rute terotorisasi.
        if chatPrivacy == .publicMode, !sendingToFreeGateway {
            return 1
        }
        return PrivacyRecallAuthorization156.maxRank(
            chatPrivacy: chatPrivacy,
            canHandleSecretChat: canHandleSecretChat)
    }

    /// Ronde 29 (A3): label sensitivitas dari tag mentah — tanpa
    /// label = .personal (legacy), tag korup = .secret fail-closed.
    static func sensitivity(fromRawTag raw: String?) -> PrivacyLevel {
        let tag = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if tag.isEmpty { return .personal }
        return PrivacyLevel(rawValue: tag) ?? .secret
    }

    /// RONDE159: sensitivitas EKSPLISIT saja; absen/kosong =
    /// nil agar pemanggil memakai label chatPrivacy (akar:
    /// default .personal lalu max(chatPrivacy) mengunci
    /// memori chat Public dari recall Public). Tag korup
    /// tetap .secret fail-closed.
    static func explicitSensitivity159(
        fromRawTag raw: String?) -> PrivacyLevel? {
        let tag = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if tag.isEmpty { return nil }
        return PrivacyLevel(rawValue: tag) ?? .secret
    }

    /// RONDE159: label efektif simpan memori. Absen ->
    /// chatPrivacy; eksplisit -> max(eksplisit, chatPrivacy)
    /// (tidak turun di bawah privasi chat); secret mentah
    /// -> .secret. Item lama tidak di-downgrade massal:
    /// ratchet existing tetap di pemanggil.
    static func effectiveSensitivity159(
        explicit: PrivacyLevel?, chatPrivacy: PrivacyLevel,
        containsRawSecret: Bool) -> PrivacyLevel {
        if containsRawSecret { return .secret }
        guard let explicit else { return chatPrivacy }
        // RONDE166: label secret dari MODEL untuk fakta biasa
        // (mis. nama proyek disebut "rahasia") mengunci recall
        // selamanya. Secret hanya dihormati di chat secret
        // atau bila isi memang secret mentah (di atas);
        // selain itu di-clamp ke personal.
        let capped = explicit == .secret && chatPrivacy != .secret
            ? PrivacyLevel.personal : explicit
        return sensitivityRank(capped)
            >= sensitivityRank(chatPrivacy)
            ? capped : chatPrivacy
    }

    /// RONDE159: ruang recall per label untuk teks sukses,
    /// agar user tahu memori bisa dibaca di chat mana.
    static func recallScope159(_ label: PrivacyLevel)
        -> String {
        switch label {
        case .publicMode:
            return "label public, bisa di-recall di chat "
                + "public/personal/secret"
        case .personal:
            return "label personal, bisa di-recall di chat "
                + "personal/secret (tidak di public)"
        case .secret:
            return "label secret, hanya dibaca lokal di "
                + "chat secret (tidak dikirim ke model/"
                + "gateway)"
        }
    }

    static func search(items: [MemoryItem], query: String,
                       category: MemoryCategory? = nil,
                       maxSensitivityRank: Int = 2) -> [MemoryItem] {
        // Ronde 29 (A3): sensitivity.rank <= rank izin rute.
        let permitted = items.filter {
            sensitivityRank($0.sensitivity) <= maxSensitivityRank
        }
        let filtered = category == nil ? permitted
            : permitted.filter { $0.category == category }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return filtered.sorted {
                if $0.pinned != $1.pinned { return $0.pinned && !$1.pinned }
                return $0.updatedAt > $1.updatedAt
            }
        }
        let qTokens = tokenize(trimmed)
        let lowerQ = trimmed.lowercased()

        let scored: [(MemoryItem, Double)] = filtered.compactMap { item in
            var score: Double = 0
            if item.content.lowercased().contains(lowerQ) {
                score += 6.0
            }
            let itemTokens = cachedTokens(for: item)
            let overlap = qTokens.intersection(itemTokens).count
            score += Double(overlap) * 2.0
            if item.category.label.lowercased().contains(lowerQ) {
                score += 1.5
            }
            guard score > 0 else { return nil }
            if item.pinned { score += 1.5 }
            return (item, score)
        }
        return scored.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.updatedAt > $1.0.updatedAt
        }.map(\.0)
    }

    /// Pilih & rakit memori relevan untuk disuntikkan ke system prompt sesuai Privacy Gate dan batas karakter.
    static func assemblePromptBlock(
        items: [MemoryItem],
        recentUserQuery: String,
        chatPrivacy: PrivacyLevel,
        isSendingToFreeGateway: Bool,
        isZeroRetentionFree: Bool,
        maxChars: Int,
        canHandleSecretChat: Bool = false
    ) -> (block: String, usedCount: Int) {
        guard !items.isEmpty, maxChars > 40 else { return ("", 0) }

        // Gate privasi keras pada injeksi memori:
        // Memori berlabel .secret TIDAK PERNAH dikirim ke gateway gratis!
        let eligible = items.filter { mem in
            // Ronde156 otorisasi terpusat; label tidak diturunkan.
            // RONDE166: personal boleh di chat public rute
            // custom (bukan gateway gratis); secret tetap gate.
            let entitled166 = PrivacyRecallAuthorization156.allows(
                chatPrivacy: chatPrivacy, sensitivity: mem.sensitivity,
                canHandleSecretChat: canHandleSecretChat)
                || (chatPrivacy == .publicMode
                    && mem.sensitivity == .personal
                    && !isSendingToFreeGateway)
            guard entitled166 else { return false }
            if mem.sensitivity == .secret && isSendingToFreeGateway {
                return false
            }
            _ = isZeroRetentionFree
            return true
        }
        guard !eligible.isEmpty else { return ("", 0) }

        let qTokens = tokenize(recentUserQuery)
        let ranked = eligible.sorted { a, b in
            let scoreA = relevanceScore(a, queryTokens: qTokens)
            let scoreB = relevanceScore(b, queryTokens: qTokens)
            if abs(scoreA - scoreB) > 0.01 { return scoreA > scoreB }
            return a.updatedAt > b.updatedAt
        }

        var lines: [String] = []
        var usedChars = 0
        let cap = max(maxChars, 120)

        for item in ranked {
            let pinTag = item.pinned ? "📌 " : ""
            let line = "- [\(item.category.label)] \(pinTag)\(item.content)"
            if usedChars + line.count + 1 > cap {
                if lines.isEmpty {
                    lines.append(String(line.prefix(cap)))
                }
                break
            }
            lines.append(line)
            usedChars += line.count + 1
        }

        guard !lines.isEmpty else { return ("", 0) }
        let header = "\n\n=== MEMORI JANGKA PANJANG USER (\(lines.count) relevan) ===\n"
        return (header + lines.joined(separator: "\n"), lines.count)
    }

    private static func relevanceScore(_ item: MemoryItem, queryTokens: Set<String>) -> Double {
        var s: Double = 0
        if item.pinned { s += 10.0 }
        if item.category == .preference { s += 4.0 }
        if !queryTokens.isEmpty {
            let memTokens = cachedTokens(for: item)
            let hits = queryTokens.intersection(memTokens).count
            s += Double(hits) * 3.5
        }
        return s
    }

    /// Impor memori dari teks Markdown (MEMORY.md / USER.md / catatan bebas) dengan saring pola secret & deduplikasi.
    static func importMarkdown(
        _ markdown: String,
        sourceName: String = "markdown",
        redactSecrets: Bool = true,
        existing: [MemoryItem]
    ) -> (added: [MemoryItem], skippedDuplicates: Int, secretsFiltered: Int,
          skippedOverLimit: Int) {
        // RONDE58_MEMORY_IMPORT_CAPS: pintu impor dulu tanpa cap —
        // file 8 MB baris pendek = orde juta item, encode save
        // raksasa lalu requireAll menolak selamanya (state beracun,
        // klaim sukses tetap tampil). Cap: total maks 2.000 (sama
        // jalur agent RONDE54), per item maks 16 KB, label sumber
        // maks 128 byte (diulang di sourceRef tiap item).
        let maxAdded58 = max(0, 2_000 - existing.count)
        let source58 = String(sourceName.prefix(128))
        var currentCategory: MemoryCategory = .fact
        var existingNormalized = Set(existing.map { normalizeKey($0.content) })
        var added: [MemoryItem] = []
        var skipped = 0
        var secretHits = 0
        var overLimit58 = 0

        let rawLines = markdown.components(separatedBy: .newlines)
        // Ronde 32: scan utuh multi-baris SEBELUM per-baris; blok
        // PEM/seed dibuang (redact) atau ditandai .secret.
        let multilineSecretLines =
            PrivacyGate.multilineSecretLineIndices(lines: rawLines)
        var countedMultilineBlocks = Set<Int>()
        for (idx, raw) in rawLines.enumerated() {
            let isMultilineSecret = multilineSecretLines.contains(idx)
            if isMultilineSecret {
                if countedMultilineBlocks.insert(idx).inserted {
                    secretHits += 1
                }
                if redactSecrets { continue }
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "---" || trimmed.hasPrefix("```") { continue }

            // Deteksi heading kategori
            if trimmed.hasPrefix("#") {
                let heading = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased()
                if heading.contains("prefer") || heading.contains("aturan") || heading.contains("gaya") || heading.contains("soul") {
                    currentCategory = .preference
                } else if heading.contains("orang") || heading.contains("user") || heading.contains("kontak") || heading.contains("relasi") || heading.contains("people") {
                    currentCategory = .person
                } else if heading.contains("proyek") || heading.contains("project") || heading.contains("repo") || heading.contains("kerja") {
                    currentCategory = .project
                } else if heading.contains("episode") || heading.contains("log") || heading.contains("riwayat") || heading.contains("sesi") {
                    currentCategory = .episode
                } else {
                    currentCategory = .fact
                }
                continue
            }

            // Bersihkan bullet markdown
            var content = trimmed
            for prefix in ["- [x] ", "- [ ] ", "- ", "* ", "• "] where content.hasPrefix(prefix) {
                content = String(content.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            if let numRange = content.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                content = String(content[numRange.upperBound...])
            }
            guard content.count >= 4 else { continue }

            let detected = PrivacyGate.detectSecrets(in: content)
            var sensitivity: PrivacyLevel =
                isMultilineSecret ? .secret : .personal
            // Ronde156 label ekspor dipertahankan round-trip.
            if content.hasPrefix("[PIN] ") {
                content = String(content.dropFirst(6))
            }
            for (tag156, level156) in [("[PUBLIC] ", PrivacyLevel.publicMode),
                                       ("[PERSONAL] ", .personal),
                                       ("[SECRET] ", .secret)] {
                if content.hasPrefix(tag156) {
                    // Label impor tidak menurunkan deteksi secret.
                    if sensitivityRank(level156) > sensitivityRank(sensitivity) {
                        sensitivity = level156
                    }
                    content = String(content.dropFirst(tag156.count))
                    break
                }
            }
            if !detected.isEmpty {
                secretHits += 1
                if redactSecrets {
                    let (redacted, _) = PrivacyGate.redactLine(content)
                    if redacted.hasPrefix("[DILEWATI:") {
                        continue
                    }
                    content = redacted
                } else {
                    // Bila user tidak menyensor, kunci keras ke level .secret agar tidak pernah bocor ke cloud gratis!
                    sensitivity = .secret
                }
            }

            // RONDE58_MEMORY_IMPORT_CAPS: kelebihan kuota/ukuran
            // di-skip + dihitung terang, bukan dimasukkan lalu
            // gagal persist diam-diam.
            guard content.utf8.count <= 16_384,
                  added.count < maxAdded58 else {
                overLimit58 += 1
                continue
            }
            let key = normalizeKey(content)
            if existingNormalized.contains(key) {
                skipped += 1
                continue
            }
            existingNormalized.insert(key)

            added.append(MemoryItem(
                category: currentCategory,
                content: content,
                sensitivity: sensitivity,
                pinned: currentCategory == .preference,
                sourceRef: "\(source58)#L\(idx + 1)"
            ))
        }
        return (added, skipped, secretHits, overLimit58)
    }

    static func exportMarkdown(items: [MemoryItem]) -> String {
        var out = "# Memori bays.Ai\n_Diekspor: \(ISO8601DateFormatter().string(from: Date()))_\n\n"
        for cat in MemoryCategory.allCases {
            let group = items.filter { $0.category == cat }
            guard !group.isEmpty else { continue }
            out += "## \(cat.label)\n"
            for m in group {
                let pin = m.pinned ? "[PIN] " : ""
                let sens = "[\(m.sensitivity.rawValue.uppercased())] "
                out += "- \(pin)\(sens)\(m.content)\n"
            }
            out += "\n"
        }
        return out
    }

    private static func normalizeKey(_ s: String) -> String {
        s.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
