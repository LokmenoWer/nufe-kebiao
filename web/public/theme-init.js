(() => {
  let mode = "auto";
  try { mode = localStorage.getItem("kb_theme") || "auto"; } catch { /* use system preference */ }
  const dark = mode === "dark" || (mode === "auto" && matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.dataset.theme = dark ? "dark" : "light";
  document.documentElement.style.colorScheme = dark ? "dark" : "light";
})();
