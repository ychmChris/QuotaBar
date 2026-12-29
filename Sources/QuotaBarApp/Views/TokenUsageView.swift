import SwiftUI
import QuotaCore

private enum TokenRankingTab: String, CaseIterable, Identifiable {
    case projects
    case models

    var id: String { rawValue }

    func title(in lang: ResolvedLanguage) -> String {
        switch self {
        case .projects: L10n.text("按项目", en: "Projects", language: lang)
        case .models: L10n.text("按模型", en: "Models", language: lang)
        }
    }
}

struct TokenUsageView: View {
    let report: TokenUsageReport
    let now: Date
    let lang: ResolvedLanguage
    let isScanning: Bool
    let onBack: () -> Void
    let onRefresh: () -> Void

    @State private var selectedRange: TokenStatsRange = .today
    @State private var rankingTab: TokenRankingTab = .projects
    @State private var hoveredDayKey: String?

    private var activeSummary: TokenRangeSummary {
        report.summary(for: selectedRange)
    }

    private var activeBreakdown: TokenUsageBreakdown {
        activeSummary.breakdown
    }

    private var activeSessionCount: Int {
        activeSummary.sessionCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header navigation row
            HStack(spacing: 6) {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L10n.text("返回额度", en: "Quotas", language: lang))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Text(L10n.text("Codex Token 消耗统计", en: "Codex Token Usage", language: lang))
                    .font(.system(size: 12, weight: .semibold))

                Spacer()

                Button(action: onRefresh) {
                    ZStack {
                        if isScanning {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isScanning)
                .help(L10n.text("重新扫描本地会话日志", en: "Rescan local session logs", language: lang))
            }

            // Time range picker
            Picker("", selection: $selectedRange) {
                ForEach(TokenStatsRange.allCases) { range in
                    Text(range.title(in: lang)).tag(range)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            if report.allTime.totalTokens == 0 && !isScanning {
                emptyStateCard
            } else {
                heroSummaryCard
                dailyChartCard
                if !activeSummary.byProject.isEmpty || !activeSummary.byModel.isEmpty {
                    rankingBreakdownCard
                }
                if !report.recentSessions.isEmpty {
                    recentSessionsCard
                }
            }
        }
    }

    // MARK: - Hero Summary, API Equivalent Value & Breakdown Card

    private var heroSummaryCard: some View {
        let summary = activeSummary
        let bd = summary.breakdown
        let total = max(bd.totalTokens, 0)
        let uncached = bd.uncachedInputTokens
        let cached = bd.effectiveCachedInputTokens
        let output = bd.outputTokens
        let denom = max(1, uncached + cached + output)
        let costText = CodexModelPricing.formatUSD(summary.estimatedAPICostUSD)
        let savingsText = CodexModelPricing.formatUSD(summary.estimatedCacheSavingsUSD)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(TimeFormatting.compactTokenCount(total, language: lang))
                            .font(.system(size: 25, weight: .bold, design: .monospaced))
                            .foregroundStyle(.primary)
                        Text("tokens")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 6) {
                        Text(L10n.text("\(activeSessionCount) 个会话", en: "\(activeSessionCount) sessions", language: lang))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)

                        if bd.inputTokens > 0 {
                            let hitPct = Int(bd.cacheHitRatePercent.rounded())
                            Text("·")
                                .foregroundStyle(.quaternary)
                            Text(L10n.text("缓存命中 \(hitPct)%", en: "\(hitPct)% cached", language: lang))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.teal)
                        }
                    }
                }

                Spacer()

                if total > 0 {
                    VStack(alignment: .trailing, spacing: 3) {
                        HStack(spacing: 3) {
                            Image(systemName: "dollarsign.circle.fill")
                                .font(.system(size: 10))
                            Text(L10n.text("折合 \(costText)", en: "≈ \(costText) API", language: lang))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.green.opacity(0.16)))
                        .foregroundStyle(.green)

                        if summary.estimatedCacheSavingsUSD >= 0.05 {
                            Text(L10n.text("缓存省 \(savingsText)", en: "Saved \(savingsText)", language: lang))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .help(L10n.text(
                        "按 OpenAI 公开 API 单价（含 Prompt Cache 折扣）估算等效 API 费用，仅供参考。",
                        en: "Estimated API equivalent value at published OpenAI API rates (including prompt-cache discounts), for reference only.",
                        language: lang
                    ))
                }
            }

            // Proportional stacked breakdown bar
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let uncachedW = total > 0 ? w * CGFloat(uncached) / CGFloat(denom) : 0
                let cachedW = total > 0 ? w * CGFloat(cached) / CGFloat(denom) : 0
                let outputW = total > 0 ? max(0, w - uncachedW - cachedW) : 0

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    if total > 0 {
                        HStack(spacing: 1) {
                            if uncachedW > 0.5 {
                                Rectangle().fill(Color.blue.gradient).frame(width: uncachedW)
                            }
                            if cachedW > 0.5 {
                                Rectangle().fill(Color.teal.gradient).frame(width: cachedW)
                            }
                            if outputW > 0.5 {
                                Rectangle().fill(Color.purple.gradient).frame(width: outputW)
                            }
                        }
                        .clipShape(Capsule())
                    }
                }
            }
            .frame(height: 7)

            // 3 compact breakdown tiles
            HStack(spacing: 6) {
                metricTile(
                    color: .blue,
                    label: L10n.text("新输入", en: "Uncached In", language: lang),
                    value: TimeFormatting.compactTokenCount(uncached, language: lang),
                    sublabel: nil
                )
                metricTile(
                    color: .teal,
                    label: L10n.text("缓存命中", en: "Cached In", language: lang),
                    value: TimeFormatting.compactTokenCount(cached, language: lang),
                    sublabel: nil
                )
                metricTile(
                    color: .purple,
                    label: L10n.text("输出", en: "Output", language: lang),
                    value: TimeFormatting.compactTokenCount(output, language: lang),
                    sublabel: bd.reasoningOutputTokens > 0
                        ? L10n.text(
                            "含推理 \(TimeFormatting.compactTokenCount(bd.reasoningOutputTokens, language: .zhHans))",
                            en: "incl. \(TimeFormatting.compactTokenCount(bd.reasoningOutputTokens, language: .en)) rsn",
                            language: lang
                        )
                        : nil
                )
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func metricTile(color: Color, label: String, value: String, sublabel: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle()
                    .fill(color)
                    .frame(width: 5.5, height: 5.5)
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
            if let sublabel {
                Text(sublabel)
                    .font(.system(size: 8.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    // MARK: - 7-Day Daily Bar Chart Card

    private var dailyChartCard: some View {
        let days = report.dailyLast7Days
        let maxTotal = max(1, days.map(\.breakdown.totalTokens).max() ?? 1)
        let hoveredDay = hoveredDayKey.flatMap { key in days.first(where: { $0.dayKey == key }) }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.text("近 7 天每日消耗", en: "Last 7 Days", language: lang))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                if let hovered = hoveredDay {
                    Text("\(shortDateString(hovered.date)) · \(TimeFormatting.compactTokenCount(hovered.breakdown.totalTokens, language: lang))")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.blue)
                } else {
                    Text(L10n.text(
                        "峰值 \(TimeFormatting.compactTokenCount(days.map(\.breakdown.totalTokens).max() ?? 0, language: .zhHans))",
                        en: "Peak \(TimeFormatting.compactTokenCount(days.map(\.breakdown.totalTokens).max() ?? 0, language: .en))",
                        language: lang
                    ))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(days.enumerated()), id: \.element.id) { idx, day in
                    let isToday = idx == days.count - 1
                    let isHovered = hoveredDayKey == day.dayKey
                    let ratio = CGFloat(day.breakdown.totalTokens) / CGFloat(maxTotal)
                    let barHeight = day.breakdown.totalTokens > 0 ? max(5, ratio * 50) : 3

                    VStack(spacing: 4) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(
                                day.breakdown.totalTokens == 0
                                    ? AnyShapeStyle(Color.primary.opacity(0.10))
                                    : (isToday || isHovered
                                       ? AnyShapeStyle(Color.blue.gradient)
                                       : AnyShapeStyle(Color.teal.opacity(0.68)))
                            )
                            .frame(height: barHeight)

                        Text(weekdayLabel(for: day.date, isToday: isToday))
                            .font(.system(size: 9.5, weight: isToday ? .semibold : .regular))
                            .foregroundStyle(isToday ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 68)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside {
                            hoveredDayKey = day.dayKey
                        } else if hoveredDayKey == day.dayKey {
                            hoveredDayKey = nil
                        }
                    }
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Project & Model Distribution Ranking Card

    private var rankingBreakdownCard: some View {
        let summary = activeSummary
        let rangeTotal = max(1, summary.breakdown.totalTokens)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.text("消耗分布排行", en: "Usage Breakdown", language: lang))
                    .font(.system(size: 11.5, weight: .semibold))

                Spacer()

                Picker("", selection: $rankingTab) {
                    ForEach(TokenRankingTab.allCases) { tab in
                        Text(tab.title(in: lang)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 124)
            }

            if rankingTab == .projects {
                let topProjects = Array(summary.byProject.prefix(5))
                let maxProjectTokens = max(1, topProjects.first?.breakdown.totalTokens ?? 1)
                VStack(spacing: 7) {
                    ForEach(topProjects) { item in
                        let sharePct = Int((Double(item.breakdown.totalTokens) / Double(rangeTotal) * 100).rounded())
                        rankingBarRow(
                            icon: "folder.fill",
                            title: item.projectName,
                            subtitle: L10n.text("\(item.sessionCount) 会话", en: "\(item.sessionCount) sess", language: lang),
                            tokens: item.breakdown.totalTokens,
                            sharePercent: sharePct,
                            costUSD: item.estimatedAPICostUSD,
                            barRatio: CGFloat(item.breakdown.totalTokens) / CGFloat(maxProjectTokens),
                            barColor: .blue
                        )
                    }
                }
            } else {
                let topModels = Array(summary.byModel.prefix(5))
                let maxModelTokens = max(1, topModels.first?.breakdown.totalTokens ?? 1)
                VStack(spacing: 7) {
                    ForEach(topModels) { item in
                        let sharePct = Int((Double(item.breakdown.totalTokens) / Double(rangeTotal) * 100).rounded())
                        let hitPct = Int(item.breakdown.cacheHitRatePercent.rounded())
                        rankingBarRow(
                            icon: "cpu",
                            title: item.modelName,
                            subtitle: item.breakdown.inputTokens > 0
                                ? L10n.text("缓存 \(hitPct)%", en: "\(hitPct)% cache", language: lang)
                                : nil,
                            tokens: item.breakdown.totalTokens,
                            sharePercent: sharePct,
                            costUSD: item.estimatedAPICostUSD,
                            barRatio: CGFloat(item.breakdown.totalTokens) / CGFloat(maxModelTokens),
                            barColor: .purple
                        )
                    }
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func rankingBarRow(
        icon: String,
        title: String,
        subtitle: String?,
        tokens: Int,
        sharePercent: Int,
        costUSD: Double,
        barRatio: CGFloat,
        barColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 9.5))
                    .foregroundStyle(barColor.opacity(0.85))

                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(TimeFormatting.compactTokenCount(tokens, language: lang))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))

                Text("\(sharePercent)%")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .trailing)

                Text(CodexModelPricing.formatUSD(costUSD))
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.green)
                    .frame(width: 38, alignment: .trailing)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.07))
                    Capsule()
                        .fill(barColor.gradient)
                        .frame(width: max(4, geo.size.width * min(1, max(0, barRatio))))
                }
            }
            .frame(height: 4)
        }
    }

    // MARK: - Recent Sessions Card

    private var recentSessionsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L10n.text("最近会话", en: "Recent Sessions", language: lang))
                .font(.system(size: 11.5, weight: .semibold))

            VStack(spacing: 6) {
                ForEach(report.recentSessions.prefix(4)) { session in
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(session.projectName ?? L10n.text("Codex 会话", en: "Codex Session", language: lang))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                if let model = session.modelName, !model.isEmpty {
                                    Text(model)
                                        .font(.system(size: 9, design: .monospaced))
                                        .padding(.horizontal, 4.5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Text(TimeFormatting.relativeUpdatedString(for: session.lastActiveAt, now: now, language: lang))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(TimeFormatting.compactTokenCount(session.breakdown.totalTokens, language: lang))
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                Text(CodexModelPricing.formatUSD(session.estimatedAPICostUSD))
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.green)
                            }
                            Text(L10n.text(
                                "入 \(TimeFormatting.compactTokenCount(session.breakdown.inputTokens, language: .zhHans)) · 出 \(TimeFormatting.compactTokenCount(session.breakdown.outputTokens, language: .zhHans))",
                                en: "In \(TimeFormatting.compactTokenCount(session.breakdown.inputTokens, language: .en)) · Out \(TimeFormatting.compactTokenCount(session.breakdown.outputTokens, language: .en))",
                                language: lang
                            ))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var emptyStateCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.bar.xaxis")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(L10n.text("暂未发现本地 Codex 会话日志", en: "No local Codex session logs found", language: lang))
                .font(.callout.weight(.medium))
            Text(L10n.text(
                "使用 Codex 桌面端或 CLI 对话后，会自动统计 ~/.codex/sessions 下的真实 Token 消耗。",
                en: "QuotaBar aggregates token usage automatically from ~/.codex/sessions once you run Codex.",
                language: lang
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    // MARK: - Formatting Helpers

    private func weekdayLabel(for date: Date, isToday: Bool) -> String {
        if isToday {
            return L10n.text("今", en: "Now", language: lang)
        }
        let weekday = Calendar.current.component(.weekday, from: date)
        if lang == .zhHans {
            let names = ["", "日", "一", "二", "三", "四", "五", "六"]
            return names[max(1, min(7, weekday))]
        }
        let enNames = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return enNames[max(1, min(7, weekday))]
    }

    private func shortDateString(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd"
        return fmt.string(from: date)
    }
}
