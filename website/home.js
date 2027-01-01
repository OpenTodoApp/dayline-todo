// The examples only change the preview. No task or input is stored.
(() => {
  "use strict";
  const $ = (s) => document.querySelector(s),
    all = (s) => [...document.querySelectorAll(s)];
  new ResizeObserver(([entry]) => {
    const { width: w, height: h } = entry.contentRect;
    if (!w || !h) return;
    const x = matchMedia("(max-width:670px)").matches ? 461 : 784;
    $("#sunshape").setAttribute(
      "transform",
      "translate(" + x + " 402) scale(1 " + (w * 700) / h / 1440 + ") translate(-784 -402)",
    );
  }).observe($(".horizon"));
  function select(selector, callback) {
    const buttons = all(selector + " button");
    buttons.forEach(
      (b, i) =>
        (b.onclick = () => {
          buttons.forEach((v, j) => v.setAttribute("aria-pressed", String(j === i)));
          callback(i);
        }),
    );
  }
  select(".showcase .switch", (index) => {
    const panels = all(".devicepanel"),
      old = panels.findIndex((p) => !p.hidden);
    panels.forEach((el, i) => (el.hidden = index !== i));
    showcase(panels[index], index < old ? -1 : 1);
  });
  const samples = [
    ["Call the plumber", "tomorrow at 9", "p1", "#Home", "Tomorrow, 9:00", "Priority 1", "Home"],
    ["Send the slides", "Friday at 2pm", "p2", "#Work", "Friday, 14:00", "Priority 2", "Work"],
    ["Blumen kaufen", "morgen um 10", "p3", "#Zuhause", "Morgen, 10:00", "Priorität 3", "Zuhause"],
  ];
  let choice = 0,
    saved = false;
  function sample(index, done = false) {
    choice = index;
    saved = done;
    const [title, date, priority, project, ...tags] = samples[choice];
    $("#demoLabel").textContent = done ? "Added to this preview" : "Try a sample task";
    $("#demoText").innerHTML = done
      ? title
      : title + " <mark>" + date + "</mark> <mark>" + priority + "</mark> <mark>" + project + "</mark>";
    $(".tags").innerHTML = tags.map((t) => "<span>" + t + "</span>").join("");
    $("#add use").setAttribute("href", "/img/icons.svg#" + (done ? "check" : "up"));
    $("#add").setAttribute("aria-label", done ? "Undo sample task" : "Add sample task");
    $("#restart").textContent = done ? "Undo" : "Reset";
    animateSample(done);
  }
  select(".examples", (i) => sample(i));
  all(".devicepanel").forEach((panel, index) => (panel.hidden = index !== 0));
  $("#add").onclick = () => sample(choice, !saved);
  $("#restart").onclick = () => (saved ? sample(choice) : $(".examples button").click());
  // Short, interruptible sequences. No animation timers run between interactions.
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  const fine = matchMedia("(hover: hover) and (pointer: fine)");
  const ease = "cubic-bezier(.2,.8,.24,1)";
  const animations = new Map();
  function play(el, frames, duration, delay = 0, easing = ease) {
    if (!el || reduced.matches || !el.animate) return;
    animations.get(el)?.cancel();
    const animation = el.animate(frames, { duration, delay, easing, fill: "backwards" });
    animations.set(el, animation);
    animation.onfinish = animation.oncancel = () => {
      if (animations.get(el) === animation) animations.delete(el);
    };
  }
  function rise(el, delay = 0, distance = 14) {
    play(
      el,
      [
        { opacity: 0.15, translate: "0 " + distance + "px" },
        { opacity: 1, translate: "0 0" },
      ],
      490,
      delay,
    );
  }
  const hero = $(".hero"),
    products = $(".devices");
  function resetDepth() {
    products.style.removeProperty("--px");
    products.style.removeProperty("--py");
  }
  reduced.addEventListener("change", () => {
    if (!reduced.matches) return;
    animations.forEach((a) => a.cancel());
    animations.clear();
    resetDepth();
  });
  hero.addEventListener("pointermove", (event) => {
    if (reduced.matches || !fine.matches || event.pointerType !== "mouse") return;
    const box = hero.getBoundingClientRect();
    products.style.setProperty("--px", ((event.clientX - box.left) / box.width - 0.5) * 10 + "px");
    products.style.setProperty("--py", ((event.clientY - box.top) / box.height - 0.5) * 9 + "px");
  });
  hero.addEventListener("pointerleave", resetDepth);
  function sunrise() {
    if (reduced.matches || $("#home").hidden) return;
    play(
      $("#sunrise"),
      [
        { transform: "translateY(142px)", opacity: 0.23 },
        { transform: "translateY(0)", opacity: 1 },
      ],
      1600,
      0,
      "cubic-bezier(.15,.55,.23,1)",
    );
    play($("#glowlight"), [{ opacity: 0.15 }, { opacity: 1 }], 1500);
    play($("#clouds"), [{ transform: "translateX(-86px)" }, { transform: "translateX(0)" }], 4300);
    play(
      $("#flock"),
      [
        { transform: "translate(-75px,32px)" },
        { transform: "translate(-30px,-5px)", offset: 0.52 },
        { transform: "translate(0,0)" },
      ],
      3800,
      0,
      "cubic-bezier(.25,.55,.38,1)",
    );
    play(
      $("#reflection"),
      [
        { opacity: 0, translate: "-14px 0" },
        { opacity: 0.9, offset: 0.46 },
        { opacity: 0.48, offset: 0.75 },
        { opacity: 0.72, translate: "0 0" },
      ],
      2400,
      370,
    );
    play(
      $(".devices .phone"),
      [
        { transform: "translate(8px,43px) rotate(11deg)", opacity: 1 },
        { transform: "translate(0,-3px) rotate(5.7deg)", opacity: 1, offset: 0.78 },
        { transform: "rotate(6deg)" },
      ],
      950,
      55,
    );
    play(
      $(".devices .watch"),
      [
        { transform: "translate(-12px,36px) rotate(-17deg)", opacity: 1 },
        { transform: "translate(0,-4px) rotate(-8deg)", opacity: 1, offset: 0.76 },
        { transform: "rotate(-9deg)" },
      ],
      880,
      200,
    );
    play(
      $(".pitch h1"),
      [
        { opacity: 0.9, translate: "0 10px" },
        { opacity: 1, translate: "0 0" },
      ],
      580,
    );
    play($(".pitch em"), [{ color: "var(--high)" }, { color: "var(--iris)" }], 750, 120);
    play($("#replay svg"), [{ transform: "rotate(-300deg)" }, { transform: "rotate(0)" }], 750);
  }
  $("#replay").onclick = sunrise;
  function animateSample(done) {
    const button = $("#add");
    button.classList.toggle("saved", done);
    if (done) {
      play(
        button,
        [{ scale: 1 }, { scale: 0.82, offset: 0.2 }, { scale: 1.16, offset: 0.51 }, { scale: 1 }],
        420,
      );
      rise($("#demoLabel"), 0, 5);
      play(
        $("#demoText"),
        [
          { opacity: 0.4, translate: "0 5px" },
          { opacity: 1, translate: "0 0" },
        ],
        300,
      );
      return;
    }
    all("#demoText mark").forEach((el, i) => {
      play(
        el,
        [
          { backgroundSize: "0% 100%", color: "var(--fg)" },
          { backgroundSize: "100% 100%", color: "var(--iris)" },
        ],
        300,
        i * 135,
      );
    });
    all(".tags span").forEach((el, i) =>
      play(
        el,
        [
          { opacity: 0, transform: "translateY(-8px) scale(.92)" },
          { opacity: 1, transform: "none" },
        ],
        340,
        100 + i * 135,
      ),
    );
  }
  function showcase(panel, direction = 1) {
    const visual = panel.firstElementChild;
    play(
      visual,
      [
        { opacity: 0, transform: "translateX(" + 20 * direction + "px) scale(.97)" },
        { opacity: 1, transform: "none" },
      ],
      450,
    );
    rise(panel.querySelector(".description"), 55, 9);
    panel
      .querySelectorAll("kbd")
      .forEach((key, i) =>
        play(
          key,
          [
            { translate: "0 0" },
            { translate: "0 3px", backgroundColor: "var(--lilac)", boxShadow: "none", offset: 0.28 },
            { translate: "0 0" },
          ],
          480,
          420 + i * 90,
        ),
      );
  }
  if ("IntersectionObserver" in window) {
    const once = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue;
          const el = entry.target;
          once.unobserve(el);
          if (el.matches(".demo")) animateSample(saved);
          else if (el.matches(".showcase .switch")) showcase($(".devicepanel:not([hidden])"));
          else rise(el);
        }
      },
      { threshold: 0.18 },
    );
    all(
      ".quick>div:first-child,.demo,.showcase .switch,.points>div,.trust>div:first-child,.end .wrap",
    ).forEach((el) => once.observe(el));
  }
  const viewer = $("#screenshot");
  if (viewer.showModal) {
    all(".scene").forEach((link) => {
      link.setAttribute("aria-haspopup", "dialog");
      link.onclick = (event) => {
        if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
        event.preventDefault();
        const source = link.querySelector(document.body.classList.contains("dark") ? ".night" : ".lit");
        const screen = new Image();
        screen.src = source.src;
        screen.alt = source.alt;
        viewer.append(screen);
        viewer.showModal();
      };
    });
    viewer.onclose = () => viewer.querySelector("img")?.remove();
    viewer.onclick = (event) => {
      if (event.target === viewer) viewer.close();
    };
  }
  // Preserve incoming links to the previous feature sections.
  function featureLink() {
    if (location.hash === "#how") {
      location.replace("/start");
      return;
    }
    const hash = location.hash === "#upcoming" ? "#today" : location.hash;
    const index = all(".devicepanel").findIndex((p) => "#" + p.id === hash);
    if (index >= 0) {
      all(".showcase .switch button")[index].click();
      $("#devices").scrollIntoView();
    }
  }
  window.addEventListener("hashchange", featureLink);
  featureLink();
  if (!location.hash || location.hash === "#home") sunrise();
})();
