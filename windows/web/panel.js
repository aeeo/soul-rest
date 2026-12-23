(function () {
  "use strict";

  const C = window.SoulRestCommon;
  const $ = (id) => document.getElementById(id);
  const panel = $("panel");
  const viewMain = $("viewMain");
  const viewSettings = $("viewSettings");
  const els = {
    statusDot: $("statusDot"),
    statusText: $("statusText"),
    cdLabel: $("cdLabel"),
    cdTime: $("cdTime"),
    cdProgress: $("cdProgress"),
    cdSub: $("cdSub"),
    cdSubRight: $("cdSubRight"),
    sigMouse: $("sigMouse"),
    sigMouseText: $("sigMouseText"),
    sigKeyboard: $("sigKeyboard"),
    sigKeyboardText: $("sigKeyboardText"),
    sigVideo: $("sigVideo"),
    sigVideoText: $("sigVideoText"),
    signalNote: $("signalNote"),
    btnPrimary: $("btnPrimary"),
    btnSecondary: $("btnSecondary"),
    todayFocus: $("todayFocus"),
    todayBreaks: $("todayBreaks"),
    workValue: $("workValue"),
    restValue: $("restValue"),
    idleValue: $("idleValue"),
    idleDesc: $("idleDesc"),
    idleBreakDesc: $("idleBreakDesc"),
    toast: $("toast"),
  };

  let snapshot = null;
  let view = "main";
  let busy = false;
  let toastTimer = 0;
  let primaryAction = "start-break";
  let secondaryAction = "pause";

  function showToast(message) {
    window.clearTimeout(toastTimer);
    els.toast.textContent = message;
    els.toast.hidden = false;
    toastTimer = window.setTimeout(() => {
      els.toast.hidden = true;
    }, 2600);
  }

  function errorText(error) {
    if (error && typeof error.message === "string") return error.message;
    return String(error || "操作失败");
  }

  function setSignal(row, textElement, state) {
    row.classList.remove("is-stale", "is-video", "is-off", "is-muted");
    if (state.mode && state.mode !== "active") row.classList.add(`is-${state.mode}`);
    textElement.textContent = state.text;
  }

  function renderSignals(s) {
    const state = C.signalView(s);
    setSignal(els.sigMouse, els.sigMouseText, state.mouse);
    setSignal(els.sigKeyboard, els.sigKeyboardText, state.keyboard);
    setSignal(els.sigVideo, els.sigVideoText, state.video);
    if (state.note) {
      els.signalNote.hidden = false;
      els.signalNote.textContent = state.note;
      els.signalNote.dataset.tone = state.noteTone || "video";
    } else {
      els.signalNote.hidden = true;
      els.signalNote.textContent = "";
    }
  }

  function renderMain(s) {
    const copy = C.stateCopy(s);
    primaryAction = copy.primaryAction;
    secondaryAction = copy.secondaryAction;
    els.btnPrimary.textContent = copy.primary;
    els.btnSecondary.textContent = copy.secondary;
    els.btnPrimary.dataset.action = copy.primaryAction;
    els.btnSecondary.dataset.action = copy.secondaryAction;

    panel.dataset.state = s.phase === "paused" ? "paused" : s.displayState;
    els.statusDot.className = `status-dot tone-${copy.tone}`;
    els.statusText.textContent = copy.statusText;
    els.cdLabel.textContent = copy.label;
    els.cdTime.textContent = C.formatClock(s.remainingMs);

    const cycle = Number(s.cycleMs || 0);
    const remaining = Math.max(0, Number(s.remainingMs || 0));
    const progress = cycle > 0
      ? Math.min(100, Math.max(0, ((cycle - remaining) / cycle) * 100))
      : 0;
    els.cdProgress.style.width = `${progress.toFixed(1)}%`;

    const elapsedSeconds = cycle > 0 ? Math.max(0, (cycle - remaining) / 1000) : 0;
    const cycleMinutes = cycle > 0 ? Math.max(1, Math.round(cycle / 60000)) : 0;
    let left = "";
    let right = "";
    if (s.phase === "due") {
      left = "这一轮专注结束了";
      right = `休息 ${s.settings.restMinutes} 分钟再继续`;
    } else if (s.phase === "rest") {
      left = "把目光移开屏幕";
      right = `本轮休息 ${s.settings.restMinutes} 分钟`;
    } else if (s.phase === "idle") {
      left = `已专注 ${C.formatDuration(elapsedSeconds)}`;
      right = "等待回来";
    } else if (s.snoozed) {
      left = "已按你的选择稍后";
      right = "5 分钟后再次提醒";
    } else {
      left = `已专注 ${C.formatDuration(elapsedSeconds)}`;
      right = `本轮 ${cycleMinutes} 分钟`;
    }
    els.cdSub.textContent = left;
    els.cdSubRight.textContent = right;

    renderSignals(s);
    els.todayFocus.textContent = C.formatTotal(s.today.focusSeconds);
    els.todayBreaks.textContent = String(s.today.breaks);
  }

  function renderSettings(s) {
    els.workValue.textContent = `${s.settings.workMinutes} 分钟`;
    els.restValue.textContent = `${s.settings.restMinutes} 分钟`;
    els.idleValue.textContent = `${s.settings.idleMinutes} 分钟`;
    els.idleDesc.textContent = `键鼠与视频静止 ${s.settings.idleMinutes} 分钟后暂停计时`;
    els.idleBreakDesc.textContent = `离开满 ${s.settings.restMinutes} 分钟后回来，从新一轮开始`;
    document.querySelectorAll("[data-setting]").forEach((control) => {
      const key = control.dataset.setting;
      control.setAttribute("aria-checked", String(Boolean(s.settings[key])));
    });
  }

  function render() {
    if (!snapshot) return;
    renderMain(snapshot);
    renderSettings(snapshot);
  }

  function adopt(next) {
    snapshot = next;
    render();
  }

  async function refresh() {
    if (busy) return;
    try {
      const next = await C.invoke("ui_snapshot");
      adopt(next);
    } catch (error) {
      if (!snapshot) {
        els.statusText.textContent = "无法读取状态";
        els.statusDot.className = "status-dot tone-idle";
        els.cdSub.textContent = "请稍候，正在重试";
      }
    }
  }

  async function setView(next) {
    if (next === view) return;
    view = next;
    viewMain.hidden = view !== "main";
    viewSettings.hidden = view !== "settings";
    try {
      await C.invoke("ui_set_panel_mode", { mode: view === "settings" ? "settings" : "main" });
    } catch (error) {
      showToast(`窗口调整失败：${errorText(error)}`);
    }
    render();
  }

  async function control(action) {
    if (!action) return;
    busy = true;
    try {
      const next = await C.invoke("ui_control", { action });
      adopt(next);
    } catch (error) {
      showToast(errorText(error));
    } finally {
      busy = false;
    }
  }

  async function updateSettings(patch) {
    busy = true;
    try {
      const next = await C.invoke("ui_set_settings", { patch });
      adopt(next);
    } catch (error) {
      showToast(errorText(error));
    } finally {
      busy = false;
    }
  }

  async function updateAutostart(enabled) {
    busy = true;
    try {
      const next = await C.invoke("ui_set_autostart", { enabled });
      adopt(next);
    } catch (error) {
      showToast(errorText(error));
      renderSettings(snapshot);
    } finally {
      busy = false;
    }
  }

  function stepSetting(kind, direction) {
    if (!snapshot) return;
    const ranges = {
      work: { step: 5, min: 15, max: 120, apply: (value) => ({ workMinutes: value }) },
      rest: { step: 1, min: 1, max: 30, apply: (value) => ({ restMinutes: value }) },
      idle: { step: 1, min: 1, max: 15, apply: (value) => ({ idleMinutes: value }) },
    };
    const range = ranges[kind];
    if (!range) return;
    const key = `${kind}Minutes`;
    const current = Number(snapshot.settings[key]);
    const next = Math.min(range.max, Math.max(range.min, current + range.step * direction));
    if (next === current) return;
    updateSettings(range.apply(next));
  }

  function onDocumentClick(event) {
    const target = event.target instanceof Element ? event.target : null;
    if (!target) return;
    const stepButton = target.closest("[data-step]");
    if (stepButton) {
      stepSetting(stepButton.dataset.step, Number(stepButton.dataset.dir));
      return;
    }
    const switchButton = target.closest("[data-setting]");
    if (switchButton && snapshot) {
      const key = switchButton.dataset.setting;
      if (key === "autostart") {
        updateAutostart(!snapshot.settings.autostart);
      } else {
        updateSettings({ [key]: !snapshot.settings[key] });
      }
      return;
    }
    const actionButton = target.closest("[data-action]");
    if (actionButton) {
      control(actionButton.dataset.action);
    }
  }

  function boot() {
    $("btnSettings").addEventListener("click", () => setView("settings"));
    $("btnBack").addEventListener("click", () => setView("main"));
    document.addEventListener("click", onDocumentClick);
    document.addEventListener("keydown", (event) => {
      if (event.key !== "Escape") return;
      if (view === "settings") {
        setView("main");
      } else {
        C.invoke("ui_hide_panel").catch(() => {});
      }
    });
    window.addEventListener("focus", refresh);
    window.setInterval(refresh, 500);
    refresh();
  }

  boot();
})();
