import { useState } from "react";
import { DoorOpen, Search } from "lucide-react";
import { withQuery } from "../../api";
import { cx, EmptyState, Modal } from "../../components/UI";
import { useApiResource } from "../../lib/useApiResource";
import type { Me } from "../../types";
import { ResourceView, SemesterSelect } from "./resource";
import { WeeklyTimetable, type ScheduleData } from "./WeeklyTimetable";

export interface RoomInfo {
  id: number;
  name: string;
  building: string;
  campus: string;
  seats: number | null;
}
type RoomPage = { rooms: RoomInfo[]; has_more: boolean };
type RoomQuery = { q: string; page: number };
const mobileFallback = "可在今日校园的「（新）本科生教务」中查看已开放的服务。";

function roomDetails(room: RoomInfo) {
  return [room.campus, room.building, room.seats != null && `${room.seats} 座`].filter(Boolean).join(" · ");
}

function validSchedule(data: ScheduleData) {
  return Array.isArray(data.activities) && data.activities.every((item) => Array.isArray(item?.weekIndexes));
}

function validRooms(data: RoomPage) {
  return (
    Array.isArray(data.rooms) && data.rooms.every((room) => Number.isSafeInteger(room?.id) && room.id > 0)
  );
}

function RoomMatches({ rooms, semester }: { rooms: RoomInfo[]; semester: number }) {
  const [selectedId, setSelectedId] = useState<number | null>(null);
  const selected = rooms.find((room) => room.id === selectedId);
  const schedule = useApiResource<ScheduleData>(
    selected ? withQuery(`api/rooms/${selected.id}/timetable`, { semester_id: semester }) : null,
    { validate: validSchedule },
  );
  if (!rooms.length)
    return <EmptyState icon={<DoorOpen />} title="没有匹配的教室" text="请换个关键词再试。" />;
  return (
    <div className="class-browser">
      <div className="class-list">
        {rooms.map((room) => (
          <div key={room.id} className={cx("class-list-item", selectedId === room.id && "active")}>
            <button onClick={() => setSelectedId(room.id)} aria-pressed={selectedId === room.id}>
              <strong>{room.name}</strong>
              <span>{roomDetails(room)}</span>
            </button>
          </div>
        ))}
      </div>
      <div className="class-schedule">
        {selected ? (
          <>
            <header className="class-schedule-head">
              <div>
                <h3>{selected.name}</h3>
                <p>{roomDetails(selected)}</p>
              </div>
            </header>
            <WeeklyTimetable resource={schedule} mobileFallback={mobileFallback} />
          </>
        ) : (
          <EmptyState icon={<DoorOpen />} title="选择一间教室" text="选择教室后可查看一周的排课安排。" />
        )}
      </div>
    </div>
  );
}

export function RoomTimetable({ me, onClose }: { me: Me; onClose: () => void }) {
  const [semester, setSemester] = useState(me.current_semester_id);
  const [input, setInput] = useState("");
  const [query, setQuery] = useState<RoomQuery | null>(null);
  const resource = useApiResource<RoomPage>(
    query ? withQuery("api/rooms/search", { ...query, semester_id: semester }) : null,
    { validate: validRooms },
  );
  return (
    <Modal title="教室课表" onClose={onClose} className="academic-modal room-timetable" wide>
      <h2>教室课表</h2>
      <div className="academic-toolbar">
        <SemesterSelect
          me={me}
          value={semester}
          onChange={(value) => {
            setSemester(value);
            setQuery(null);
          }}
        />
        <form
          className="search-form"
          role="search"
          onSubmit={(event) => {
            event.preventDefault();
            if (query?.page === 1) resource.retry();
            else setQuery({ q: input.trim(), page: 1 });
          }}
        >
          <input
            className="input"
            type="search"
            aria-label="教室名称"
            placeholder="教室名称"
            value={input}
            onChange={(event) => {
              setInput(event.target.value);
              setQuery(null);
            }}
            required
          />
          <button className="button primary" disabled={!input.trim() || resource.pending}>
            <Search />
            搜索教室
          </button>
        </form>
      </div>
      {query && (
        <ResourceView resource={resource} mobileFallback={mobileFallback}>
          {({ rooms, has_more }) => (
            <>
              {(query.page > 1 || has_more) && (
                <nav className="academic-toolbar" aria-label="教室搜索结果分页">
                  <button
                    className="button small secondary"
                    disabled={query.page <= 1 || resource.pending}
                    onClick={() => setQuery({ ...query, page: query.page - 1 })}
                  >
                    上一页
                  </button>
                  <span role="status">第 {query.page} 页</span>
                  <button
                    className="button small secondary"
                    disabled={!has_more || resource.pending}
                    onClick={() => setQuery({ ...query, page: query.page + 1 })}
                  >
                    下一页
                  </button>
                </nav>
              )}
              <RoomMatches key={query.page} rooms={rooms} semester={semester} />
            </>
          )}
        </ResourceView>
      )}
    </Modal>
  );
}
