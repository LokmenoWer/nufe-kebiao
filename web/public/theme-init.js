(() => {
  let style = "modern";
  let mode = "auto";
  try {
    style = localStorage.getItem("kb_ui_style") === "sketch" ? "sketch" : "modern";
    mode = localStorage.getItem("kb_theme") || "auto";
  } catch { /* use defaults */ }
  const dark = mode === "dark" || (mode === "auto" && matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.dataset.ui = style;
  document.documentElement.dataset.theme = dark ? "dark" : "light";
  document.documentElement.style.colorScheme = dark ? "dark" : "light";
})();
