import { useLayoutEffect, useRef, useState, type PointerEvent } from "react";
import { ArrowRight, RotateCw } from "lucide-react";
import { createTrackRecorder, KNOB_WIDTH, pieceWidth, SLIDER_WIDTH } from "../lib/slider.js";
import type { SliderChallenge } from "../types";
import { Spinner } from "./UI";

interface DragResult {
  canvasLength: number;
  moveLength: number;
  tracks: { a: number; b: number; c: number }[];
}

export function SliderCaptcha({
  challenge,
  onSubmit,
  onRefresh,
}: {
  challenge: SliderChallenge;
  onSubmit: (result: DragResult) => Promise<void>;
  onRefresh: () => Promise<void>;
}) {
  const [offset, setOffset] = useState(0);
  const [dragging, setDragging] = useState(false);
  const [busy, setBusy] = useState(false);
  const [pieceSize, setPieceSize] = useState(0);
  const trackRef = useRef<HTMLDivElement>(null);
  const recorder = useRef(createTrackRecorder());
  const pointer = useRef<number | null>(null);

  const background = useRef<HTMLImageElement>(null);
  const piece = useRef<HTMLImageElement>(null);

  function measureImages() {
    setPieceSize(pieceWidth(background.current?.naturalWidth ?? 0, piece.current?.naturalWidth ?? 0));
  }

  useLayoutEffect(() => {
    recorder.current.cancel();
    pointer.current = null;
    setOffset(0);
    setDragging(false);
    measureImages();
  }, [challenge]);

  const point = (event: PointerEvent): [number, number] => {
    const width = trackRef.current?.getBoundingClientRect().width || SLIDER_WIDTH;
    const scale = SLIDER_WIDTH / width;
    return [event.clientX * scale, event.clientY * scale];
  };
  const start = (event: PointerEvent<HTMLDivElement>) => {
    if (busy || pointer.current !== null || event.button > 0) return;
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
    if (!result) {
      setOffset(0);
      return;
    }
    await perform(() => onSubmit(result));
  };

  async function perform(action: () => Promise<void>) {
    setBusy(true);
    try {
      await action();
    } finally {
      setBusy(false);
      setOffset(0);
    }
  }

  return (
    <div className={`slider-captcha ${dragging ? "is-dragging" : ""}`}>
      <div className="slider-stage">
        <img
          className="slider-bg"
          src={challenge.background}
          alt="滑块验证码背景"
          draggable={false}
          ref={background}
          onLoad={measureImages}
        />
        <img
          className="slider-piece"
          src={challenge.piece}
          alt=""
          draggable={false}
          style={{ left: `${(offset / SLIDER_WIDTH) * 100}%`, width: `${(pieceSize / SLIDER_WIDTH) * 100}%` }}
          ref={piece}
          onLoad={measureImages}
        />
        <button
          className="slider-refresh"
          disabled={busy || dragging}
          onClick={() => void perform(onRefresh)}
          aria-label="换一张拼图"
          type="button"
        >
          <RotateCw />
        </button>
      </div>
      <div className="slider-track" ref={trackRef}>
        <div className="slider-fill" style={{ width: `${((offset + 4) / SLIDER_WIDTH) * 100}%` }} />
        <span>按住滑块向右拖动，补全拼图</span>
        <div
          className="slider-knob"
          role="slider"
          aria-disabled={busy}
          tabIndex={0}
          aria-label="按住向右拖动，把拼图移到缺口处"
          aria-valuemin={0}
          aria-valuemax={SLIDER_WIDTH - KNOB_WIDTH}
          aria-valuenow={Math.round(offset)}
          style={{ left: `${(Math.max(0, offset - 1) / SLIDER_WIDTH) * 100}%` }}
          onPointerDown={start}
          onPointerMove={move}
          onPointerUp={end}
          onPointerCancel={() => {
            recorder.current.cancel();
            pointer.current = null;
            setDragging(false);
            setOffset(0);
          }}
        >
          {busy ? <Spinner /> : <ArrowRight />}
        </div>
      </div>
    </div>
  );
}
