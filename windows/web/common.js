(function () {
  "use strict";

  const tauri = window.__TAURI__;
  const rawInvoke =
    tauri && tauri.core && typeof tauri.core.invoke === "function"
      ? tauri.core.invoke.bind(tauri.core)
      : null;

  async function invoke(command, args) {
    if (!rawInvoke) throw new Error("Tauri bridge is unavailable");
    return rawInvoke(command, args || {});
  }

  function pad2(value) {
    return String(value).padStart(2, "0");
  }

  function formatClock(ms) {
    const total = Math.max(0, Math.ceil(Number(ms || 0) / 1000));
    return `${pad2(Math.floor(total / 60))}:${pad2(total % 60)}`;
  }

  function formatDuration(seconds) {
    const safe = Math.max(0, Math.floor(Number(seconds || 0)));
    if (safe >= 3600) return `${Math.floor(safe / 3600)} 小时 ${Math.floor((safe % 3600) / 60)} 分`;
    if (safe >= 60) return `${Math.floor(safe / 60)} 分 ${safe % 60} 秒`;
    return `${safe} 秒`;
  }

  function ageText(ageMs) {
    if (ageMs === null || ageMs === undefined) return "无法检测";
    const age = Math.max(0, Number(ageMs));
    if (age < 2000) return "刚刚活动";
    if (age < 60000) return `${Math.ceil(age / 1000)} 秒前`;
    if (age < 3600000) return `${Math.ceil(age / 60000)} 分钟前`;
    return "很久以前";
  }

  function stateCopy(s) {
    const restMinutes = Number(s.settings.restMinutes);
    if (s.phase === "rest") {
      return {
        statusText: "休息中",
        tone: "focus",
        label: "正在休息",
        primary: "完成休息",
        primaryAction: "finish-break",
        secondary: "跳过本次",
        secondaryAction: "skip-break",
      };
    }
    if (s.phase === "paused") {
      return {
        statusText: "已暂停",
        tone: "idle",
        label: "提醒已暂停",
        primary: "继续提醒",
        primaryAction: "resume",
        secondary: "现在休息",
        secondaryAction: "start-break",
      };
    }
    if (s.phase === "due") {
      return {
        statusText: "该休息了",
        tone: "due",
        label: "该休息了",
        primary: `开始 ${restMinutes} 分钟休息`,
        primaryAction: "start-break",
        secondary: "稍后 5 分钟",
        secondaryAction: "snooze",
      };
    }
    if (s.phase === "idle") {
      return {
        statusText: "离开中",
        tone: "idle",
        label: "计时已暂停",
        primary: "继续计时",
        primaryAction: "resume",
        secondary: "暂停提醒",
        secondaryAction: "pause",
      };
    }
    if (s.snoozed) {
      return {
        statusText: "稍后提醒",
        tone: "focus",
        label: "稍后提醒",
        primary: "休息一下",
        primaryAction: "start-break",
        secondary: "暂停提醒",
        secondaryAction: "pause",
      };
    }
    if (s.displayState === "video") {
      return {
        statusText: "视频播放中",
        tone: "video",
        label: "距离下次休息",
        primary: "休息一下",
        primaryAction: "start-break",
        secondary: "暂停提醒",
        secondaryAction: "pause",
      };
    }
    return {
      statusText: "专注中",
      tone: "focus",
      label: "距离下次休息",
      primary: "休息一下",
      primaryAction: "start-break",
      secondary: "暂停提醒",
      secondaryAction: "pause",
    };
  }

  function signalView(s) {
    const paused = s.phase === "paused";
    const resting = s.phase === "rest";
    const video = s.signals.video;
    const basis = s.signals.videoBasis;
    const app = s.signals.videoApp;
    let mouseMode = "active";
    let mouseText = "刚刚活动";
    let keyboardMode = "active";
    let keyboardText = "刚刚活动";

    if (paused) {
      mouseMode = "muted";
      mouseText = "已暂停";
      keyboardMode = "muted";
      keyboardText = "已暂停";
    } else if (resting) {
      mouseMode = "muted";
      mouseText = "休息中";
      keyboardMode = "muted";
      keyboardText = "休息中";
    } else {
      if (s.signals.mouseAgeMs === null || s.signals.mouseAgeMs === undefined) {
        mouseMode = "off";
        mouseText = "无法检测";
      } else {
        mouseMode = Number(s.signals.mouseAgeMs) < 60000 ? "active" : "stale";
        mouseText = ageText(s.signals.mouseAgeMs);
      }
      if (s.signals.keyboardAgeMs === null || s.signals.keyboardAgeMs === undefined) {
        keyboardMode = "off";
        keyboardText = "无法检测";
      } else {
        keyboardMode = Number(s.signals.keyboardAgeMs) < 60000 ? "active" : "stale";
        keyboardText = ageText(s.signals.keyboardAgeMs);
      }
    }

    let videoMode = "off";
    let videoText = "未播放";
    if (paused) {
      videoMode = "muted";
      videoText = "已暂停";
    } else if (resting) {
      videoMode = "muted";
      videoText = "休息中";
    } else if (video === "video") {
      videoMode = "is-video";
      if (basis === "fullscreenAudio") {
        videoText = app ? `${app} · 全屏播放` : "全屏播放中";
      } else {
        videoText = app ? `${app} · 播放中` : "视频播放中";
      }
    } else if (video === "music") {
      videoMode = "active";
      videoText = app ? `${app} · 音乐播放中` : "音乐播放中";
    } else if (video === "unknown") {
      videoMode = "active";
      videoText = app ? `${app} · 媒体播放中` : "媒体播放中";
    } else if (video === "unavailable") {
      videoMode = "off";
      videoText = "无法检测";
    }

    let note = null;
    let noteTone = "video";
    if (paused) {
      note = "暂停期间不检测活动";
      noteTone = "muted";
    } else if (resting) {
      note = "休息期间暂停检测与计时";
      noteTone = "muted";
    } else if (s.phase === "idle") {
      note = video === "video" && !s.settings.videoCounts
        ? "视频播放未计入用屏时间"
        : "没有键鼠活动，也没有视频播放";
      noteTone = video === "video" && !s.settings.videoCounts ? "video" : "muted";
    } else if (s.displayState === "video") {
      note = "视频播放也计入用屏时间";
      noteTone = "video";
    } else if (video === "video" && !s.settings.videoCounts) {
      note = "视频播放未计入用屏时间";
      noteTone = "video";
    }

    return {
      mouse: { mode: mouseMode, text: mouseText },
      keyboard: { mode: keyboardMode, text: keyboardText },
      video: { mode: videoMode, text: videoText },
      note,
      noteTone,
    };
  }

  window.SoulRestCommon = {
    invoke,
    formatClock,
    formatDuration,
    formatTotal: formatDuration,
    ageText,
    stateCopy,
    signalView,
  };
})();
