// Scroll and entrance motion, tuned to match mediadept.io, plus the live demo and copy buttons.

const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

function initMotion() {
  if (!window.gsap || !window.ScrollTrigger || !window.SplitText) {
    document.documentElement.classList.remove("js");
    return;
  }
  gsap.registerPlugin(ScrollTrigger, SplitText);
  const mm = gsap.matchMedia();

  mm.add("(prefers-reduced-motion: no-preference)", () => {
    const touch = ScrollTrigger.isTouch === 1 || window.matchMedia("(pointer: coarse)").matches;

    // Hero: soft blur-in on load.
    gsap.fromTo("[data-blur-in]",
      touch ? { opacity: 0, y: 12 } : { opacity: 0, y: 14, filter: "blur(12px)" },
      {
        opacity: 1, y: 0, ...(touch ? {} : { filter: "blur(0px)" }),
        duration: touch ? 0.9 : 1.4, ease: "power3.out", stagger: touch ? 0.1 : 0.18, delay: 0.1,
        clearProps: "filter,transform",
      });

    // Statements: each word goes from faint to full as the paragraph scrolls through view.
    gsap.utils.toArray("[data-scroll-text]").forEach((el) => {
      const { words } = SplitText.create(el, { type: "words" });
      gsap.fromTo(words, { opacity: 0.16 }, {
        opacity: 1, ease: "sine.inOut", duration: 0.6, stagger: 0.05,
        scrollTrigger: { trigger: el, start: "top 88%", end: "bottom 58%", scrub: 1.2 },
      });
    });

    // Blocks rise into place once, as their group enters the viewport.
    const from = touch ? { opacity: 0, y: 12 } : { opacity: 0, y: 12, filter: "blur(4px)" };
    const to = { opacity: 1, y: 0, ...(touch ? {} : { filter: "blur(0px)" }), ease: "power2.out", clearProps: "filter,transform" };
    gsap.utils.toArray("[data-rise-group]").forEach((group) => {
      gsap.fromTo(group.querySelectorAll("[data-rise]"), from, {
        ...to, duration: 0.5, stagger: 0.1,
        scrollTrigger: { trigger: group, start: "top 82%" },
      });
    });

    // Numbers count up when they come into view.
    gsap.utils.toArray("[data-count]").forEach((el) => {
      const target = Number(el.dataset.count);
      const decimals = Number(el.dataset.decimals || 0);
      const state = { value: 0 };
      const render = () => { el.textContent = state.value.toFixed(decimals); };
      render();
      gsap.to(state, { value: target, duration: 2, ease: "power2.out", onUpdate: render,
        scrollTrigger: { trigger: el, start: "top 90%" } });
    });

    window.addEventListener("load", () => ScrollTrigger.refresh());
  });

  mm.add("(prefers-reduced-motion: reduce)", () => {
    gsap.set("[data-blur-in], [data-rise]", { opacity: 1 });
  });
}

// Live demo: someone holds Right ⌘, rambles, lets go, and the cleaned text lands in the prompt.

const scenes = [
  {
    mode: "normal",
    words: "um so can you fix the login bug in auth dot ts, no wait, session dot ts, and then run the tests",
    drop: [0, 1, 9, 10, 11, 12, 13],
    out: "Can you fix the login bug in session.ts, then run the tests?",
    working: "Cleaning up…",
  },
  {
    mode: "ai",
    words: "activate AI prompting mode. okay so I want a history window, like, the last twenty, no, fifty dictations, raw and clean side by side, and keep it native AppKit",
    drop: [0, 1, 2, 3, 4, 5, 6, 7, 11, 14, 15],
    out: "Add a history window that shows the last 50 dictations, with the raw and cleaned text side by side.\n\nUse native AppKit.",
    working: "Writing the prompt…",
  },
];

function initDemo() {
  const root = document.querySelector("[data-demo]");
  if (!root) return;
  const said = root.querySelector(".said");
  const input = root.querySelector(".input");
  const pill = root.querySelector(".pill");
  const bars = [...pill.querySelectorAll("i")];
  const key = root.querySelector(".key");
  const status = root.querySelector("[data-status]");
  const caret = '<span class="caret"></span>';

  const showFinal = (scene) => {
    said.innerHTML = "";
    input.innerHTML = scene.out + caret;
    status.textContent = "Hold Right ⌘ to talk";
  };
  if (reduceMotion) { showFinal(scenes[0]); return; }

  let visible = false;
  new IntersectionObserver(([entry]) => { visible = entry.isIntersecting; }, { threshold: 0.2 }).observe(root);
  const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  const whenVisible = async () => { while (!visible || document.hidden) await wait(300); };

  let talking = false;
  let level = 0;
  const levels = bars.map(() => 0);
  const animateBars = () => {
    if (talking) level = Math.min(1, level * 0.6 + 0.25 + Math.random() * 0.55);
    else level *= 0.6;
    levels.shift();
    levels.push(level);
    bars.forEach((bar, i) => { bar.style.height = `${Math.max(3, levels[i] * 20)}px`; });
    requestAnimationFrame(() => setTimeout(animateBars, 55));
  };
  animateBars();

  const play = async (scene) => {
    await whenVisible();
    said.innerHTML = "";
    input.innerHTML = caret;
    pill.className = "pill" + (scene.mode === "ai" ? " ai" : "");
    status.textContent = "Hold Right ⌘ to talk";
    await wait(1100);

    key.classList.add("down");
    status.textContent = scene.mode === "ai" ? "Listening, AI prompting mode" : "Listening…";
    pill.classList.add("on");
    talking = true;
    const spans = scene.words.split(" ").map((word) => {
      const span = document.createElement("span");
      span.className = "w";
      span.textContent = word + " ";
      return span;
    });
    for (const span of spans) {
      said.appendChild(span);
      await wait(150 + Math.random() * 90);
    }
    await wait(350);

    talking = false;
    key.classList.remove("down");
    pill.classList.add("working");
    status.textContent = scene.working;
    await wait(350);
    scene.drop.forEach((i) => spans[i] && spans[i].classList.add("drop"));
    await wait(scene.mode === "ai" ? 1500 : 1000);

    pill.classList.remove("on");
    input.classList.add("flash");
    input.innerHTML = scene.out + caret;
    requestAnimationFrame(() => requestAnimationFrame(() => input.classList.remove("flash")));
    status.textContent = "Pasted";
    await wait(3600);
  };

  (async () => {
    for (let i = 0; ; i = (i + 1) % scenes.length) await play(scenes[i]);
  })();
}

function initCopy() {
  document.querySelectorAll("[data-copy]").forEach((button) => {
    const label = button.querySelector("[data-copy-label]") || button;
    const original = label.textContent;
    button.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(button.dataset.copy);
        label.textContent = "Copied";
      } catch {
        label.textContent = "Press ⌘C";
      }
      setTimeout(() => { label.textContent = original; }, 1400);
    });
  });
}

initMotion();
initDemo();
initCopy();
