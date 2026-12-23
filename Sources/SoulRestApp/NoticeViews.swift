import SwiftUI
import SoulRestCore

struct DueNoticeView: View {
    @ObservedObject var model: SoulRestModel

    var body: some View {
        let restMinutes = model.report?.settings.restMinutes ?? 5
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                AppMark(size: 18)
                Text("灵魂小憩 · 该休息了")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    model.dismissDueNotice()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("关闭")
            }
            Text("这一轮专注结束了")
                .font(.system(size: 18, weight: .semibold))
                .padding(.top, 8)
            Text("起身走走，看看远处。把目光从屏幕上移开一会儿。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button {
                    model.control(ServiceInfo.actionStartBreak)
                } label: {
                    Text("休息 \(restMinutes) 分钟")
                }
                .buttonStyle(SoulButtonStyle(kind: .primary, height: 34))
                Button {
                    model.control(ServiceInfo.actionSnooze)
                } label: {
                    Text("稍后 5 分钟")
                }
                .buttonStyle(SoulButtonStyle(kind: .secondary, height: 34))
            }
            .padding(.top, 10)
        }
        .padding(14)
        .frame(width: 356, height: 168, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct CompactRestNoticeView: View {
    @ObservedObject var model: SoulRestModel

    var body: some View {
        let report = model.report
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                AppMark(size: 18)
                Text("灵魂小憩 · 正在休息")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Formatters.clock(report?.remainingMs ?? 0))
                    .font(.system(size: 42, weight: .semibold))
                    .monospacedDigit()
                Text("起身走走，看看远处")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.top, 3)
            ProgressBar(progress: progressFraction(report), tint: SoulPalette.accent)
                .padding(.top, 8)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button {
                    model.control(ServiceInfo.actionFinishBreak)
                } label: {
                    Text("完成休息")
                }
                .buttonStyle(SoulButtonStyle(kind: .primary, height: 34))
                Button {
                    model.control(ServiceInfo.actionSkipBreak)
                } label: {
                    Text("跳过本次")
                }
                .buttonStyle(SoulButtonStyle(kind: .secondary, height: 34))
            }
            .padding(.top, 10)
        }
        .padding(14)
        .frame(width: 356, height: 168, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func progressFraction(_ report: StatusReport?) -> Double {
        guard let report, report.cycleMs > 0 else { return 0 }
        let value = Double(report.cycleMs - report.remainingMs) / Double(report.cycleMs)
        return min(1, max(0, value))
    }
}
