for (const button of document.querySelectorAll(".install-command button")) {
  button.addEventListener("click", async () => {
    const label = button.textContent;
    try {
      await navigator.clipboard.writeText(button.previousElementSibling.textContent);
      button.textContent = button.dataset.copied;
    } catch {
      button.textContent = button.dataset.failed;
    }
    setTimeout(() => (button.textContent = label), 1600);
  });
}

const steps = [...document.querySelectorAll(".step")];
const layers = [...document.querySelectorAll(".layer")];
const dots = [...document.querySelectorAll(".stage-progress button")];
const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;

function load(layer) {
  for (const media of layer?.querySelectorAll("[data-src]") ?? []) {
    media.src = media.dataset.src;
    media.removeAttribute("data-src");
  }
}

function activate(index) {
  steps.forEach((step, i) => step.classList.toggle("is-active", i === index));
  dots.forEach((dot, i) => dot.setAttribute("aria-current", i === index));
  layers.forEach((layer, i) => {
    const on = i === index;
    layer.classList.toggle("is-active", on);
    layer.setAttribute("aria-hidden", !on);
    if (on) load(layer);
    for (const video of layer.querySelectorAll("video")) {
      if (on && !calm) void video.play().catch(() => {});
      else video.pause();
    }
  });
  load(layers[index + 1]);
}

if (steps.length) {
  for (const video of document.querySelectorAll(".layer video")) video.controls = true;
  const observer = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) if (entry.isIntersecting) activate(steps.indexOf(entry.target));
    },
    { rootMargin: "-45% 0px -45% 0px" },
  );
  steps.forEach((step) => observer.observe(step));
  dots.forEach((dot, i) => dot.addEventListener("click", () => steps[i].scrollIntoView({ block: "center" })));
  activate(0);
}

// Light that follows the pointer across the tools grid.
const tools = document.querySelector(".tools");
tools?.addEventListener("pointermove", (event) => {
  const box = tools.getBoundingClientRect();
  tools.style.setProperty("--mx", `${event.clientX - box.left}px`);
  tools.style.setProperty("--my", `${event.clientY - box.top}px`);
});
