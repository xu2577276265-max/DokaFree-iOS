import Foundation

enum PhotoScene: String, CaseIterable, Sendable {
    case portrait = "人像"
    case landscape = "风景"
    case food = "美食"
    case night = "夜景"
    case unknown = "未确定"

    var icon: String {
        switch self {
        case .portrait: return "person.crop.rectangle"
        case .landscape: return "mountain.2"
        case .food: return "fork.knife"
        case .night: return "moon.stars"
        case .unknown: return "viewfinder"
        }
    }
}

struct PhotoInsights: Equatable, Sendable {
    enum Aesthetics: Equatable, Sendable {
        case score(Int)
        case needsIOS18
        case unavailable

        // VNImageAestheticsScoresObservation.overallScore is in [-1, 1].
        static func fromVision(_ score: Float?) -> Self {
            guard let score, score.isFinite else { return .unavailable }
            return .score(Int(((min(1, max(-1, score)) + 1) * 50).rounded()))
        }
    }

    let aesthetics: Aesthetics
    let scene: PhotoScene
    /// An empty list means that the request succeeded without finding any matches.
    /// nil indicates that the corresponding request could not run.
    let tags: [String]?
    let text: String?
    /// True only when a failed model self-check forced a pixel-based estimate.
    /// The UI must never present this score or these features as Vision output.
    var usesImageFeatures = false
}

enum VisionSelfCheck {
    static func needsControl(_ labels: [PhotoLabel]) -> Bool {
        let top = labels.prefix(3).map(\.confidence)
        guard top.count == 3, let best = top.max(), let weakest = top.min() else { return false }
        return best < 0.75 && best - weakest < 0.06
    }

    /// A tie or a low aesthetic score alone is not a reason to discard a result.
    /// Compare against an unrelated control generated locally. The independent
    /// score and the top labels *and* their confidence values must all agree.
    static func repeatsControl(_ labels: [PhotoLabel], _ score: PhotoInsights.Aesthetics,
                               control: [PhotoLabel], controlScore: PhotoInsights.Aesthetics) -> Bool {
        guard case .score = score, score == controlScore,
              labels.count >= 5, control.count >= 5 else { return false }
        // Observations with tied scores can trade places. Resizing and JPEG
        // decoding can perturb a broken output by a fraction of a percentage
        // point. Compare the same labels, allowing sub-percent drift.
        let lhs = labels.prefix(5).sorted { $0.name < $1.name }
        let rhs = control.prefix(5).sorted { $0.name < $1.name }
        return zip(lhs, rhs).allSatisfy { pair in
            pair.0.name == pair.1.name && abs(pair.0.confidence - pair.1.confidence) < 0.008
        }
    }
}

struct PhotoLabel: Equatable, Sendable {
    let name: String
    let confidence: Float

    init(_ identifier: String, confidence: Float) {
        name = identifier.lowercased()
            .split(whereSeparator: { $0 == "_" || $0 == "-" || $0.isWhitespace })
            .joined(separator: " ")
        self.confidence = confidence
    }
}

/// Combines Vision's independent labels with face area and the original image's
/// brightness. Do not use the selected film or photographer to predict the scene.
enum PhotoSceneClassifier {
    private static let portrait: Set<String> = [
        "portrait", "selfie", "face", "human face", "person", "people", "baby", "child"
    ]
    private static let food: Set<String> = [
        "food", "dish", "meal", "cuisine", "breakfast", "lunch", "dinner", "brunch",
        "beverage", "drink", "coffee", "tea", "fruit", "vegetable", "salad", "pizza",
        "espresso", "coffee cup", "cappuccino", "coffee mug", "latte", "hot drink",
        "dessert", "cake", "bread", "ice cream", "cookie", "pastry", "sushi", "seafood",
        "sandwich", "hamburger", "burger", "meat", "noodles", "pasta", "soup", "rice"
    ]
    private static let landscape: Set<String> = [
        "landscape", "scenery", "nature", "mountain", "mountain range", "sky", "cloud",
        "beach", "sea", "ocean", "lake", "river", "forest", "waterfall", "valley", "desert",
        "horizon", "sunset", "sunrise", "coast", "cityscape", "skyline", "field", "glacier",
        "hill", "countryside", "park", "outdoor", "outdoors", "water", "snow", "tree"
    ]
    private static let night: Set<String> = [
        "night", "nighttime", "night time", "night sky", "nightlife", "night scene",
        "moon", "milky way", "starry sky", "fireworks", "aurora", "neon light"
    ]
    private static let lights: Set<String> = [
        "city", "cityscape", "skyline", "street", "street light", "neon", "skyscraper",
        "traffic light", "lighting", "dusk", "twilight", "building", "bridge"
    ]
    private static let containers: Set<String> = ["cup", "mug", "bowl", "plate", "saucer"]
    private static let utensils: Set<String> = ["fork", "spoon", "knife", "chopsticks"]

