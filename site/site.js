// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
// The radios and their labels also work with scripts disabled.
(() => {
  const toggle = document.querySelector("[data-toggle]");
  const states = document.querySelectorAll('input[name="demo"]');
  const revealed = document.getElementById("revealed");
  const hidden = document.getElementById("after");
  const sync = () => toggle.setAttribute("aria-pressed", String(revealed.checked));
  for (const state of states) state.addEventListener("change", sync);
  toggle.addEventListener("click", () => {
    (revealed.checked ? hidden : revealed).click();
  });
  sync();
  toggle.hidden = false;
})();
