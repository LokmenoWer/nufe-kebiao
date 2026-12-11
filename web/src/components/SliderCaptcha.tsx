import { useEffect, useRef, useState, type PointerEvent } from "react";
import { ArrowRight, RotateCw } from "lucide-react";
import { createTrackRecorder, KNOB_WIDTH, pieceWidth, SLIDER_WIDTH } from "../lib/slider.js";
import type { SliderChallenge } from "../types";
import { Spinner } from "./UI";

interface DragResult { canvasLength: number; moveLength: number; tracks: { a: number; b: number; c: number }[] }

export function SliderCaptcha({ challenge, onSubmit, onRefresh }: { challenge: SliderChallenge; onSubmit: (result: DragResult) => Promise<void>; onRefresh: () => Promise<void> }) {
  const [offset, setOffset] = useState(0);
  const [dragging, setDragging] = useState(false);
  const [busy, setBusy] = useState(false);
  const [pieceSize, setPieceSize] = useState(0);
  const trackRef = useRef<HTMLDivElement>(null);
  const recorder = useRef(createTrackRecorder());
  const pointer = useRef<number | null>(null);

  useEffect(() => {
    recorder.current.cancel();
    pointer.current = null;
    setOffset(0);
    setDragging(false);
    setBusy(false);
    setPieceSize(0);
  }, [challenge]);

  const point = (event: PointerEvent): [number, number] => {
    const width = trackRef.current?.getBoundingClientRect().width || SLIDER_WIDTH;
    const scale = SLIDER_WIDTH / width;
    return [event.clientX * scale, event.clientY * scale];
  };
  const start = (event: PointerEvent<HTMLDivElement>) => {
    if (busy || event.button > 0) return;
    event.preventDefault();
    pointer.current = event.pointerId;
    event.currentTarget.setPointerCapture(event.pointerId);
    recorder.current.start(...point(event));
    setDragging(true);
  };
  const move = (event: PointerEvent<HTMLDivElement>) => {
    if (event.pointerId !== pointer.current || !recorder.current.active) return;
    const next = recorder.current.move(...point(event));
    if (next !== null) setOffset(next);
  };
  const end = async (event: PointerEvent<HTMLDivElement>) => {
    if (event.pointerId !== pointer.current || !recorder.current.active) return;
    pointer.current = null;
    setDragging(false);
    const result = recorder.current.end(...point(event));
    if (!result) { setOffset(0); return; }
    setBusy(true);
    await onSubmit(result);
    setBusy(false);
  };

  return <div className={`slider-captcha ${dragging ? "is-dragging" : ""}`}>
    <div className="slider-stage">
      <img className="slider-bg" src={challenge.background} alt="滑块验证码背景" draggable={false} onLoad={(event) => {
        const piece = document.querySelector<HTMLImageElement>(".slider-piece");
        if (piece) setPieceSize(pieceWidth(event.currentTarget.naturalWidth, piece.naturalWidth));
      }} />
      <img className="slider-piece" src={challenge.piece} alt="" draggable={false} style={{ left: `${offset / SLIDER_WIDTH * 100}%`, width: `${pieceSize / SLIDER_WIDTH * 100}%` }} onLoad={(event) => {
        const bg = event.currentTarget.previousElementSibling as HTMLImageElement;
        setPieceSize(pieceWidth(bg.naturalWidth, event.currentTarget.naturalWidth));
      }} />
      <button className="slider-refresh" onClick={onRefresh} aria-label="换一张拼图" type="button"><RotateCw /></button>
    </div>
    <div className="slider-track" ref={trackRef}>
      <div className="slider-fill" style={{ width: `${(offset + 4) / SLIDER_WIDTH * 100}%` }} />
      <span>按住滑块向右拖动，补全拼图</span>
      <div className="slider-knob" role="slider" tabIndex={0} aria-label="按住向右拖动，把拼图移到缺口处" aria-valuemin={0} aria-valuemax={SLIDER_WIDTH - KNOB_WIDTH} aria-valuenow={Math.round(offset)} style={{ left: `${Math.max(0, offset - 1) / SLIDER_WIDTH * 100}%` }} onPointerDown={start} onPointerMove={move} onPointerUp={end} onPointerCancel={() => { recorder.current.cancel(); pointer.current = null; setDragging(false); setOffset(0); }}>
        {busy ? <Spinner /> : <ArrowRight />}
      </div>
    </div>
  </div>;
}
