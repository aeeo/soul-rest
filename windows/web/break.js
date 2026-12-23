(function () {
  "use strict";

  const C = window.SoulRestCommon;
  const tips = [
    "起身走走，看看远处最舒服的方向。",
    "把肩膀放松下来，慢慢呼吸。",
    "眨眨眼，让视线在房间里停一会儿。",
    "接一杯水，顺便伸个懒腰。",
    "站起来，走两步，再回来也不迟。",
  ];
  const feedback = document.getElementById("feedback");
  const ring = document.getElementById("breakRing");
  let snapshot = null;
  let busy = false;
  let tipIndex = -1;
  let wasResting = false;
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
    }, 2200);
  }

  function render(s) {
    const resting = s.phase === "rest";
    if (resting && !wasResting) {
      tipIndex = (Number(s.today.breaks) + (tipIndex < 0 ? 1 : 2)) % tips.length;
      document.getElementById("breakTip").textContent = tips[tipIndex];
    }
    wasResting = resting;
    const cycle = Number(s.cycleMs || 0);
    const remaining = Math.max(0, Number(s.remainingMs || 0));
    const progress = cycle > 0
      ? Math.min(100, Math.max(0, ((cycle - remaining) / cycle) * 100))
      : 0;
    ring.style.setProperty("--p", progress.toFixed(1));
    document.getElementById("breakTime").textContent = C.formatClock(s.remainingMs);
  }

  async function refresh() {
    if (busy) return;
    try {
      snapshot = await C.invoke("ui_snapshot");
      render(snapshot);
    } catch (error) {
      if (!snapshot) showFeedback("无法读取状态");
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

  function boot() {
    document.getElementById("btnFinish").addEventListener("click", () => control("finish-break"));
    document.getElementById("btnSkip").addEventListener("click", () => control("skip-break"));
    window.addEventListener("focus", refresh);
    window.setInterval(refresh, 500);
    refresh();
  }

  boot();
})();
