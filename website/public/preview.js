import { avatars } from "./avatars.js";

const picker = document.querySelector(".preview fieldset");
const face = document.querySelector(".device .face");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
const colors = {
  mint: ["#139c71", "#67ffbe"],
  amber: ["#cd6813", "#ffb642"],
  lavender: ["#8365da", "#bcabff"],
  ice: ["#2276c3", "#a4dcff"],
};

function pixelPath(rows) {
  let path = "";
  rows.forEach((row, y) => {
    for (let x = 0; x < 12; x++) {
      if (row & (0x800 >> x)) path += `M${x} ${y}h1v1h-1z`;
    }
  });
  return path;
}

let timer;
function play(avatar) {
  clearTimeout(timer);
  const paths = avatar.frames.map(pixelPath);
  face.setAttribute("fill", colors[avatar.color][1]);
  function draw(index) {
    const [pose, x, y] = avatar.steps[index];
    face.setAttribute("d", paths[pose]);
    face.setAttribute("transform", `translate(${20 + x} ${51 + y}) scale(8)`);
    if (!reducedMotion.matches && index + 1 < avatar.steps.length) {
      timer = setTimeout(() => draw(index + 1), 100);
    }
  }
  draw(0);
}

for (const [index, avatar] of avatars.entries()) {
  const label = document.createElement("label");
  const input = document.createElement("input");
  input.type = "radio";
  input.name = "face";
  input.value = avatar.name.toLowerCase();
  input.checked = index === 0;
  input.addEventListener("click", () => play(avatar));
  const icon = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  icon.setAttribute("viewBox", "0 0 12 12");
  icon.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(icon.namespaceURI, "path");
  path.setAttribute("d", pixelPath(avatar.frames[0]));
  path.setAttribute("fill", colors[avatar.color][0]);
  icon.append(path);
  label.append(input, icon, avatar.name);
  picker.append(label);
}

function previewSelection() {
  play(avatars[Array.from(picker.elements).findIndex(input => input.checked)]);
}
picker.hidden = false;
document.querySelector(".device .fallback").remove();
reducedMotion.addEventListener("change", previewSelection);
previewSelection();
