import SwiftUI
import UIKit

/// Place below the working print. Filter selection changes the preview, never
/// the image passed to Vision. The enclosing editor owns the original photo.
struct PhotoAnalysisPanel<Recommendations: View>: View {
    let original: UIImage
    @ViewBuilder var recommendations: (PhotoScene) -> Recommendations

    @State private var report: PhotoInsights?
    @State private var portraitReady = false
    @State private var failed = false
    @State private var retryID = UUID()
    @State private var expanded = false

    private struct RequestID: Hashable {
        let image: ObjectIdentifier
        let retry: UUID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("AI 照片分析")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Label("原片 · 本机", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if report != nil || portraitReady {
                results(report)
            } else if failed {
                HStack {
                    Text("这张照片暂时无法分析")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    retryButton
                }
            } else {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("正在本机分析原片…").font(.subheadline)
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 60)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: RequestID(image: ObjectIdentifier(original), retry: retryID)) {
            report = nil
            portraitReady = false
            failed = false
            expanded = false
            do {
                let result = try await OnDevicePhotoAnalyzer.analyze(original) {
                    if !Task.isCancelled { portraitReady = true }
                }
                try Task.checkCancellation()
                report = result
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    @ViewBuilder private func results(_ partial: PhotoInsights?) -> some View {
        let scene = partial?.scene ?? .portrait
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 28) {
                sceneBlock(scene)
                scoreOrProgress(partial)
            }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 12) {
                sceneBlock(scene)
                scoreOrProgress(partial)
            }
        }
        recommendations(scene)
        if let partial {
            details(partial)
        } else if failed {
            detail("已识别人脸，其余分析暂时不可用")
            retryButton
        } else {
            detail("可以先换胶片，评分和文字识别还在进行中")
        }
    }

    @ViewBuilder private func scoreOrProgress(_ result: PhotoInsights?) -> some View {
        if let result {
            scoreBlock(result.aesthetics, estimated: result.usesImageFeatures)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                detail("美学评分")
                Text(failed ? "暂不可用" : "分析中…").font(.subheadline)
            }
        }
    }

    @ViewBuilder private func details(_ insights: PhotoInsights) -> some View {
        if insights.usesImageFeatures {
            detail("Vision 评分和分类异常，按明暗、细节与轮廓估算。")
                .accessibilityIdentifier("ai.estimate")
        }
        Divider()
        VStack(alignment: .leading, spacing: 7) {
            Text(insights.usesImageFeatures ? "画面特征" : "物体标签").font(.subheadline.weight(.medium))
            if let tags = insights.tags {
                if tags.isEmpty {
                    detail("未发现明显物体")
                } else {
                    Text(tags.joined(separator: "  ·  "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("ai.tags")
                }
            } else {
                detail("本次未能获取标签")
            }
        }
        VStack(alignment: .leading, spacing: 7) {
            Text("文字识别").font(.subheadline.weight(.medium))
            if let text = insights.text {
                if text.isEmpty {
                    detail("未发现文字")
                } else {
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(expanded ? nil : 3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .privacySensitive()
                        .accessibilityIdentifier("ai.ocr")
                    if text.count > 30 || text.split(separator: "\n").count >= 3 {
                        Button(expanded ? "收起" : "展开全文") { expanded.toggle() }
                            .font(.subheadline)
                            .frame(minHeight: 44)
                    }
                }
            } else {
                detail("本次文字识别失败")
            }
        }
        if insights.tags == nil || insights.text == nil || insights.aesthetics == .unavailable {
            retryButton
        }
    }

    private func sceneBlock(_ scene: PhotoScene) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            detail("拍摄场景")
            Label(scene.rawValue, systemImage: scene.icon)
                .font(.title3.weight(.semibold))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ai.scene")
    }

    private func scoreBlock(_ score: PhotoInsights.Aesthetics, estimated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            detail(estimated ? "画面参考分" : "美学评分")
            switch score {
            case .score(let value):
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(value)").monospacedDigit().font(.title3.weight(.semibold))
                    Text("/ 100").font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(value) 分，满分 100")
            case .needsIOS18:
                Text("需 iOS 18 或更新版本").font(.subheadline)
            case .unavailable:
                Text("暂不可用").font(.subheadline)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ai.score")
    }

    private var retryButton: some View {
        Button("重新分析") { retryID = UUID() }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}
