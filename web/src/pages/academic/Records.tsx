import { useRef, useState } from "react";
import { Bell, BookOpen, CheckCheck, Copy, ExternalLink, LibraryBig } from "lucide-react";
import { api, errorMessage, withQuery } from "../../api";
import { useFeedback } from "../../components/Feedback";
import { EmptyState, Modal, cx } from "../../components/UI";
import type { Me } from "../../types";
import { AcademicPanel, SemesterSelect, useResource } from "./resource";

interface Notice {
  id: number;
  kind: "notice" | "notification";
  read: boolean;
  title: string;
  content: string;
  send_time: string;
  info_url?: string;
}

export function Notices() {
  const resource = useResource<{ notices: Notice[] }>("api/notices");
  const [selected, setSelected] = useState<Notice | null>(null);
  const [read, setRead] = useState<Set<number>>(new Set());
  const pending = useRef(new Set<number>());
  const { toast } = useFeedback();

  const isRead = (item: Notice) => item.read || (item.kind === "notice" && read.has(item.id));
  const open = async (item: Notice) => {
    setSelected(item);
    if (item.kind !== "notice" || isRead(item) || pending.current.has(item.id)) return;
    pending.current.add(item.id);
    try {
      await api.post(`api/notices/${item.id}/read`);
      setRead((previous) => new Set(previous).add(item.id));
    } catch (error) {
      toast(`标记已读失败，${errorMessage(error)}`, "error");
    } finally {
      pending.current.delete(item.id);
    }
  };

  return (
    <AcademicPanel title="教务通知" description="查看学校公告和待办消息" resource={resource}>
      {({ notices }) => (
        <>
          <div className="academic-toolbar">
            <span role="status">未读 {notices.filter((item) => !isRead(item)).length} 条</span>
            <span>新公告可通过邮件提醒</span>
          </div>
          {notices.length ? (
            <div className="notice-list">
              {notices.map((item) => (
                <button
                  key={`${item.kind}-${item.id}`}
                  className={cx("notice-item", !isRead(item) && "unread")}
                  aria-label={`${isRead(item) ? "已读" : "未读"} · ${item.title}`}
                  onClick={() => open(item)}
                >
                  {isRead(item) ? <CheckCheck /> : <span className="notice-dot" />}
                  <span>
                    <strong>{item.title}</strong>
                    <span className="notice-preview">{item.content}</span>
                    <small>{item.send_time || "教务通知"}</small>
                  </span>
                </button>
              ))}
            </div>
          ) : (
            <EmptyState icon={<Bell />} title="暂无教务通知" text="学校发布新公告后可刷新查看。" />
          )}
          {selected && (
            <Modal title={selected.title} onClose={() => setSelected(null)} className="academic-modal">
              <h2>{selected.title}</h2>
              <p className="modal-subtitle">{selected.send_time}</p>
              <div className="notice-content">{selected.content}</div>
              {typeof selected.info_url === "string" && selected.info_url.startsWith("/") && (
                <a
                  className="button primary"
                  href={`https://jwxt.nufe.edu.cn${selected.info_url}`}
                  target="_blank"
                  rel="noreferrer"
                >
                  前往教务办理
                  <ExternalLink />
                </a>
              )}
            </Modal>
          )}
        </>
      )}
    </AcademicPanel>
  );
}

const RECORD_LABELS: Record<string, string> = {
  semester: "学期",
  subject: "科目",
  exam_time: "考试时间",
  place: "考试地点",
  admission_no: "准考证号",
  score: "成绩",
  passed: "是否通过",
  certificate_no: "证书编号",
  fee: "考试费用",
  fee_type: "费用类型",
  amount: "金额",
};
type ExamRecord = Record<string, string>;
type OtherExamData = { signups: ExamRecord[]; arrangements: ExamRecord[]; scores: ExamRecord[] };

function RecordSection({ title, rows }: { title: string; rows: ExamRecord[] }) {
  return (
    <section className="record-section">
      <h3>
        {title}
        <span>{rows.length}</span>
      </h3>
      {rows.length ? (
        <div className="academic-card-list">
          {rows.map((row, i) => (
            <article className="record-card" key={i}>
              {Object.entries(row)
                .filter(([, value]) => value !== "")
                .map(([key, value]) => (
                  <div key={key}>
                    <span>{RECORD_LABELS[key] || key}</span>
                    <strong>{value}</strong>
                  </div>
                ))}
            </article>
          ))}
        </div>
      ) : (
        <p className="muted-text">暂无数据</p>
      )}
    </section>
  );
}

