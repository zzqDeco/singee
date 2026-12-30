/* Singee — Apple-Style Vertical Chapter Paging, Sticky Tour, Real 3-Stage A/B/C Audition & OS Router */
(() => {
  "use strict";

  // Flip APP_STORE_LIVE to true once App Store review approves v0.5.2+
  const APP_STORE_LIVE = false;
  const APP_STORE_URL = "https://apps.apple.com/app/id6853059670";
  const DEFAULT_VERSION = "v0.6.0";
  const DEFAULT_MAC_DMG =
    "https://github.com/zzqDeco/singee/releases/download/v0.6.0/Singee-v0.6.0-macos-arm64.dmg";
  const DEFAULT_ANDROID_APK =
    "https://github.com/zzqDeco/singee/releases/download/v0.6.0/Singee-v0.6.0-android-arm64.apk";

  // Real telemetry rendered by Singee's 48 kHz Rust + FCPE 1.0.0 + VoxTune 1.1.0 + VoxGlue 0.5.0 pipeline
  const DEMO_TELEMETRY = {
    durationSec: 6.4,
    medianBefore: 34.7,
    medianAfter: 9.4,
    eq12: [-0.95, -0.23, -0.94, -0.64, 2.08, 3.4, 3.59, 4.03, 5.32, 5.8, 7.52, 7.84],
    contour: [
      [0.0,0.0,0.0,0],[0.04,0.0,0.0,0],[0.08,0.0,0.0,0],[0.12,0.0,0.0,0],[0.16,0.0,0.0,0],[0.2,0.0,0.0,0],
      [0.24,63.67,63.93,1],[0.28,63.67,63.96,1],[0.32,63.67,63.93,1],[0.36,63.67,63.93,1],[0.4,63.67,63.97,1],
      [0.44,63.67,63.99,1],[0.48,63.65,63.99,1],[0.52,63.59,63.96,1],[0.56,63.59,63.96,1],[0.6,63.67,64.01,1],
      [0.64,63.69,64.03,1],[0.68,63.58,63.97,1],[0.72,63.51,63.92,1],[0.76,63.58,64.0,1],[0.8,63.67,64.06,1],
      [0.84,63.65,64.04,1],[0.88,63.53,63.97,1],[0.92,63.95,64.26,1],[0.96,66.64,66.58,1],[1.0,67.19,67.18,1],
      [1.04,67.26,67.18,1],[1.08,67.28,67.12,1],[1.12,67.3,67.11,1],[1.16,67.34,67.14,1],[1.2,67.36,67.14,1],
      [1.24,67.31,67.1,1],[1.28,67.26,67.06,1],[1.32,67.33,67.11,1],[1.36,67.43,67.16,1],[1.4,67.4,67.15,1],
      [1.44,67.29,67.11,1],[1.48,67.23,67.13,1],[1.52,67.36,67.23,1],[1.56,67.68,67.58,1],[1.6,68.41,68.31,1],
      [1.64,68.59,68.56,1],[1.68,68.59,68.59,1],[1.72,68.59,68.6,1],[1.76,68.59,68.61,1],[1.8,68.55,68.59,1],
      [1.84,68.5,68.56,1],[1.88,68.53,68.62,1],[1.92,68.65,68.71,1],[1.96,68.63,68.7,1],[2.0,68.47,68.59,1],
      [2.04,68.43,68.55,1],[2.08,68.56,68.67,1],[2.12,68.69,68.79,1],[2.16,68.6,68.75,1],[2.2,68.46,68.66,1],
      [2.24,68.5,68.69,1],[2.28,68.66,68.79,1],[2.32,68.73,68.75,1],[2.36,68.59,68.35,1],[2.4,67.52,67.49,1],
      [2.44,66.86,67.04,1],[2.48,66.8,66.97,1],[2.52,66.79,66.96,1],[2.56,66.79,66.96,1],[2.6,66.76,66.93,1],
      [2.64,66.8,66.96,1],[2.68,66.84,67.0,1],[2.72,66.79,66.99,1],[2.76,66.68,66.92,1],[2.8,66.69,66.91,1],
      [2.84,66.82,66.98,1],[2.88,66.84,67.02,1],[2.92,66.71,66.97,1],[2.96,66.62,66.92,1],[3.0,66.69,66.95,1],
      [3.04,66.82,66.92,1],[3.08,0.0,0.0,0],[3.12,0.0,0.0,0],[3.16,0.0,0.0,0],[3.2,0.0,0.0,0],[3.24,0.0,0.0,0],
      [3.28,0.0,0.0,0],[3.32,0.0,0.0,0],[3.36,65.33,65.02,1],[3.4,64.46,64.4,1],[3.44,64.33,64.13,1],
      [3.48,64.32,64.04,1],[3.52,64.32,64.06,1],[3.56,64.33,64.06,1],[3.6,64.37,64.08,1],[3.64,64.38,64.08,1],
      [3.68,64.31,64.04,1],[3.72,64.27,64.01,1],[3.76,64.36,64.05,1],[3.8,64.46,64.1,1],[3.84,64.38,64.07,1],
      [3.88,64.27,64.02,1],[3.92,64.27,64.05,1],[3.96,64.37,64.1,1],[4.0,64.41,63.9,1],[4.04,63.81,63.46,1],
      [4.08,62.08,62.09,1],[4.12,61.71,61.92,1],[4.16,61.65,61.9,1],[4.2,61.63,61.94,1],[4.24,61.62,61.96,1],
      [4.28,61.6,61.94,1],[4.32,61.62,61.97,1],[4.36,61.67,62.01,1],[4.4,61.64,62.0,1],[4.44,61.56,61.95,1],
      [4.48,61.56,61.94,1],[4.52,61.67,61.98,1],[4.56,61.72,61.97,1],[4.6,61.65,61.84,1],[4.64,61.6,61.6,1],
      [4.68,61.39,61.23,1],[4.72,60.53,60.37,1],[4.76,60.32,60.11,1],[4.8,60.31,60.05,1],[4.84,60.31,60.05,1],
      [4.88,60.32,60.08,1],[4.92,60.34,60.1,1],[4.96,60.32,60.11,1],[5.0,60.27,60.09,1],[5.04,60.27,60.09,1],
      [5.08,60.34,60.14,1],[5.12,60.37,60.18,1],[5.16,60.28,60.12,1],[5.2,60.2,60.12,1],[5.24,60.18,60.19,1],
      [5.28,62.24,62.22,1],[5.32,63.43,63.45,1],[5.36,63.58,63.83,1],[5.4,63.62,63.86,1],[5.44,63.62,63.9,1],
      [5.48,63.65,63.95,1],[5.52,63.63,63.95,1],[5.56,63.55,63.9,1],[5.6,63.53,63.86,1],[5.64,63.69,63.94,1],
      [5.68,63.77,64.0,1],[5.72,63.63,63.92,1],[5.76,63.5,63.83,1],[5.8,63.59,63.87,1],[5.84,63.77,63.97,1],
      [5.88,63.78,63.99,1],[5.92,63.61,63.89,1],[5.96,63.54,63.84,1],[6.0,63.69,63.94,1],[6.04,63.82,64.02,1],
      [6.08,63.77,64.02,1],[6.12,63.59,63.88,1],[6.16,0.0,0.0,0],[6.2,0.0,0.0,0],[6.24,0.0,0.0,0],
      [6.28,0.0,0.0,0],[6.32,0.0,0.0,0],[6.36,0.0,0.0,0]
    ]
  };

  // Real Singee preset slider percentages for interactive Tour Slide 02 widget
  const PRESET_PARAMS = {
    natural: { pitch: 58, high: 36, room: 62, glue: 52 },
    pop:     { pitch: 82, high: 58, room: 72, glue: 68 },
    studio:  { pitch: 92, high: 60, room: 80, glue: 72 },
    folk:    { pitch: 48, high: 28, room: 55, glue: 46 },
    electro: { pitch: 98, high: 74, room: 84, glue: 82 },
  };

  function applyLang(lang) {
    const norm = lang === "zh" ? "zh" : "en";
    document.documentElement.dataset.lang = norm;
    document.documentElement.lang = norm === "zh" ? "zh-Hans" : "en";
    try { localStorage.setItem("singee-lang", norm); } catch (_) {}

    document.querySelectorAll("img[data-src-zh][data-src-en]").forEach((img) => {
      const src = norm === "zh" ? img.dataset.srcZh : img.dataset.srcEn;
      if (src && img.getAttribute("src") !== src) img.setAttribute("src", src);
      const alt = norm === "zh" ? img.dataset.altZh : img.dataset.altEn;
      if (alt) img.setAttribute("alt", alt);
    });

    document.querySelectorAll("[data-label-zh][data-label-en]").forEach((el) => {
      el.setAttribute("data-label", norm === "zh" ? el.dataset.labelZh : el.dataset.labelEn);
    });

    const t = norm === "zh" ? document.body.dataset.titleZh : document.body.dataset.titleEn;
    if (t) document.title = t;
    window.dispatchEvent(new CustomEvent("singee:redraw"));
  }

  function applyTheme(theme) {
    const norm = theme === "dark" ? "dark" : "editorial";
    document.documentElement.dataset.theme = norm;
    try { localStorage.setItem("singee-theme", norm); } catch (_) {}
    window.dispatchEvent(new CustomEvent("singee:scrollcheck"));
  }

  function detectOS() {
    const ua = navigator.userAgent || "";
    const plat = navigator.platform || "";
    if (/Android/i.test(ua)) return "android";
    if (/iPhone|iPad|iPod/i.test(ua) || (plat === "MacIntel" && navigator.maxTouchPoints > 1)) return "ios";
    return "mac";
  }

  function setupDownloads() {
    const os = detectOS();
    document.querySelectorAll("[data-dl-mac]").forEach((el) => el.setAttribute("href", DEFAULT_MAC_DMG));
    document.querySelectorAll("[data-dl-android]").forEach((el) => el.setAttribute("href", DEFAULT_ANDROID_APK));
    document.querySelectorAll("[data-version-label]").forEach((el) => { el.textContent = DEFAULT_VERSION; });

    // Adapt primary hero/finale buttons when visitor is on Android
    if (os === "android") {
      document.querySelectorAll("[data-primary-dl]").forEach((btn) => {
        btn.setAttribute("href", DEFAULT_ANDROID_APK);
        const zh = btn.querySelector("[data-dl-label-zh]");
        const en = btn.querySelector("[data-dl-label-en]");
        if (zh) zh.textContent = "下载 Android APK";
        if (en) en.textContent = "Download Android APK";
      });
    }
    if (APP_STORE_LIVE) {
      document.querySelectorAll("[data-appstore-link]").forEach((el) => {
        el.setAttribute("href", APP_STORE_URL);
      });
    }

    if (location.protocol === "http:" || location.protocol === "https:") {
      fetch("https://api.github.com/repos/zzqDeco/singee/releases/latest", {
        headers: { Accept: "application/vnd.github+json" },
      })
        .then((r) => (r.ok ? r.json() : null))
        .then((data) => {
          if (!data || !data.tag_name) return;
          document.querySelectorAll("[data-version-label]").forEach((el) => {
            el.textContent = data.tag_name;
          });
          const assets = Array.isArray(data.assets) ? data.assets : [];
          const dmg = assets.find((a) => a.name && a.name.endsWith("-macos-arm64.dmg"));
          const apk = assets.find((a) => a.name && a.name.endsWith("-android-arm64.apk"));
          if (dmg && dmg.browser_download_url) {
            document.querySelectorAll("[data-dl-mac]").forEach((el) => el.setAttribute("href", dmg.browser_download_url));
            if (os !== "android") {
              document.querySelectorAll("[data-primary-dl]").forEach((el) => el.setAttribute("href", dmg.browser_download_url));
            }
          }
          if (apk && apk.browser_download_url) {
            document.querySelectorAll("[data-dl-android]").forEach((el) => el.setAttribute("href", apk.browser_download_url));
            if (os === "android") {
              document.querySelectorAll("[data-primary-dl]").forEach((el) => el.setAttribute("href", apk.browser_download_url));
            }
          }
        })
        .catch(() => {});
    }
  }

  function setupScrollChoreography() {
    // 1. Reveal elements via IntersectionObserver
    const reveals = document.querySelectorAll(".reveal");
    if ("IntersectionObserver" in window) {
      const io = new IntersectionObserver(
        (entries) => {
          entries.forEach((e) => {
            if (e.isIntersecting) e.target.classList.add("is-visible");
          });
        },
        { threshold: 0.14 }
      );
      reveals.forEach((el) => io.observe(el));
    } else {
      reveals.forEach((el) => el.classList.add("is-visible"));
    }

    const nav = document.getElementById("apple-nav");
    const heroRig = document.getElementById("hero-device-rig");
    const tourSection = document.getElementById("tour");
    const tourPills = Array.from(document.querySelectorAll(".tour-pill"));
    const tourCopies = Array.from(document.querySelectorAll(".tour-slide-copy"));
    const tourScreens = Array.from(document.querySelectorAll(".tour-screen"));
    const pagerDots = Array.from(document.querySelectorAll(".pager-dot"));
    const navAnchors = Array.from(document.querySelectorAll(".nav-menu a[data-nav-chapter]"));

    const stickyMQ = window.matchMedia("(min-width: 1024px) and (min-height: 720px)");
    const pagerMQ = window.matchMedia("(min-width: 1120px) and (min-height: 720px)");
    let activeTourIdx = 0;

    function setTourSlide(idx) {
      const clamped = Math.max(0, Math.min(2, idx));
      if (clamped === activeTourIdx && tourCopies[clamped]?.classList.contains("is-active")) return;
      activeTourIdx = clamped;
      tourPills.forEach((b, i) => b.classList.toggle("is-active", i === clamped));
      tourCopies.forEach((c, i) => c.classList.toggle("is-active", i === clamped));
      tourScreens.forEach((s, i) => s.classList.toggle("is-active", i === clamped));
    }

    // Clickable Tour pills jump smoothly to exact waypoint when desktop sticky tour is active
    tourPills.forEach((btn, idx) => {
      btn.addEventListener("click", () => {
        setTourSlide(idx);
        if (stickyMQ.matches && tourSection) {
          const wp = tourSection.querySelectorAll(".tour-waypoint")[idx];
          if (wp) {
            wp.scrollIntoView({ behavior: "smooth", block: "start" });
          }
        }
      });
    });

    // Clickable floating right-edge chapter pager
    const pagerTargets = pagerDots.map((dot) => {
      const sel = dot.dataset.target;
      return sel ? document.querySelector(sel) : null;
    });

    pagerDots.forEach((dot, i) => {
      dot.addEventListener("click", () => {
        const el = pagerTargets[i];
        if (el) el.scrollIntoView({ behavior: "smooth", block: "start" });
      });
    });

    // Keyboard PageDown/PageUp chapter paging when right-edge pager is active
    let currentPagerIdx = 0;
    document.addEventListener("keydown", (e) => {
      if (!pagerDots.length || !pagerMQ.matches) return;
      const tag = (document.activeElement?.tagName || "").toLowerCase();
      if (["input", "textarea", "select", "button", "a", "summary"].includes(tag)) return;
      if (e.key === "PageDown" || (e.key === "ArrowDown" && e.altKey)) {
        e.preventDefault();
        const next = Math.min(pagerTargets.length - 1, currentPagerIdx + 1);
        pagerTargets[next]?.scrollIntoView({ behavior: "smooth", block: "start" });
      } else if (e.key === "PageUp" || (e.key === "ArrowUp" && e.altKey)) {
        e.preventDefault();
        const prev = Math.max(0, currentPagerIdx - 1);
        pagerTargets[prev]?.scrollIntoView({ behavior: "smooth", block: "start" });
      }
    });

    // Interactive 5-Preset Polish Selector inside Tour Slide 02
    const presetBtns = Array.from(document.querySelectorAll(".preset-btn"));
    presetBtns.forEach((btn) => {
      btn.addEventListener("click", () => {
        const key = btn.dataset.preset;
        const p = PRESET_PARAMS[key];
        if (!p) return;
        presetBtns.forEach((b) => b.classList.toggle("is-active", b === btn));
        ["pitch", "high", "room", "glue"].forEach((k) => {
          const fill = document.getElementById(`sim-${k}-fill`);
          const val = document.getElementById(`sim-${k}-val`);
          if (fill) fill.style.width = `${p[k]}%`;
          if (val) val.textContent = `${p[k]}%`;
        });
      });
    });

    function onScroll() {
      const sy = window.scrollY;
      const vh = window.innerHeight || 900;

      // 1. Hero 3D perspective tilt flatten as user scrolls 0 -> 420px
      if (heroRig) {
        const p = Math.max(0, Math.min(1, sy / 420));
        heroRig.style.setProperty("--hero-tilt", `${(5 * (1 - p)).toFixed(2)}deg`);
        heroRig.style.setProperty("--hero-scale", `${(0.97 + 0.03 * p).toFixed(4)}`);
      }

      // 2. Sticky Tour slide sync when desktop sticky tour media query matches
      if (tourSection && stickyMQ.matches) {
        const rect = tourSection.getBoundingClientRect();
        const scrollable = Math.max(1, rect.height - vh);
        const progress = Math.max(0, Math.min(0.999, -rect.top / scrollable));
        const slideIdx = Math.min(2, Math.floor(progress * 3));
        setTourSlide(slideIdx);
      }

      // 3. Adaptive Apple Navbar light/dark surface detection
      if (nav) {
        const isPureDark = document.documentElement.dataset.theme === "dark";
        let overDaylight = false;
        if (!isPureDark) {
          document.querySelectorAll(".surface-daylight").forEach((sec) => {
            const r = sec.getBoundingClientRect();
            if (r.top <= 56 && r.bottom >= 56) overDaylight = true;
          });
        }
        nav.classList.toggle("is-light-bar", overDaylight);
      }

      // 4. Update right-edge chapter pager & top nav active indicator
      if (pagerDots.length) {
        let bestIdx = 0;
        let bestDist = Infinity;
        pagerTargets.forEach((el, idx) => {
          if (!el) return;
          const dist = Math.abs(el.getBoundingClientRect().top - 64);
          if (dist < bestDist) {
            bestDist = dist;
            bestIdx = idx;
          }
        });
        currentPagerIdx = bestIdx;
        pagerDots.forEach((d, i) => d.classList.toggle("is-active", i === bestIdx));

        const chapterKey = pagerDots[bestIdx]?.dataset.navGroup;
        navAnchors.forEach((a) => {
          a.classList.toggle("is-active", a.dataset.navChapter === chapterKey);
        });
      }
    }

    let ticking = false;
    window.addEventListener(
      "scroll",
      () => {
        if (!ticking) {
          ticking = true;
          requestAnimationFrame(() => {
            onScroll();
            ticking = false;
          });
        }
      },
      { passive: true }
    );
    window.addEventListener("resize", onScroll);
    window.addEventListener("singee:scrollcheck", onScroll);
    onScroll();
  }

  function setupAudition() {
    const deck = document.getElementById("audition-deck");
    if (!deck) return;

    const audioMap = {
      raw: document.getElementById("audio-raw"),
      tuned: document.getElementById("audio-tuned"),
      glued: document.getElementById("audio-glued"),
    };
    const canvas = document.getElementById("pitch-canvas");
    const playBtn = document.getElementById("btn-deck-play");
    const iconPlay = playBtn.querySelector(".icon-play");
    const iconPause = playBtn.querySelector(".icon-pause");
    const scrubber = document.getElementById("deck-scrubber");
    const scrubberFill = document.getElementById("deck-scrubber-fill");
    const timeEl = document.getElementById("deck-time");
    const platter = document.getElementById("deck-platter");
    const tonearm = document.getElementById("deck-tonearm");
    const metricPitch = document.getElementById("metric-pitch");
    const metricConsole = document.getElementById("metric-console");
    const tabs = Array.from(deck.querySelectorAll(".stage-btn"));

    let activeStage = "glued";
    let isPlaying = false;

    const fmt = (sec) => {
      const s = Math.max(0, Number.isFinite(sec) ? sec : 0);
      return `${Math.floor(s / 60)}:${(s % 60).toFixed(1).padStart(4, "0")}`;
    };

    const currentAudio = () => audioMap[activeStage];

    function updateReadouts() {
      const zh = document.documentElement.dataset.lang === "zh";
      if (activeStage === "raw") {
        if (metricPitch) { metricPitch.textContent = "34.7¢"; metricPitch.style.color = "#f43f5e"; }
        if (metricConsole) metricConsole.textContent = zh ? "原始干声" : "Raw Voice";
      } else if (activeStage === "tuned") {
        if (metricPitch) { metricPitch.textContent = "9.4¢"; metricPitch.style.color = "#10b981"; }
        if (metricConsole) metricConsole.textContent = zh ? "自然修音" : "Tuned";
      } else {
        if (metricPitch) { metricPitch.textContent = "9.4¢"; metricPitch.style.color = "#28acf1"; }
        if (metricConsole) metricConsole.textContent = zh ? "融入伴奏" : "Studio Mix";
      }
    }

    function setPlaying(playing) {
      isPlaying = playing;
      iconPlay.style.display = playing ? "none" : "block";
      iconPause.style.display = playing ? "block" : "none";
      platter.classList.toggle("is-paused", !playing);
      if (tonearm) tonearm.classList.toggle("is-playing", playing);
      playBtn.setAttribute("aria-pressed", String(playing));
    }

    function switchStage(nextStage) {
      if (!audioMap[nextStage] || nextStage === activeStage) return;
      const prev = currentAudio();
      const next = audioMap[nextStage];
      const wasPlaying = isPlaying && !prev.paused;
      const t = prev.currentTime || 0;
      prev.pause();
      activeStage = nextStage;
      tabs.forEach((b) => b.setAttribute("aria-selected", String(b.dataset.stage === activeStage)));
      updateReadouts();
      try { next.currentTime = Math.min(t, next.duration || DEMO_TELEMETRY.durationSec); } catch (_) {}
      if (wasPlaying) next.play().catch(() => setPlaying(false));
      drawCanvas();
    }

    function seek(frac) {
      const f = Math.max(0, Math.min(1, frac));
      const dur = currentAudio().duration || DEMO_TELEMETRY.durationSec;
      const target = f * dur;
      Object.values(audioMap).forEach((a) => {
        try { a.currentTime = target; } catch (_) {}
      });
      updateProgress();
      drawCanvas();
    }

    function updateProgress() {
      const a = currentAudio();
      const dur = Number.isFinite(a.duration) && a.duration > 0 ? a.duration : DEMO_TELEMETRY.durationSec;
      const cur = a.currentTime || 0;
      scrubberFill.style.width = `${Math.max(0, Math.min(100, (cur / dur) * 100))}%`;
      timeEl.textContent = `${fmt(cur)} / ${fmt(dur)}`;
    }

    function drawCanvas() {
      const rect = canvas.getBoundingClientRect();
      if (rect.width < 10 || rect.height < 10) return;
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      const w = Math.round(rect.width * dpr);
      const h = Math.round(rect.height * dpr);
      if (canvas.width !== w || canvas.height !== h) {
        canvas.width = w;
        canvas.height = h;
      }
      const ctx = canvas.getContext("2d");
      ctx.save();
      ctx.scale(dpr, dpr);

      const cw = rect.width;
      const ch = rect.height;
      ctx.clearRect(0, 0, cw, ch);

      const padL = 34;
      const padR = 12;
      const padT = 14;
      const padB = 12;
      const plotW = cw - padL - padR;
      const plotH = ch - padT - padB;
      const minM = 59.0;
      const maxM = 70.0;
      const dur = DEMO_TELEMETRY.durationSec;
      const xOf = (t) => padL + (t / dur) * plotW;
      const yOf = (m) => padT + (1 - (m - minM) / (maxM - minM)) * plotH;

      // Clean staff note lines
      ctx.font = '600 10.5px "SF Mono", ui-monospace, monospace';
      ctx.textBaseline = "middle";
      for (const [m, lbl] of [[60, "C4"], [62, "D4"], [64, "E4"], [67, "G4"], [69, "A4"]]) {
        const y = yOf(m);
        ctx.strokeStyle = "rgba(255,255,255,0.075)";
        ctx.lineWidth = 1;
        ctx.beginPath();
        ctx.moveTo(padL, y);
        ctx.lineTo(cw - padR, y);
        ctx.stroke();
        ctx.fillStyle = "rgba(160,168,186,0.75)";
        ctx.fillText(lbl, 4, y);
      }

      // Stage 3 subtle 12-band VoxGlue console EQ spectrum bars
      if (activeStage === "glued") {
        const bars = DEMO_TELEMETRY.eq12;
        const bw = plotW / bars.length;
        for (let i = 0; i < bars.length; i++) {
          const norm = Math.max(0.08, Math.min(1, (bars[i] + 2.5) / 11.0));
          const bh = norm * (plotH * 0.34);
          ctx.fillStyle = "rgba(40, 172, 241, 0.14)";
          ctx.fillRect(padL + i * bw + 4, padT + plotH - bh, bw - 8, bh);
        }
      }

      const drawTrace = (idx, color, lw, dashed, glow) => {
        ctx.save();
        ctx.strokeStyle = color;
        ctx.lineWidth = lw;
        ctx.lineJoin = "round";
        ctx.lineCap = "round";
        if (dashed) ctx.setLineDash([4, 4]);
        if (glow) {
          ctx.shadowColor = color;
          ctx.shadowBlur = 10;
        }
        let open = false;
        ctx.beginPath();
        for (const [t, raw, target, v] of DEMO_TELEMETRY.contour) {
          const val = idx === 1 ? raw : target;
          if (!v || val < minM || val > maxM) { open = false; continue; }
          const x = xOf(t), y = yOf(val);
          if (!open) { ctx.moveTo(x, y); open = true; } else { ctx.lineTo(x, y); }
        }
        ctx.stroke();
        ctx.restore();
      };

      if (activeStage === "raw") {
        drawTrace(1, "#f43f5e", 2.6, false, true);
      } else if (activeStage === "tuned") {
        drawTrace(1, "rgba(244,63,94,0.36)", 1.5, true, false);
        drawTrace(2, "#10b981", 2.8, false, true);
      } else {
        drawTrace(1, "rgba(244,63,94,0.30)", 1.5, true, false);
        drawTrace(2, "#28acf1", 2.8, false, true);
      }

      // Luminous playhead needle
      const px = xOf(Math.min(currentAudio().currentTime || 0, dur));
      ctx.strokeStyle = "rgba(255,255,255,0.85)";
      ctx.lineWidth = 1.5;
      ctx.beginPath();
      ctx.moveTo(px, padT - 4);
      ctx.lineTo(px, padT + plotH + 4);
      ctx.stroke();

      ctx.restore();
    }

    function tick() {
      updateProgress();
      drawCanvas();
      if (isPlaying) requestAnimationFrame(tick);
    }

    tabs.forEach((b) => b.addEventListener("click", () => switchStage(b.dataset.stage)));
    playBtn.addEventListener("click", () => {
      const a = currentAudio();
      if (isPlaying && !a.paused) {
        a.pause();
        setPlaying(false);
      } else {
        Object.values(audioMap).forEach((el) => { if (el !== a) el.pause(); });
        a.play().then(() => { setPlaying(true); tick(); }).catch(() => setPlaying(false));
      }
    });
    scrubber.addEventListener("click", (e) => {
      const r = scrubber.getBoundingClientRect();
      seek((e.clientX - r.left) / r.width);
    });
    canvas.addEventListener("click", (e) => {
      const r = canvas.getBoundingClientRect();
      seek((e.clientX - r.left - 34) / (r.width - 46));
    });
    Object.values(audioMap).forEach((a) => {
      a.addEventListener("ended", () => { setPlaying(false); updateProgress(); drawCanvas(); });
      a.addEventListener("loadedmetadata", updateProgress);
    });
    window.addEventListener("resize", drawCanvas);
    window.addEventListener("singee:redraw", () => { updateReadouts(); drawCanvas(); });

    updateReadouts();
    updateProgress();
    drawCanvas();
  }

  document.addEventListener("DOMContentLoaded", () => {
    applyLang(document.documentElement.dataset.lang || "en");

    document.querySelectorAll('[data-action="toggle-lang"]').forEach((btn) => {
      btn.addEventListener("click", () => {
        applyLang(document.documentElement.dataset.lang === "zh" ? "en" : "zh");
      });
    });

    document.querySelectorAll('[data-action="toggle-theme"]').forEach((btn) => {
      btn.addEventListener("click", () => {
        applyTheme(document.documentElement.dataset.theme === "dark" ? "editorial" : "dark");
      });
    });

    setupDownloads();
    setupScrollChoreography();
    setupAudition();
  });
})();
