// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
(() => {
  const toggle = document.querySelector("[data-toggle]");
  const states = document.querySelectorAll('input[name="demo"]');
  const revealed = document.getElementById("revealed");
  const hidden = document.getElementById("after");
  const search = document.getElementById("search");
  const query = document.querySelector(".query input");
  const items = Array.from(document.querySelectorAll(".lookup li"));
  const list = document.querySelector(".lookup ul");
  const empty = document.querySelector(".empty");
  const results = document.querySelector("[data-results]");

  const tray = document.querySelector(".tray");
  const selection = document.querySelector("[data-selection]");
  let current;

  function highlight(item) {
    if (current) current.setAttribute("aria-selected", "false");
    current = item;
    if (!current) return query.removeAttribute("aria-activedescendant");
    current.setAttribute("aria-selected", "true");
    query.setAttribute("aria-activedescendant", current.id);
    // Keep keyboard navigation inside the list without moving the entire page.
    const top = current.offsetTop - list.offsetTop;
    if (top < list.scrollTop) list.scrollTop = top;
    if (top + current.offsetHeight > list.scrollTop + list.clientHeight) {
      list.scrollTop = top + current.offsetHeight - list.clientHeight;
    }
  }
  function filter() {
    const term = query.value.trim().toLowerCase();
    for (const item of items) item.hidden = !item.dataset.name.toLowerCase().includes(term);
    const matches = items.filter(item => !item.hidden);
    highlight(matches[0]);
    empty.hidden = matches.length > 0;
    results.textContent = matches.length === 1 ? "1 match" : matches.length + " matches";
  }
  function sync() {
    toggle.setAttribute("aria-pressed", String(revealed.checked));
    tray.querySelector(".found")?.classList.remove("found");
    selection.textContent = "";
    query.setAttribute("aria-expanded", String(search.checked));
    if (search.checked) filter();
  }
  function showItem(item) {
    if (!item) return;
    revealed.click();
    tray.children[items.indexOf(item)].classList.add("found");
    selection.textContent = item.dataset.name + " is highlighted in the Rebrab Bar.";
    revealed.focus({ preventScroll: true });
  }
  for (const state of states) state.addEventListener("change", sync);
  toggle.addEventListener("click", () => (revealed.checked ? hidden : revealed).click());
  document.getElementById("desc-search").textContent = "Type part of a name. Choose a result to find it in the row.";
  list.setAttribute("role", "listbox");
  list.setAttribute("aria-label", "Sample icons");
  items.forEach((item, index) => {
    item.id = "result-" + index;
    item.setAttribute("role", "option");
    item.addEventListener("click", () => showItem(item));
  });
  query.readOnly = false;
  query.setAttribute("role", "combobox");
  query.setAttribute("aria-controls", list.id);
  query.setAttribute("aria-autocomplete", "list");
  query.addEventListener("input", filter);
  query.addEventListener("focus", () => query.select());
  query.addEventListener("keydown", event => {
    if (event.isComposing) return;
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      const matches = items.filter(item => !item.hidden);
      if (!matches.length) return;
      const step = event.key === "ArrowDown" ? 1 : -1;
      highlight(matches[(matches.indexOf(current) + step + matches.length) % matches.length]);
    } else if (event.key === "Enter") {
      event.preventDefault();
      showItem(current);
    } else if (event.key === "Escape") {
      event.preventDefault();
      if (query.value) {
        query.value = "";
        filter();
      } else {
        revealed.click();
        revealed.focus({ preventScroll: true });
      }
    }
  });
  sync();
  toggle.hidden = false;

  // The link opens the file directly with JavaScript off. No video is requested on page load.
  const link = document.getElementById("film");
  const dialog = document.querySelector("dialog");
  if (typeof dialog.showModal !== "function") return;
  const video = dialog.querySelector("video");
  const fallback = dialog.querySelector(".fallback");
  link.setAttribute("aria-haspopup", "dialog");
  link.addEventListener("click", event => {
    if (event.button || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    event.preventDefault();
    // Pick the camera framing once. Rotating the device must not restart the music.
    const portrait = window.innerHeight > window.innerWidth && Boolean(link.dataset.portrait);
    const source = portrait ? link.dataset.portrait : link.getAttribute("href");
    dialog.classList.toggle("portrait", portrait);
    fallback.setAttribute("href", source);
    fallback.download = portrait ? "Rebrab-portrait.mp4" : "Rebrab.mp4";
    fallback.hidden = true;
    dialog.showModal();
    video.src = source;
    video.play().catch(() => { /* Native play controls remain available. */ });
  });
  video.addEventListener("error", () => {
    if (dialog.open && video.error && video.hasAttribute("src")) fallback.hidden = false;
  });
  dialog.querySelector("button").addEventListener("click", () => dialog.close());
  dialog.addEventListener("click", event => {
    if (event.target === dialog) dialog.close();
  });
  dialog.addEventListener("close", () => {
    if (dialog.open) return;
    video.pause();
    video.removeAttribute("src");
    video.load();
    fallback.hidden = true;
  });
})();