export function OtherExams() {
  const resource = useResource<OtherExamData>("api/other-exams");
  return (
    <AcademicPanel title="等级考试" description="查看 CET 等考试报名、准考证、考场与成绩" resource={resource}>
      {(data) => (
        <>
          <RecordSection title="报名事项" rows={data.signups} />
          <RecordSection title="考试安排" rows={data.arrangements} />
          <RecordSection title="历史成绩" rows={data.scores} />
        </>
      )}
    </AcademicPanel>
  );
}

interface Book {
  name: string;
  author: string;
  isbn: string;
  publisher: string;
  edition: string;
  published: string;
  type: string;
  count: number | null;
  received_count: number | null;
}

function BookCard({ book }: { book: Book }) {
  const { toast } = useFeedback();
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(book.isbn);
      toast("ISBN 已复制", "success");
    } catch {
      toast("复制失败，请手动选择", "error");
    }
  };
  return (
    <article className="book-card">
      <BookOpen />
      <h3>{book.name}</h3>
      <p>{book.author}</p>
      <dl>
        <div>
          <dt>ISBN</dt>
          <dd>{book.isbn || "—"}</dd>
        </div>
        <div>
          <dt>出版社</dt>
          <dd>{book.publisher || "—"}</dd>
        </div>
        <div>
          <dt>版次</dt>
          <dd>{[book.edition, book.published].filter(Boolean).join(" · ") || "—"}</dd>
        </div>
        <div>
          <dt>类型</dt>
          <dd>{book.type || "—"}</dd>
        </div>
        <div>
          <dt>数量</dt>
          <dd>
            选 {book.count ?? "—"} · 领 {book.received_count ?? "—"}
          </dd>
        </div>
      </dl>
      {book.isbn && (
        <button className="button secondary" onClick={copy}>
          <Copy />
          复制 ISBN
        </button>
      )}
    </article>
  );
}

export function Textbooks({ me }: { me: Me }) {
  const [semester, setSemester] = useState(me.current_semester_id);
  const resource = useResource<{ textbooks: Book[] }>(withQuery("api/textbooks", { semester_id: semester }));
  return (
    <AcademicPanel
      title="我的教材"
      description="查看教材版本、ISBN 和领书状态"
      resource={resource}
      toolbar={
        <div className="academic-toolbar">
          <SemesterSelect me={me} value={semester} onChange={setSemester} />
          {resource.data && <span>{resource.data.textbooks.length} 本</span>}
        </div>
      }
    >
      {({ textbooks }) =>
        textbooks.length ? (
          <div className="book-grid">
            {textbooks.map((book, i) => (
              <BookCard book={book} key={`${book.isbn}-${i}`} />
            ))}
          </div>
        ) : (
          <EmptyState icon={<LibraryBig />} title="本学期暂无教材记录" text="可切换其他学期查看。" />
        )
      }
    </AcademicPanel>
  );
}

export function Profile({ me }: { me: Me }) {
  const resource = useResource<{ fields: Record<string, string>; has_avatar: boolean }>("api/student-info");
  return (
    <AcademicPanel title="学籍卡片" description="核对当前学校账号信息" resource={resource}>
      {({ fields, has_avatar }) => (
        <article className="academic-profile">
          {has_avatar && (
            <img
              src="api/student/avatar"
              alt="学校学籍头像"
              onError={(event) => {
                event.currentTarget.hidden = true;
              }}
            />
          )}
          <div>
            <h3>{fields["姓名"] || me.name}</h3>
            <p>{fields["学号"] || me.student_id}</p>
            <dl>
              {Object.entries(fields)
                .filter(([key]) => key !== "姓名" && key !== "学号")
                .map(([key, value]) => (
                  <div key={key}>
                    <dt>{key}</dt>
                    <dd>{value || "—"}</dd>
                  </div>
                ))}
            </dl>
          </div>
        </article>
      )}
    </AcademicPanel>
  );
}
