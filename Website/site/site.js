{
  // The page list starts open so it works without JavaScript. Fold it away on phones.
  const pages = document.querySelector(".side details");
  const narrow = matchMedia("(max-width: 760px)");
  const fold = () => { pages.open = !narrow.matches; };
  narrow.addEventListener("change", fold);
  fold();

  for (const block of document.querySelectorAll(".code")) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "copy";
    button.textContent = "Copy";
    button.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(block.querySelector("code").textContent);
        button.textContent = "Copied";
      } catch {
        button.textContent = "Couldn't copy";
      }
      setTimeout(() => { button.textContent = "Copy"; }, 1600);
    });
    block.append(button);
  }

  // Mark the section being read in the contents list.
  const entries = [...document.querySelectorAll(".contents a")];
  const headings = entries.map((entry) => document.getElementById(decodeURIComponent(entry.hash.slice(1))));
  const mark = () => {
    let current = 0;
    headings.forEach((heading, index) => { if (heading.getBoundingClientRect().top < 120) current = index; });
    entries.forEach((entry, index) => entry.classList.toggle("here", index === current));
  };
  if (entries.length) {
    addEventListener("scroll", mark, { passive: true });
    mark();
  }

  const input = document.getElementById("search");
  const results = document.getElementById("results");
  const close = () => { results.hidden = true; };
  const search = () => {
    const words = input.value.toLowerCase().split(/\s+/).filter(Boolean);
    results.replaceChildren();
    results.hidden = !words.length;
    if (!words.length) return;
    const matches = [];
    for (const section of window.searchIndex) {
      const title = section.title.toLowerCase();
      const text = section.text.toLowerCase();
      if (!words.every((word) => title.includes(word) || text.includes(word))) continue;
      matches.push([words.filter((word) => title.includes(word)).length, section]);
    }
    matches.sort((a, b) => b[0] - a[0]);
    for (const [, section] of matches.slice(0, 12)) {
      const link = document.createElement("a");
      link.href = section.url;
      link.textContent = section.title;
      const detail = document.createElement("span");
      const found = section.text.toLowerCase().indexOf(words.find((word) => section.text.toLowerCase().includes(word)) ?? "");
      const start = Math.max(0, found - 40);
      detail.textContent = `${section.page}: ${start ? "…" : ""}${section.text.slice(start, start + 110)}…`;
      link.append(detail);
      const item = document.createElement("li");
      item.append(link);
      results.append(item);
    }
    if (!matches.length) {
      const item = document.createElement("li");
      item.className = "none";
      item.textContent = "Nothing found. Try a different word.";
      results.append(item);
    }
  };
  input.addEventListener("input", search);
  input.addEventListener("focus", search);
  results.addEventListener("click", close);
  document.addEventListener("click", (event) => { if (!event.target.closest(".find")) close(); });
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && !results.hidden) { input.focus(); close(); }
    if (event.key === "Enter" && event.target === input) results.querySelector("a")?.click();
    if (event.key === "/" && !event.target.closest("input, textarea")) { event.preventDefault(); input.focus(); }
  });
}
