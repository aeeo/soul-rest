(function () {
  "use strict";

  const C = window.SoulRestCommon;
  const $ = (id) => document.getElementById(id);
  const dueView = $("dueView");
  const restView = $("restView");
  const feedback = $("feedback");
  const btnStart = $("btnStart");
  const btnSnooze = $("btnSnooze");
  const btnFinish = $("btnFinish");
  const btnSkip = $("btnSkip");
  let snapshot = null;
  let busy = false;
  let feedbackTimer = 0;

  function errorText(error) {
    if (error && typeof error.message === "string") return error.message;
    return String(error || "操作失败");
  }

  function showFeedback(message) {
    window.clearTimeout(feedbackTimer);
    feedback.textContent = message;
    feedback.hidden = false;
    feedbackTimer = window.setTimeout(() => {
      feedback.hidden = true;
    }, 1800);
  }

  function render(s) {
    const resting = s.phase === "rest";
    dueView.hidden = resting;
    restView.hidden = !resting;
    if (resting) {
      $("restTime").textContent = C.formatClock(s.remainingMs);
      const cycle = Number(s.cycleMs || 0);
      const remaining = Math.max(0, Number(s.remainingMs || 0));
      const progress = cycle > 0
        ? Math.min(100, Math.max(0, ((cycle - remaining) / cycle) * 100))
        : 0;
      $("restProgress").style.width = `${progress.toFixed(1)}%`;
    } else {
      btnStart.textContent = `休息 ${s.settings.restMinutes} 分钟`;
    }
  }

  async function refresh() {
    if (busy) return;
    try {
      snapshot = await C.invoke("ui_snapshot");
      render(snapshot);
    } catch (error) {
      if (!snapshot) {
        showFeedback("无法读取状态");
      }
    }
  }

  async function control(action) {
    if (busy) return;
    busy = true;
    try {
      snapshot = await C.invoke("ui_control", { action });
      render(snapshot);
    } catch (error) {
      showFeedback(errorText(error));
    } finally {
      busy = false;
    }
  }

  async function dismiss() {
    if (busy) return;
    busy = true;
    try {
      await C.invoke("ui_dismiss_notice");
    } catch (error) {
      showFeedback(errorText(error));
    } finally {
      busy = false;
    }
  }

  function boot() {
    btnStart.addEventListener("click", () => control("start-break"));
    btnSnooze.addEventListener("click", () => control("snooze"));
    btnFinish.addEventListener("click", () => control("finish-break"));
    btnSkip.addEventListener("click", () => control("skip-break"));
    $("btnDismiss").addEventListener("click", dismiss);
    window.addEventListener("focus", refresh);
    window.setInterval(refresh, 500);
    refresh();
  }

  boot();
})();
