import SwiftUI
import SoulRestCore

struct PanelMainView: View {
    @ObservedObject var model: SoulRestModel
    let onOpenSettings: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            if let report = model.report {
                content(report)
            } else {
                loading
            }
            if let toast = model.toast {
                ToastView(text: toast)
            }
        }
        .frame(width: 356, height: 460)
    }

    private var loading: some View {
        VStack(spacing: 10) {
            AppMark()
            Text("正在读取状态…")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func content(_ report: StatusReport) -> some View {
        let copy = StateCopy(report: report)
        let info = SignalInfo(report: report)
        let meta = metaText(report)
        return VStack(alignment: .leading, spacing: 0) {
            header(copy)
            timer(report, copy: copy, meta: meta)
            signals(info)
            actions(copy)
            Spacer(minLength: 8)
            footer(report)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(_ copy: StateCopy) -> some View {
        HStack(spacing: 10) {
            AppMark()
            VStack(alignment: .leading, spacing: 3) {
                Text("灵魂小憩")
                    .font(.system(size: 15, weight: .semibold))
                HStack(spacing: 4) {
                    StatusDot(tone: copy.tone)
                    Text(copy.statusText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button(action: onOpenSettings) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("设置")
        }
        .padding(.bottom, 12)
    }

    private func timer(
        _ report: StatusReport,
        copy: StateCopy,
        meta: (String, String)
    ) -> some View {
        let progress = progressFraction(report)
        let timeColor: Color
        switch report.phase {
        case .due: timeColor = SoulPalette.attention
        case .idle, .paused: timeColor = .secondary
        default: timeColor = .primary
        }
        let barColor: Color
        switch report.phase {
        case .due: barColor = SoulPalette.attention
        case .idle, .paused: barColor = Color.secondary.opacity(0.55)
        default: barColor = SoulPalette.accent
        }
        return VStack(alignment: .leading, spacing: 0) {
            Text(copy.label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(Formatters.clock(report.remainingMs))
                .font(.system(size: 44, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(timeColor)
                .padding(.top, 2)
            ProgressBar(progress: progress, tint: barColor)
                .padding(.top, 10)
            HStack(spacing: 8) {
                Text(meta.0)
                Spacer(minLength: 8)
                Text(meta.1)
                    .foregroundStyle(.tertiary)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .padding(.top, 8)
        }
        .padding(.bottom, 14)
    }

    private func signals(_ info: SignalInfo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            line
            SignalRow(title: "鼠标", icon: "computermouse", line: info.mouse)
            line
            SignalRow(title: "键盘", icon: "keyboard", line: info.keyboard)
            line
            SignalRow(title: "视频", icon: "play.rectangle", line: info.video)
            line
            if let note = info.note {
                SignalNote(text: note, tone: info.noteTone)
            }
        }
    }

    private var line: some View {
        Rectangle()
            .fill(SoulPalette.line)
            .frame(height: 1)
    }

    private func actions(_ copy: StateCopy) -> some View {
        HStack(spacing: 8) {
            Button {
                model.control(copy.primaryAction)
            } label: {
                Text(copy.primary)
            }
            .buttonStyle(SoulButtonStyle(kind: .primary, height: 40))
            Button {
                model.control(copy.secondaryAction)
            } label: {
                Text(copy.secondary)
            }
            .buttonStyle(SoulButtonStyle(kind: .secondary, height: 40))
        }
        .padding(.top, 12)
    }

    private func footer(_ report: StatusReport) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 3) {
                Text("今日专注")
                Text(Formatters.duration(report.today.focusSeconds))
                    .fontWeight(.semibold)
            }
            Spacer(minLength: 8)
            HStack(spacing: 3) {
                Text("休息")
                Text("\(report.today.breaks)")
                    .fontWeight(.semibold)
                Text("次")
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
    }

    private func progressFraction(_ report: StatusReport) -> Double {
        guard report.cycleMs > 0 else { return 0 }
        let value = Double(report.cycleMs - report.remainingMs) / Double(report.cycleMs)
        return min(1, max(0, value))
    }

    private func metaText(_ report: StatusReport) -> (String, String) {
        let cycle = report.cycleMs
        let remaining = max(0, report.remainingMs)
        let elapsed = cycle > 0 ? max(0, cycle - remaining) / 1000 : 0
        let cycleMinutes = cycle > 0
            ? max(1, Int((Double(cycle) / 60_000.0).rounded()))
            : 0
        if report.phase == .due {
            return ("这一轮专注结束了", "休息 \(report.settings.restMinutes) 分钟再继续")
        }
        if report.phase == .rest {
            return ("把目光移开屏幕", "本轮休息 \(report.settings.restMinutes) 分钟")
        }
        if report.phase == .idle {
            return ("已专注 \(Formatters.duration(elapsed))", "等待回来")
        }
        if report.snoozed {
            return ("已按你的选择稍后", "5 分钟后再次提醒")
        }
        return ("已专注 \(Formatters.duration(elapsed))", "本轮 \(cycleMinutes) 分钟")
    }
}

struct ProgressBar: View {
    let progress: Double
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let fraction = CGFloat(min(max(progress, 0), 1))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(SoulPalette.line)
                Capsule()
                    .fill(tint)
                    .frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 5)
    }
}

private struct SignalRow: View {
    let title: String
    let icon: String
    let line: SignalLine

    var body: some View {
        HStack(spacing: 10) {
            IconTile(systemName: icon, tint: iconTint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(titleColor)
                Text(line.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(detailColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            dot
        }
        .frame(minHeight: 46)
        .opacity(line.mode == .muted ? 0.72 : 1)
    }

    private var iconTint: Color {
        switch line.mode {
        case .active: return SoulPalette.accent
        case .video: return SoulPalette.video
        case .stale, .off, .muted: return .secondary
        }
    }

    private var titleColor: Color {
        switch line.mode {
        case .active, .video: return .primary
        case .stale, .off, .muted: return .secondary
        }
    }

    private var detailColor: Color {
        switch line.mode {
        case .video: return SoulPalette.video
        case .active, .stale, .off, .muted: return .secondary
        }
    }

    @ViewBuilder
    private var dot: some View {
        switch line.mode {
        case .active:
            Circle().fill(SoulPalette.accent.opacity(0.85)).frame(width: 6, height: 6)
        case .video:
            Circle().fill(SoulPalette.video).frame(width: 6, height: 6)
        case .stale:
            Circle().fill(Color.secondary.opacity(0.65)).frame(width: 6, height: 6)
        case .off, .muted:
            Circle()
                .stroke(Color.secondary.opacity(0.55), lineWidth: 1)
                .frame(width: 6, height: 6)
        }
    }
}

private struct SignalNote: View {
    let text: String
    let tone: SignalNoteTone

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tone == .video ? SoulPalette.video : Color.secondary.opacity(0.7))
                .frame(width: 4, height: 4)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }
}

struct PanelSettingsView: View {
    @ObservedObject var model: SoulRestModel
    let onBack: () -> Void

    var body: some View {
        let settings = model.report?.settings ?? Settings()
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                header
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        sectionLabel("提醒节奏")
                        SettingCard {
                            SettingRow(
                                title: "提醒间隔",
                                detail: "连续用屏多久后提醒（下一轮生效）"
                            ) {
                                ValueStepper(
                                    value: "\(settings.workMinutes) 分钟",
                                    onMinus: { model.adjust(.work, by: -1) },
                                    onPlus: { model.adjust(.work, by: 1) }
                                )
                            }
                            SettingDivider()
                            SettingRow(
                                title: "休息时长",
                                detail: "每次休息的倒计时"
                            ) {
                                ValueStepper(
                                    value: "\(settings.restMinutes) 分钟",
                                    onMinus: { model.adjust(.rest, by: -1) },
                                    onPlus: { model.adjust(.rest, by: 1) }
                                )
                            }
                        }

                        sectionLabel("智能判断")
                        SettingCard {
                            SettingRow(
                                title: "离开判定",
                                detail: "键鼠与视频静止 \(settings.idleMinutes) 分钟后暂停计时"
                            ) {
                                ValueStepper(
                                    value: "\(settings.idleMinutes) 分钟",
                                    onMinus: { model.adjust(.idle, by: -1) },
                                    onPlus: { model.adjust(.idle, by: 1) }
                                )
                            }
                            SettingDivider()
                            SettingRow(
                                title: "视频播放时继续计时",
                                detail: "用全屏窗口与音频输出推断，精度有限"
                            ) {
                                SettingSwitch(
                                    value: settings.videoCounts,
                                    label: "视频播放时继续计时"
                                ) { model.setToggle(.videoCounts, $0) }
                            }
                            SettingDivider()
                            SettingRow(
                                title: "离开达到休息时长，自动算一次休息",
                                detail: "离开满 \(settings.restMinutes) 分钟后回来，从新一轮开始"
                            ) {
                                SettingSwitch(
                                    value: settings.idleAutoBreak,
                                    label: "离开达到休息时长自动算一次休息"
                                ) { model.setToggle(.idleAutoBreak, $0) }
                            }
                        }

                        sectionLabel("提醒方式")
                        SettingCard {
                            SettingRow(
                                title: "到点提醒",
                                detail: "在屏幕角落显示提醒，可直接开始休息"
                            ) {
                                SettingSwitch(value: settings.remind, label: "到点提醒") {
                                    model.setToggle(.remind, $0)
                                }
                            }
                            SettingDivider()
                            SettingRow(
                                title: "休息浮层",
                                detail: "全屏显示倒计时；关闭时改用小提醒卡片"
                            ) {
                                SettingSwitch(value: settings.overlay, label: "休息浮层") {
                                    model.setToggle(.overlay, $0)
                                }
                            }
                            SettingDivider()
                            SettingRow(
                                title: "提示音",
                                detail: "到点时播放系统提示音"
                            ) {
                                SettingSwitch(value: settings.sound, label: "提示音") {
                                    model.setToggle(.sound, $0)
                                }
                            }
                        }

                        sectionLabel("启动")
                        SettingCard {
                            SettingRow(
                                title: "登录时启动",
                                detail: "登录后在菜单栏安静运行"
                            ) {
                                SettingSwitch(value: settings.autostart, label: "登录时启动") {
                                    model.setToggle(.autostart, $0)
                                }
                            }
                        }

                        Text("只判断有没有活动、是否在播放视频。不保存按键内容、鼠标轨迹、视频标题或网址，也不联网。")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 12)
                            .padding(.horizontal, 2)
                            .padding(.bottom, 12)
                    }
                    .padding(.horizontal, 14)
                }
            }
            if let toast = model.toast {
                ToastView(text: toast)
            }
        }
        .frame(width: 356, height: 690)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("返回")
            Text("设置")
                .font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 8)
            Text("自动保存")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, 6)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 10)
            .padding(.bottom, 5)
            .padding(.horizontal, 2)
    }
}

private struct SettingCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(SoulPalette.card)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(SoulPalette.line, lineWidth: 1)
            )
    }
}

private struct SettingRow<Control: View>: View {
    let title: String
    let detail: String
    let control: Control

    init(
        title: String,
        detail: String,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
    }
}

private struct SettingDivider: View {
    var body: some View {
        Rectangle()
            .fill(SoulPalette.line)
            .frame(height: 1)
            .padding(.leading, 12)
    }
}

private struct ValueStepper: View {
    let value: String
    let onMinus: () -> Void
    let onPlus: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onMinus) {
                Image(systemName: "minus")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .frame(minWidth: 58)
            Button(action: onPlus) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.secondary)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(SoulPalette.input)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(SoulPalette.line, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct SettingSwitch: View {
    let value: Bool
    let label: String
    let onChange: (Bool) -> Void

    var body: some View {
        Toggle(
            isOn: Binding(
                get: { value },
                set: { onChange($0) }
            )
        ) {
            Text(label)
        }
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(SoulPalette.accent)
    }
}
