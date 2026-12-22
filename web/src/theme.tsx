import { createContext, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
import type { ThemeMode, UiStyle } from "./types";

interface ThemeContextValue {
  uiStyle: UiStyle;
  setUiStyle: (style: UiStyle) => void;
  mode: ThemeMode;
  setMode: (mode: ThemeMode) => void;
  resolved: "light" | "dark";
}

const ThemeContext = createContext<ThemeContextValue | null>(null);

function storedStyle(): UiStyle {
  try {
    return localStorage.getItem("kb_ui_style") === "sketch" ? "sketch" : "modern";
  } catch {
    return "modern";
  }
}
function storedMode(): ThemeMode {
  try {
    const value = localStorage.getItem("kb_theme");
    return value === "light" || value === "dark" ? value : "auto";
  } catch {
    return "auto";
  }
}

export function ThemeProvider({ children }: { children: ReactNode }) {
  const [uiStyle, setUiStyle] = useState<UiStyle>(storedStyle);
  const [mode, setMode] = useState<ThemeMode>(storedMode);
  const [systemDark, setSystemDark] = useState(() => matchMedia("(prefers-color-scheme: dark)").matches);
  const resolved = mode === "auto" ? (systemDark ? "dark" : "light") : mode;

  useEffect(() => {
    const media = matchMedia("(prefers-color-scheme: dark)");
    const update = () => setSystemDark(media.matches);
    media.addEventListener("change", update);
    return () => media.removeEventListener("change", update);
  }, []);

  useEffect(() => {
    document.documentElement.dataset.ui = uiStyle;
    document.documentElement.dataset.theme = resolved;
    document.documentElement.style.colorScheme = resolved;
    const color =
      uiStyle === "sketch"
        ? resolved === "dark"
          ? "#2d2c27"
          : "#f6efdf"
        : resolved === "dark"
          ? "#101827"
          : "#f5f7fc";
    document.querySelector('meta[name="theme-color"]')?.setAttribute("content", color);
    try {
      localStorage.setItem("kb_ui_style", uiStyle);
      localStorage.setItem("kb_theme", mode);
    } catch {
      /* preference persistence is optional */
    }
  }, [uiStyle, mode, resolved]);

  const value = useMemo(() => ({ uiStyle, setUiStyle, mode, setMode, resolved }), [uiStyle, mode, resolved]);
  return <ThemeContext.Provider value={value}>{children}</ThemeContext.Provider>;
}

export function useTheme() {
  const value = useContext(ThemeContext);
  if (!value) throw new Error("useTheme must be used within ThemeProvider");
  return value;
}
