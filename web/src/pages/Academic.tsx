import { useRef, useState } from "react";
import {
  Award,
  Bell,
  BookOpenCheck,
  CalendarCheck,
  DoorOpen,
  GraduationCap,
  LibraryBig,
  Search,
  UserRound,
  UsersRound,
} from "lucide-react";
import { PageHeading } from "../components/UI";
import type { Me } from "../types";
import { Classes } from "./academic/Classes";
import { Exams } from "./academic/Exams";
import { Grades } from "./academic/Grades";
import { Lessons } from "./academic/Lessons";
import { Program } from "./academic/Program";
import { Notices, OtherExams, Profile, Textbooks } from "./academic/Records";
import { Rooms } from "./academic/Rooms";

const sections = [
  { label: "考试安排", short: "考试", icon: CalendarCheck, panel: Exams },
  { label: "成绩中心", short: "成绩", icon: GraduationCap, panel: Grades },
  { label: "教务通知", short: "通知", icon: Bell, panel: Notices },
  { label: "找自习教室", short: "教室", icon: DoorOpen, panel: Rooms },
  { label: "全校开课", short: "开课", icon: Search, panel: Lessons },
  { label: "毕业进度", short: "毕业", icon: Award, panel: Program },
  { label: "等级考试", short: "考级", icon: BookOpenCheck, panel: OtherExams },
  { label: "我的教材", short: "教材", icon: LibraryBig, panel: Textbooks },
  { label: "全校班级课表", short: "班级", icon: UsersRound, panel: Classes },
  { label: "学籍卡片", short: "学籍", icon: UserRound, panel: Profile },
];

export function Academic({ me }: { me: Me }) {
  const [current, setCurrent] = useState(sections[0]);
  const layout = useRef<HTMLDivElement>(null);
  const Panel = current.panel;
  return (
    <div className="academic-page">
      <PageHeading eyebrow="NUFE · ACADEMIC HUB" title="学习助手" />
      <div className="academic-layout" ref={layout}>
        <nav className="academic-nav" aria-label="学习助手功能">
          {sections.map((section) => (
            <button
              key={section.label}
              aria-current={current === section ? "page" : undefined}
              aria-label={section.label}
              onClick={() => {
                setCurrent(section);
                // The desktop navigation stays visible while a long result list scrolls.
                if (layout.current && layout.current.getBoundingClientRect().top < 0) {
                  layout.current.scrollIntoView({ block: "start" });
                }
              }}
            >
              <section.icon aria-hidden="true" />
              <span>{section.label}</span>
              <span>{section.short}</span>
            </button>
          ))}
        </nav>
        <Panel me={me} />
      </div>
    </div>
  );
}
