export type UiStyle = "modern" | "sketch";
export type ThemeMode = "auto" | "light" | "dark";
export type ViewMode = "week" | "day";
export type Page = "schedule" | "academic" | "selection" | "connections" | "settings";

export interface Activity {
  courseName: string;
  lessonId?: number | null;
  lessonCode?: string;
  stdCount?: number;
  teachers?: string[];
  weekday: number;
  startUnit: number;
  endUnit: number;
  weeksStr?: string;
  weekIndexes: number[];
  room?: string;
  building?: string;
  campus?: string;
  startTime?: string;
  endTime?: string;
  credits?: number | string;
  remark?: string;
}

export interface LessonItem {
  activity: Activity;
  courseName: string;
  day: number;
  weekday: number;
  startUnit: number;
  endUnit: number;
  start: number;
  end: number;
  color: string;
  lane?: number;
  lanes?: number;
}

export interface Timetable {
  semester_id: number;
  semester_name: string;
  week1_monday?: string;
  fetched_at?: number;
  activities: Activity[];
}

export interface MailSettings {
  available?: boolean;
  email?: string | null;
  pending_email?: string | null;
  notify_status?: boolean;
  notify_changes?: boolean;
}

export interface VpnSettings {
  enabled: boolean;
  logged_in: boolean;
  mode?: "server" | "local";
  student_id?: string;
  updated_at?: number | null;
}

export interface LocalVpnDevice {
  id: string;
  platform: string;
  status: "pending" | "active" | "paused" | "revoked";
  active: boolean;
  online: boolean;
  port: number;
  last_seen?: number | null;
  device_error?: string | null;
  subscription_url?: string | null;
  target?: "mihomo" | "clash" | "sing-box";
  enabled: boolean;
  updated_at?: number | null;
  last_refresh_at?: number | null;
  last_error?: string | null;
}

export interface ProxySubscriptionSettings {
  devices: LocalVpnDevice[];
  platforms: string[];
  targets: Array<"mihomo" | "clash" | "sing-box">;
}

export interface Me {
  name: string;
  student_id: string;
  csrf: string;
  current_semester_id: number;
  semesters: { id: number; name: string }[];
  status: string;
  last_error?: string;
  last_success_at?: number;
  next_refresh_at?: number;
  refresh_pending?: boolean;
  refresh_target_minutes?: number;
  refresh_reason?: string;
  cred_mode?: string;
  sso_short?: boolean;
  keepalive?: {
    every_minutes?: number;
    paused?: boolean;
    last_at?: number;
    sso_ok?: boolean;
    sso_lost_at?: number;
  };
  ics_url?: string | null;
  widget_url?: string | null;
  mobile_url?: string | null;
  widget_fetch?: boolean;
  mail?: MailSettings;
  webvpn?: VpnSettings;
}

export interface LoginResult {
  ok: boolean;
  csrf?: string;
  need?: "qr" | "captcha" | "slider" | "mfa";
  flow_id?: string;
  error?: string;
  qr_image?: string;
  qr_status?: "waiting" | "scanned" | "confirmed" | "expired";
  captcha_image?: string;
  slider?: SliderChallenge;
  method?: "sms" | "otp";
  phone?: string;
  can_trust?: boolean;
  message?: string;
  retry_after?: number;
}

export interface SliderChallenge {
  background: string;
  piece: string;
  width: number;
  height: number;
}

export interface SelectionTab {
  id: string;
  label: string;
}

export interface SelectionLesson {
  id: number;
  name: string;
  code?: string;
  course_name?: string;
  teachers?: string[];
  time?: string;
  campus?: string;
  selected?: boolean;
  selected_count?: number | null;
  limit_count?: number | null;
  schedule_group_id?: number | null;
  course_pack?: number | null;
}

export interface SelectionTurn {
  id: number;
  student_id: number;
  name: string;
  start_at: number;
  end_at: number;
  start_text?: string;
  limit_count?: number;
  rules?: string[];
}

export interface SelectionPlan {
  id: number;
  turn_id: number;
  turn_name?: string;
  status: string;
  mode: "single" | "race" | "multiple";
  lessons?: SelectionLesson[];
  lesson_ids?: number[];
  selected_lesson_id?: number;
  selected_lesson_ids?: number[];
  pending_lesson_id?: number | null;
  pending_lesson_ids?: number[];
  monitor_first?: boolean;
  monitor_started?: boolean;
  auto_drop?: boolean;
  attempts?: number;
  start_at: number;
  end_at: number;
  next_attempt_at?: number;
  limit_count?: number;
  target_count?: number;
  result_text?: string;
  last_error?: string;
  events?: {
    stage: string;
    status: string;
    time: number;
    lesson_id?: number | null;
    message?: string;
    request_id?: string;
  }[];
}
