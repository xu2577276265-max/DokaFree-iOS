"""Documentation check only. Read public App Store metadata, never photos or app bundles."""
from html import unescape
from urllib.parse import urlencode
from urllib.request import Request, urlopen
import json
import re


def public_text(url):
    request = Request(url, headers={"User-Agent": "CameraGuide-LinkChecker/1.0",
                                    "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.5"})
    try:
        with urlopen(request, timeout=15) as reply:
            return reply.read(4_000_000).decode("utf8")
    except (OSError, UnicodeError) as err:
        print("Store link check failed", type(err).__name__, getattr(err, "code", ""))
        return ""


def keywords(value):
    # Report only existing feature terms, not the storefront's description,
    # customer reviews, URLs containing tracking parameters or paid assets.
    text = value.lower()
    terms = """Romy Nick Mina Koji Kora Loki Luca Kai Yuki Leo AI摄影师 摄影师 智能构图 构图 取景 引导
    自动变焦 智能变焦 焦距 焦段 变焦 镜头 机位 角度 运镜 透视 距离 圆圈 绿圈 光圈 自动拍摄 自动拍照 自动快门
    手势 快门 倒计时 连拍 姿势 动作 摆姿 pose 表情 姿态 模仿 参考图 模板 同款 跟拍 仿拍 推荐 语音 提示
    后期 直出 调色 修图 精修 修饰 磨皮 肤色 肤质 美颜 五官 瘦脸 美体 美型 修容 补光 光影 光线 光感 氛围 妆容
    虚化 景深 背景 抠图 消除 拍立得 水印 修复 超清 高像素 原图 原片 无损 色彩 色调 白平衡 曝光 影调
    多人 合照 合影 人像 全身 半身 特写 侧脸 正脸 自拍 前置 后置 双摄 相册 编辑 导入 批量
    美食 风景 宠物 静物 街拍 夜景 建筑 婚礼 旅行 文艺 电影 胶片 滤镜 相纸 相框 边框 闪光灯
    视频 实况 LivePhoto Live照片 4K RAW ProRAW HDR 长曝光 复古 焦外 订阅 会员 免费 付费
    离线 云端 本地 网络 评分 美学 OCR 识别 专业 预设 iPad AppleWatch 快捷指令
    portrait composition pose shutter zoom retouch video framing presets offline live""".split()
    return [term for term in terms if term.lower() in text]


def check(region):
    args = urlencode({"term": "Doka", "country": region, "entity": "software", "limit": 15})
    body = public_text("https://itunes.apple.com/search?" + args)
    try:
        entries = json.loads(body)["results"]
    except (KeyError, ValueError):
        entries = []
    found = False
    for item in entries:
        title = item.get("trackName", "")
        if "doka" not in title.lower():
            continue
        print("Store title", region, title, item["trackId"])
        desc = item.get("description", "")
        if not re.search(r"Romy|摄影|相机|拍照|camera|photograph", title + desc, re.I):
            continue
        found = True
        fields = ("artistName", "version", "minimumOsVersion", "currentVersionReleaseDate",
                  "formattedPrice", "trackId", "trackName", "sellerUrl")
        print("Catalog", region, json.dumps({field:item.get(field) for field in fields}, ensure_ascii=False))
        print("Product URL", item.get("trackViewUrl", "").split("?")[0])
        for key in ("description", "releaseNotes"):
            value = item.get(key, "")
            print("Terms", region, key, ", ".join(keywords(value)))
            names = sorted(set(re.findall(r"\b[A-Z][a-z]{2,11}\b", value)))
            counts = sorted(set(re.findall(r"\d+[+余多]?[款位个种名档组张套]", value)))
            print("Names and counts", region, names[:50], counts[:35])
    if not found and region == "cn":
        html = public_text("https://apps.apple.com/cn/search?term=doka")
        matches = re.findall(r'(?:href=")([^"]*doka[^"]*/id\d+)', unescape(html), re.I)
        print("Camera listing links", list(dict.fromkeys(matches))[:5])
    return found


if __name__ == "__main__":
    if not check("cn"):
        check("us")
