import { useEffect, useRef, useState, type FormEvent } from "react";
import { CalendarDays, DoorOpen, Search } from "lucide-react";
import { api, errorMessage } from "../../api";
import { EmptyState, Spinner } from "../../components/UI";
import { WEEKDAY_LONG } from "../../lib/time.js";
import type { Me } from "../../types";
import { RoomTimetable, type RoomInfo } from "./RoomTimetable";
import { schoolDate } from "./helpers.js";
import { AcademicPanel, useResource } from "./resource";

type Option = { id: number | string; name: string; time?: string };
interface Options {
  campuses: Option[];
  room_types: Option[];
  units: { value: number | string; name: string; time: string }[];
}
interface Room extends RoomInfo {
  floor: string | number | null;
  type: string;
  remark: string;
}

const modes = [
  ["date", "按日期节次"],
  ["week", "按周次星期"],
  ["time", "按具体钟点"],
] as const;
const weeks = Array.from({ length: 20 }, (_, i) => ({ id: i + 1, name: String(i + 1) }));
const weekdays = WEEKDAY_LONG.map((name, i) => ({ id: i + 1, name }));

function Choices({
  label,
  name,
  items,
  defaults,
}: {
  label: string;
  name: string;
  items: Option[];
  defaults: number[];
}) {
  return (
    <fieldset className="choice-group" data-group={name}>
      <legend>{label}（可多选）</legend>
      <div>
        {items.map((item) => (
          <label key={item.id}>
            <input
              type="checkbox"
              name={name}
              value={item.id}
              defaultChecked={defaults.includes(Number(item.id))}
            />
            <span>
              {item.name}
              {item.time && <small>{item.time}</small>}
            </span>
          </label>
        ))}
      </div>
    </fieldset>
  );
}

function RoomResults({ rooms }: { rooms: Room[] }) {
  if (!rooms.length)
    return (
      <EmptyState icon={<DoorOpen />} title="没有符合条件的空闲教室" text="尝试其他时间或更少的座位数。" />
    );
  return (
    <>
      <h3 className="result-count" role="status">
        找到 {rooms.length} 间空闲教室
      </h3>
      <div className="room-results">
        {rooms.map((room) => (
          <article key={room.id}>
            <div>
              <strong>{room.name}</strong>
              <p>
                {[room.campus, room.building, room.floor != null && `${room.floor} 层`]
                  .filter(Boolean)
                  .join(" · ")}
              </p>
            </div>
            <span>{room.type || "教室"}</span>
            <strong>{room.seats ?? "—"} 座</strong>
            {room.remark && <small>{room.remark}</small>}
          </article>
        ))}
      </div>
    </>
  );
}

