// Draws a picture, then lights the bars from it the way the app does: six areas down
// each edge, 12% of the width deep, averaged in linear light and smoothed over 0.1 seconds.
{
  const zones = 6;
  const depth = 0.12;
  const screen = document.getElementById("screen");
  const paint = screen.getContext("2d", { willReadFrequently: true });
  const glow = document.getElementById("glow").getContext("2d");
  const width = screen.width;
  const height = screen.height;
  const bars = ["left", "right"].map((id) => {
    const bar = document.getElementById(id);
    return Array.from({ length: zones }, () => bar.appendChild(document.createElement("i")));
  });
  const toLinear = Array.from({ length: 256 }, (_, value) => {
    const encoded = value / 255;
    return encoded > 0.04045 ? ((encoded + 0.055) / 1.055) ** 2.4 : encoded / 12.92;
  });
  const toByte = (value) => Math.round(255 * (value > 0.0031308 ? 1.055 * value ** (1 / 2.4) - 0.055 : 12.92 * value));

  const fill = (stops, top = 0, bottom = height) => {
    const gradient = paint.createLinearGradient(0, top, 0, bottom);
    stops.forEach((colour, index) => gradient.addColorStop(index / (stops.length - 1), colour));
    paint.fillStyle = gradient;
    paint.fillRect(0, top, width, bottom - top);
  };
  const disc = (x, y, radius, colour) => {
    paint.fillStyle = colour;
    paint.beginPath();
    paint.arc(x, y, radius, 0, 7);
    paint.fill();
  };
  const ridge = (base, size, shift, colour) => {
    paint.fillStyle = colour;
    paint.beginPath();
    paint.moveTo(0, height);
    for (let x = 0; x <= width; x += 4) {
      paint.lineTo(x, base + size * (Math.sin((x + shift) / 38) + 0.5 * Math.sin((x + shift) / 17)));
    }
    paint.lineTo(width, height);
    paint.fill();
  };

  const scenes = {
    sunset(time) {
      fill(["#2b2a7c", "#c23a86", "#ff7a3d", "#ffd166"], 0, 125);
      const x = width / 2 + 125 * Math.sin(time / 5);
      disc(x, 92, 34, "#ffb347");
      disc(x, 92, 25, "#fff1b8");
      ridge(112, 9, time * 8, "#9c2f74");
      ridge(134, 10, 90 + time * 18, "#5a1f63");
      ridge(158, 8, 200 + time * 34, "#26103f");
    },
    reef(time) {
      fill(["#7ff0ea", "#12a5c9", "#0a4f9e", "#0a1f5c"]);
      for (let index = 0; index < 7; index++) {
        const sway = 5 * Math.sin(time * 1.4 + index);
        const x = 10 + index * 50;
        paint.strokeStyle = ["#ff5d8f", "#ff9f45", "#b15cff"][index % 3];
        paint.lineWidth = 15;
        paint.lineCap = "round";
        paint.beginPath();
        paint.moveTo(x, height + 10);
        paint.quadraticCurveTo(x, 150, x + sway, 122 + 12 * (index % 3));
        paint.stroke();
      }
      for (let index = 0; index < 4; index++) {
        const x = ((time * (26 + index * 7) + index * 110) % (width + 90)) - 45;
        const y = 34 + index * 24 + 5 * Math.sin(time * 2 + index);
        const colour = ["#ffd23f", "#ff6b35", "#fff3d6", "#ff4f79"][index];
        paint.fillStyle = colour;
        paint.beginPath();
        paint.moveTo(x - 16, y);
        paint.lineTo(x - 31, y - 11);
        paint.lineTo(x - 31, y + 11);
        paint.fill();
        paint.beginPath();
        paint.ellipse(x, y, 21, 11, 0, 0, 7);
        paint.fill();
        disc(x + 11, y - 2, 2.4, "#0a1f5c");
      }
    },
    arcade(time) {
      const columns = 16;
      const size = width / columns;
      paint.fillStyle = "#0b0620";
      paint.fillRect(0, 0, width, height);
      for (let column = 0; column < columns; column++) {
        for (let row = 0; row < 9; row++) {
          const wave = Math.sin(column * 0.55 + time * 1.3) + Math.cos(row * 0.8 - time);
          paint.fillStyle = `hsl(${190 + 75 * wave + 90 * Math.sin(time / 3)} 95% ${46 + 12 * wave}%)`;
          paint.fillRect(column * size + 1, row * size + 1, size - 2, size - 2);
        }
      }
    },
  };

  const average = (x, y, areaWidth, areaHeight) => {
    const { data } = paint.getImageData(x, y, areaWidth, areaHeight);
    const sum = [0, 0, 0];
    for (let index = 0; index < data.length; index += 4) {
      for (let channel = 0; channel < 3; channel++) sum[channel] += toLinear[data[index + channel]];
    }
    return sum.map((value) => (value * 4) / data.length);
  };

  let current = null;
  const light = (elapsed) => {
    const edge = Math.round(width * depth);
    const zoneHeight = height / zones;
    const target = [0, width - edge].map((x) =>
      Array.from({ length: zones }, (_, zone) => average(x, zone * zoneHeight, edge, zoneHeight)));
    const blend = current ? 1 - Math.exp(-elapsed / 0.1) : 1;
    current = target.map((side, s) => side.map((colour, z) => colour.map((value, c) => {
      const before = current?.[s][z][c] ?? value;
      return before + (value - before) * blend;
    })));
    const { width: glowWidth, height: glowHeight } = glow.canvas;
    glow.clearRect(0, 0, glowWidth, glowHeight);
    glow.globalCompositeOperation = "source-over";
    current.forEach((side, s) => side.forEach((colour, zone) => {
      const rgb = colour.map(toByte).join(" ");
      bars[s][zone].style.background = `rgb(${rgb})`;
      // Drawn tiny and scaled up, which softens it without a costly blur.
      const x = s ? glowWidth * 0.93 : glowWidth * 0.07;
      const y = glowHeight * (0.2 + (0.56 * (zone + 0.5)) / zones);
      const spread = glow.createRadialGradient(x, y, 0, x, y, 13);
      spread.addColorStop(0, `rgb(${rgb} / .5)`);
      spread.addColorStop(1, `rgb(${rgb} / 0)`);
      glow.fillStyle = spread;
      glow.fillRect(0, 0, glowWidth, glowHeight);
    }));
  };

  let scene = "sunset";
  let time = 2;
  let last = 0;
  let playing = !matchMedia("(prefers-reduced-motion: reduce)").matches;
  let visible = true;
  let request = 0;
  const draw = (elapsed) => { scenes[scene](time); light(elapsed); };
  const frame = (now) => {
    request = 0;
    if (!playing || !visible) return;
    if (now - last >= 32) {
      const elapsed = Math.min(0.1, (now - last) / 1000);
      last = now;
      time += elapsed;
      draw(elapsed);
    }
    request = requestAnimationFrame(frame);
  };
  const run = () => { if (!request) request = requestAnimationFrame(frame); };

  const play = document.getElementById("play");
  const label = () => { play.textContent = playing ? "Pause" : "Play"; };
  play.addEventListener("click", () => { playing = !playing; label(); run(); });
  const choices = [...document.querySelectorAll("[data-scene]")];
  for (const choice of choices) {
    choice.addEventListener("click", () => {
      scene = choice.dataset.scene;
      for (const other of choices) other.setAttribute("aria-pressed", String(other === choice));
      if (!playing) { current = null; draw(0); }
    });
  }
  const watcher = new IntersectionObserver(([entry]) => { visible = entry.isIntersecting; run(); });
  watcher.observe(screen);
  label();
  draw(0);
  run();
}