    static func classify(_ labels: [PhotoLabel], largestFaceArea: Double,
                         brightness: Double?) -> PhotoScene {
        // A face occupying at least 1.5% of the frame outweighs scenery.
        // Small passers-by in a landscape should not trigger the portrait preset.
        if largestFaceArea >= 0.015 { return .portrait }
        func strongest(_ keywords: Set<String>) -> Float {
            labels.lazy.filter { keywords.contains($0.name) && $0.confidence.isFinite }
                .map(\.confidence).max() ?? 0
        }
        let people = strongest(portrait)
        let meal = strongest(food)
        let outdoors = strongest(landscape)
        // Skylights, moon motifs and a blue daytime sky can all elicit a night
        // label. Don't let one such label override a brightly lit scene.
        let nightScore: Float = (brightness ?? 0) > 0.48 ? 0 : strongest(night)
        if meal >= 0.35 && meal >= people && meal >= nightScore { return .food }
        // A cup by itself could be an empty product shot. Require independent
        // evidence of a place setting before suggesting food photography.
        if strongest(containers) >= 0.65 && strongest(utensils) >= 0.6 &&
            strongest(["tableware", "cutlery", "utensil"]) >= 0.65 && people < 0.5 {
            return .food
        }
        if people >= 0.5 && (largestFaceArea >= 0.004 || people > max(outdoors, nightScore)) {
            return .portrait
        }
        if nightScore >= 0.35 { return .night }
        if let brightness, brightness < 0.32, strongest(lights) >= 0.45 { return .night }
        if outdoors >= 0.3 { return .landscape }
        if largestFaceArea >= 0.004 { return .portrait }
        // Darkness alone is also consistent with a covered lens or a dark interior.
        return .unknown
    }

    private static let names = [
        "outdoor": "户外", "indoors": "室内", "indoor": "室内", "land": "陆地",
        "tableware": "餐具", "utensil": "餐具", "cutlery": "餐具", "spoon": "勺子",
        "fork": "叉子", "knife": "餐刀", "chopsticks": "筷子", "structure": "构筑物",
        "skyscraper": "高楼", "cloudy": "多云", "wood processed": "木材", "liquid": "液体",
        "person": "人物", "people": "人物", "human face": "人脸", "face": "人脸",
        "adult": "人物", "art": "艺术品", "decoration": "装饰", "flag": "旗帜",
        "portrait": "人像", "selfie": "自拍", "hair": "头发", "glasses": "眼镜",
        "hat": "帽子", "clothing": "衣物", "baby": "婴儿", "child": "儿童",
        "food": "食物", "drink": "饮品", "beverage": "饮品", "bread": "面包",
        "coffee": "咖啡", "fruit": "水果", "tea": "茶", "dish": "菜肴", "cake": "蛋糕",
        "espresso": "浓缩咖啡", "coffee cup": "咖啡杯", "coffee mug": "咖啡杯", "mug": "马克杯",
        "cappuccino": "卡布奇诺", "latte": "拿铁", "hot drink": "热饮", "saucer": "杯碟",
        "dessert": "甜品", "meal": "餐点", "pizza": "披萨", "salad": "沙拉", "plate": "餐盘",
        "bowl": "碗", "rice": "米饭", "noodles": "面条", "vegetable": "蔬菜", "cup": "杯子",
        "night": "夜晚", "night sky": "夜空", "moon": "月亮", "neon": "霓虹灯",
        "light": "灯光", "street": "街道", "city": "城市", "cityscape": "城市风光",
        "building": "建筑", "architecture": "建筑", "tower": "塔", "bridge": "桥",
        "street light": "路灯", "car": "汽车", "road": "道路", "vehicle": "车辆",
        "mountain": "山", "lake": "湖", "river": "河流", "water": "水面", "nature": "自然",
        "sea": "海", "ocean": "海", "beach": "海滩", "coast": "海岸", "sky": "天空",
        "cloud": "云", "sunset": "日落", "sunrise": "日出", "sun": "太阳", "snow": "雪",
        "grass": "草地", "landscape": "风光", "plant": "植物", "tree": "树", "forest": "森林",
        "flower": "花", "animal": "动物", "dog": "狗", "cat": "猫", "bird": "鸟",
        "sign": "标识", "text": "文字", "book": "书", "document": "文档", "table": "桌子"
    ]

    static func tags(for labels: [PhotoLabel]) -> [String] {
        var seen = Set<String>()
        let ranked = labels.filter { $0.confidence.isFinite && $0.confidence >= 0.25 }
            .sorted { $0.confidence > $1.confidence }
        var tags: [String] = []
        for label in ranked where !label.name.isEmpty {
            let tag = names[label.name] ?? label.name.capitalized
            if seen.insert(tag).inserted { tags.append(tag) }
            if tags.count == 6 { break }
        }
        return tags
    }
}
