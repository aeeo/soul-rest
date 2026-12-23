import SwiftUI
import SoulRestCore

struct BreakOverlayView: View {
    @ObservedObject var model: SoulRestModel
    @Environment(\.colorScheme) private var colorScheme

    private let tips = [
        "起身走走，看看远处最舒服的方向。",
        "把肩膀放松下来，慢慢呼吸。",
        "眨眨眼，让视线在房间里停一会儿。",
        "接一杯水，顺便伸个懒腰。",
        "站起来，走两步，再回来也不迟。",
    ]

    var body: some View {
        let report = model.report
        let remaining = report?.remainingMs ?? 0
        let progress = progressFraction(report)
        let tipIndex = abs(report?.today.breaks ?? 0) % tips.count
        ZStack {
            backdrop
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) {
                    AppMark(size: 32)
                    Text("灵魂小憩")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 16)
                VStack(spacing: 0) {
                    Text("现在，是休息时间")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(inkSecondary)
                    Text("把目光移开屏幕")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(ink)
                        .padding(.top, 5)
                    ring(remaining: remaining, progress: progress)
                        .padding(.top, 26)
                    Text(tips[tipIndex])
                        .font(.system(size: 13))
                        .foregroundStyle(inkSecondary)
                        .padding(.top, 18)
                    HStack(spacing: 10) {
                        Button {
                            model.control(ServiceInfo.actionFinishBreak)
                        } label: {
                            Text("完成休息")
                        }
                        .buttonStyle(SoulButtonStyle(kind: .primary, height: 44))
                        .frame(width: 132)
                        Button {
                            model.control(ServiceInfo.actionSkipBreak)
                        } label: {
                            Text("跳过本次")
                        }
                        .buttonStyle(SoulButtonStyle(kind: .secondary, height: 44))
                        .frame(width: 132)
                    }
                    .padding(.top, 22)
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 16)
                Text("慢一点，没关系。")
                    .font(.system(size: 11))
                    .foregroundStyle(inkTertiary)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 48)
            .padding(.top, 36)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
    }

    private func ring(remaining: Int64, progress: CGFloat) -> some View {
        ZStack {
            Circle()
                .stroke(ringTrack, lineWidth: 12)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(SoulPalette.accent, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .fill(cardFill)
                .frame(width: 256, height: 256)
                .overlay(
                    Circle()
                        .stroke(cardBorder, lineWidth: 1)
                )
            VStack(spacing: 6) {
                Text(Formatters.clock(remaining))
                    .font(.system(size: 62, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(ink)
                Text("余下时间")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(inkSecondary)
            }
        }
        .frame(width: 300, height: 300)
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.07),
            radius: 28,
            y: 14
        )
    }

    private func progressFraction(_ report: StatusReport?) -> CGFloat {
        guard let report, report.cycleMs > 0 else { return 0 }
        let value = Double(report.cycleMs - report.remainingMs) / Double(report.cycleMs)
        return CGFloat(min(1, max(0, value)))
    }

    private var backdrop: some View {
        ZStack {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [
                        Color(red: 0.067, green: 0.090, blue: 0.067),
                        Color(red: 0.082, green: 0.129, blue: 0.094),
                        Color(red: 0.055, green: 0.086, blue: 0.071),
                    ]
                    : [
                        Color(red: 0.929, green: 0.949, blue: 0.910),
                        Color(red: 0.863, green: 0.906, blue: 0.835),
                        Color(red: 0.945, green: 0.941, blue: 0.902),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [
                    Color.white.opacity(colorScheme == .dark ? 0.04 : 0.58),
                    Color.clear,
                ],
                center: .top,
                startRadius: 0,
                endRadius: 560
            )
        }
        .ignoresSafeArea()
    }

    private var ink: Color {
        colorScheme == .dark ? Color(white: 0.93) : Color(red: 0.13, green: 0.16, blue: 0.12)
    }

    private var inkSecondary: Color {
        colorScheme == .dark
            ? Color(red: 0.66, green: 0.70, blue: 0.64)
            : Color(red: 0.36, green: 0.42, blue: 0.34)
    }

    private var inkTertiary: Color {
        colorScheme == .dark
            ? Color(red: 0.46, green: 0.52, blue: 0.45)
            : Color(red: 0.52, green: 0.57, blue: 0.50)
    }

    private var ringTrack: Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
    }

    private var cardFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.46)
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.09)
    }
}
