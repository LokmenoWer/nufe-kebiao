import { useEffect, useId, useRef, useState, type HTMLAttributes, type PointerEvent } from "react";
import { createRefractionMap } from "../lib/liquidGlass.js";
import { cx } from "./UI";

interface LiquidGlassProps extends HTMLAttributes<HTMLDivElement> {
  radius?: number;
}

function refractionSupport() {
  const chromium = /(?:Chrome|Chromium|Edg)\//.test(navigator.userAgent);
  return chromium && CSS.supports("backdrop-filter", 'url("#liquid-glass")');
}

export function LiquidGlass({
  radius = 999,
  className,
  children,
  style,
  onPointerMove,
  ...props
}: LiquidGlassProps) {
  const root = useRef<HTMLDivElement>(null);
  const filterId = `liquid-${useId().replace(/:/g, "")}`;
  const [size, setSize] = useState({ width: 0, height: 0 });
  const [map, setMap] = useState<{ url: string; displacement: number } | null>(null);
  const [enabled, setEnabled] = useState(false);

  useEffect(() => {
    const reduced = matchMedia("(prefers-reduced-transparency: reduce)");
    const update = () => setEnabled(refractionSupport() && !reduced.matches);
    update();
    reduced.addEventListener("change", update);
    return () => reduced.removeEventListener("change", update);
  }, []);

  useEffect(() => {
    if (!root.current) return;
    const element = root.current;
    const measure = () => {
      const rect = element.getBoundingClientRect();
      setSize({ width: Math.round(rect.width), height: Math.round(rect.height) });
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    return () => observer.disconnect();
  }, []);

  useEffect(() => {
    if (!enabled || !size.width || !size.height) {
      setMap(null);
      return;
    }
    const result = createRefractionMap(size.width, size.height, radius);
    const canvas = document.createElement("canvas");
    canvas.width = result.width;
    canvas.height = result.height;
    const context = canvas.getContext("2d");
    if (!context) return;
    context.putImageData(new ImageData(result.pixels, result.width, result.height), 0, 0);
    setMap({ url: canvas.toDataURL("image/png"), displacement: result.displacement });
  }, [enabled, size.width, size.height, radius]);

  const move = (event: PointerEvent<HTMLDivElement>) => {
    const rect = event.currentTarget.getBoundingClientRect();
    event.currentTarget.style.setProperty(
      "--glass-x",
      `${((event.clientX - rect.left) / rect.width) * 100}%`,
    );
    event.currentTarget.style.setProperty(
      "--glass-y",
      `${((event.clientY - rect.top) / rect.height) * 100}%`,
    );
    onPointerMove?.(event);
  };

  return (
    <div
      ref={root}
      className={cx("liquid-glass", enabled && map && "is-refracting", className)}
      style={{
        ...style,
        borderRadius: radius,
        ...(enabled && map
          ? {
              backdropFilter: `url(#${filterId}) blur(1px)`,
              WebkitBackdropFilter: `url(#${filterId}) blur(1px)`,
            }
          : {}),
      }}
      onPointerMove={move}
      {...props}
    >
      {enabled && map && (
        <svg className="liquid-filter" width={size.width} height={size.height} aria-hidden="true">
          <filter
            id={filterId}
            filterUnits="userSpaceOnUse"
            x="0"
            y="0"
            width={size.width}
            height={size.height}
            colorInterpolationFilters="sRGB"
          >
            <feImage
              href={map.url}
              x="0"
              y="0"
              width={size.width}
              height={size.height}
              preserveAspectRatio="none"
              result="refraction-map"
            />
            <feDisplacementMap
              in="SourceGraphic"
              in2="refraction-map"
              scale={map.displacement}
              xChannelSelector="R"
              yChannelSelector="G"
            />
          </filter>
        </svg>
      )}
      <span className="liquid-glint" aria-hidden="true" />
      {children}
    </div>
  );
}
