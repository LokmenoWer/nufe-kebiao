import { useCallback, useEffect, useRef, useState } from "react";
import { api, errorMessage } from "../../api";
import { useFeedback } from "../../components/Feedback";
import type { SelectionLesson, SelectionTurn } from "../../types";

interface ManualCopy {
  name: string;
  command: string;
}

function fallbackCopyText(text: string) {
  const previous = document.activeElement;
  const area = document.createElement("textarea");
  area.value = text;
  area.readOnly = true;
  area.style.cssText = "position:fixed;left:-9999px;top:0;opacity:0";
  try {
    document.body.append(area);
    area.focus({ preventScroll: true });
    area.select();
    return document.execCommand("copy");
  } catch {
    return false;
  } finally {
    area.remove();
    if (previous instanceof HTMLElement) previous.focus({ preventScroll: true });
  }
}

// Safari requires clipboard.write in the original click handler, even
// though the command comes from an asynchronous request.
async function copyText(pending: Promise<string>) {
  if (typeof ClipboardItem !== "undefined" && navigator.clipboard?.write) {
    const blob = pending.then((text) => new Blob([text], { type: "text/plain" }));
    // On permission denial some browsers don't consume the item's promise.
    void blob.catch(() => {});
    await navigator.clipboard.write([new ClipboardItem({ "text/plain": blob })]);
    return true;
  }
  if (navigator.clipboard?.writeText) {
    await navigator.clipboard.writeText(await pending);
    return true;
  }
  return false;
}

export function useRequestCopy(turn: SelectionTurn, visible: boolean) {
  const [copying, setCopying] = useState<number | null>(null);
  const [copied, setCopied] = useState<number | null>(null);
  const [manual, setManual] = useState<ManualCopy | null>(null);
  const generation = useRef(0);
  const { toast } = useFeedback();

  useEffect(() => {
    setCopying(null);
    setCopied(null);
    setManual(null);
    return () => {
      generation.current++;
    };
  }, [visible]);

  useEffect(() => {
    if (copied == null) return;
    const timer = window.setTimeout(() => setCopied(null), 2000);
    return () => window.clearTimeout(timer);
  }, [copied]);

  const copy = useCallback(
    async (lesson: SelectionLesson) => {
      if (copying !== null) return;
      const request = generation.current;
      setCopying(lesson.id);
      setManual(null);
      setCopied(null);
      const pending = api
        .post<{ curl: string }>("api/course-selection/curl", {
          student_id: turn.student_id,
          turn_id: turn.id,
          lesson_id: lesson.id,
          schedule_group_id: lesson.schedule_group_id ?? null,
          course_pack: lesson.course_pack ?? null,
        })
        .then((data) => {
          if (request !== generation.current) throw new Error("已切换选课列表");
          if (!data?.curl) throw new Error("未能生成 cURL 命令");
          return data.curl;
        });

      try {
        const [command, written] = await Promise.all([pending, copyText(pending).catch(() => false)]);
        if (request !== generation.current) return;
        if (written || fallbackCopyText(command)) {
          setCopied(lesson.id);
          toast("已复制 cURL 请求（含当前登录凭证，请勿分享）", "success");
        } else {
          setManual({ name: lesson.name, command });
          toast("浏览器限制写入剪贴板，请手动复制 cURL", "info");
        }
      } catch (err) {
        if (request === generation.current) toast(errorMessage(err), "error");
      } finally {
        if (request === generation.current) setCopying(null);
      }
    },
    [copying, toast, turn.id, turn.student_id],
  );
  return { copy, copying, copied, manual, dismiss: () => setManual(null) };
}
