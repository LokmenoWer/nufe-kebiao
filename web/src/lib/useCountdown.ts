import { useEffect, useState } from "react";

// Timers may be throttled in background tabs. Measure elapsed time against the deadline.
export function useCountdown() {
  const [deadline, setDeadline] = useState(0);
  const [seconds, setSeconds] = useState(0);
  useEffect(() => {
    if (!deadline) return;
    function tick() {
      const left = Math.max(0, Math.ceil((deadline - Date.now()) / 1000));
      setSeconds(left);
      if (!left) setDeadline(0);
    }
    const timer = window.setInterval(tick, 1000);
    document.addEventListener("visibilitychange", tick);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", tick);
    };
  }, [deadline]);
  function start(duration: number) {
    setDeadline(duration > 0 ? Date.now() + duration * 1000 : 0);
    setSeconds(Math.max(0, Math.ceil(duration)));
  }
  return [seconds, start] as const;
}