function RoomSearch({ options }: { options: Options }) {
  const [mode, setMode] = useState<(typeof modes)[number][0]>("date");
  const [rooms, setRooms] = useState<Room[] | null>(null);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(false);
  const active = useRef<AbortController | null>(null);
  useEffect(() => () => active.current?.abort(), []);

  function resetResults() {
    active.current?.abort();
    setLoading(false);
    setError("");
    setRooms(null);
  }

  async function search(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const fields = new FormData(event.currentTarget);
    const units = fields.getAll("units").map(Number);
    const weeks = fields.getAll("weeks").map(Number);
    const weekdays = fields.getAll("weekdays").map(Number);
    const start = fields.get("start_time");
    const end = fields.get("end_time");
    resetResults();
    if (mode === "time" && String(end) <= String(start)) return setError("结束时间应晚于开始时间");
    if (mode !== "time" && !units.length) return setError("请至少选择一个节次");
    if (mode === "week" && (!weeks.length || !weekdays.length))
      return setError("请至少选择一个周次和一个星期");

    const controller = new AbortController();
    active.current = controller;
    const { signal } = controller;
    setLoading(true);
    try {
      const data = await api.post<{ rooms: Room[] }>(
        "api/rooms/free",
        {
          date: fields.get("date"),
          units,
          weeks,
          weekdays,
          start_time: start,
          end_time: end,
          campus_id: Number(fields.get("campus_id")),
          min_seats: Number(fields.get("min_seats")),
          room_type: Number(fields.get("room_type")) || null,
        },
        { signal },
      );
      if (!signal.aborted) setRooms(data.rooms);
    } catch (error) {
      if (!signal.aborted) setError(errorMessage(error));
    } finally {
      if (!signal.aborted) setLoading(false);
    }
  }

  const campus = options.campuses.find((x) => Number(x.id) === 2) ?? options.campuses[0];
  const units = options.units.map((x) => ({
    id: x.value,
    name: x.name,
    time: x.time,
  }));
  return (
    <>
      <form className="room-search" onChange={resetResults} onSubmit={search}>
        <div className="segmented" role="group" aria-label="查询方式">
          {modes.map(([value, label]) => (
            <button
              type="button"
              key={value}
              className={mode === value ? "active" : ""}
              aria-pressed={mode === value}
              onClick={() => {
                if (mode !== value) resetResults();
                setMode(value);
              }}
            >
              {label}
            </button>
          ))}
        </div>
        <div className="form-grid">
          <label className="field">
            <span>校区</span>
            <select className="select" name="campus_id" defaultValue={campus.id} required>
              {options.campuses.map((x) => (
                <option key={x.id} value={x.id}>
                  {x.name}
                </option>
              ))}
            </select>
          </label>
          <label className="field" hidden={mode === "week"}>
            <span>日期</span>
            <input type="date" name="date" defaultValue={schoolDate()} disabled={mode === "week"} required />
          </label>
          <label className="field">
            <span>最少座位</span>
            <input type="number" name="min_seats" min={0} max={10000} placeholder="不限" />
          </label>
          <label className="field">
            <span>教室类型</span>
            <select className="select" name="room_type">
              <option value="">全部类型</option>
              {options.room_types.map((x) => (
                <option key={x.id} value={x.id}>
                  {x.name}
                </option>
              ))}
            </select>
          </label>
        </div>
        <fieldset hidden={mode === "time"} disabled={mode === "time"}>
          <Choices label="节次" name="units" items={units} defaults={[1, 2]} />
        </fieldset>
        <fieldset hidden={mode !== "week"} disabled={mode !== "week"}>
          <Choices label="周次" name="weeks" items={weeks} defaults={[1]} />
          <Choices label="星期" name="weekdays" items={weekdays} defaults={[1]} />
        </fieldset>
        <fieldset className="form-grid" hidden={mode !== "time"} disabled={mode !== "time"}>
          <label className="field">
            <span>开始时间</span>
            <input type="time" name="start_time" defaultValue="08:00" required />
          </label>
          <label className="field">
            <span>结束时间</span>
            <input type="time" name="end_time" defaultValue="10:00" required />
          </label>
        </fieldset>
        {error && (
          <p className="form-error" role="alert">
            {error}
          </p>
        )}
        <button className="button primary" disabled={loading}>
          {loading ? <Spinner /> : <Search />}查询空闲教室
        </button>
      </form>
      {rooms && <RoomResults rooms={rooms} />}
    </>
  );
}

export function Rooms({ me }: { me: Me }) {
  const resource = useResource<Options>("api/rooms/options");
  const [showTimetable, setShowTimetable] = useState(false);
  return (
    <>
      <AcademicPanel
        title="找自习教室"
        description="仅查询排课情况，不会预约教室。"
        resource={resource}
        actions={
          <button className="button secondary" onClick={() => setShowTimetable(true)}>
            <CalendarDays />
            教室课表
          </button>
        }
      >
        {(data) => <RoomSearch options={data} />}
      </AcademicPanel>
      {showTimetable && <RoomTimetable me={me} onClose={() => setShowTimetable(false)} />}
    </>
  );
}
