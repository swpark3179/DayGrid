import { z } from "zod";

// 앱과 주고받는 값의 모양과 날짜 계산. DB와 MCP를 모르는 순수 함수만 둔다.
// 날짜는 yyyy-MM-dd, 시각은 HH:mm(앱의 시간대). 실제 시각(Date)으로 바꾸는 일은 앱만 한다.

export const TIMED_REMINDERS = ["at_start", "10_min_before", "1_hour_before", "1_day_before"] as const;
export const ALL_DAY_REMINDERS = ["same_day_9am", "previous_day_9am"] as const;
export const REMINDERS = [...TIMED_REMINDERS, ...ALL_DAY_REMINDERS] as const;

export const MAX_TITLE = 500;
export const MAX_BODY = 50_000;

export const daySchema = z.string().refine((text) => parseDay(text) !== null, "must be a real date, yyyy-MM-dd");
export const timeSchema = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/, "must be HH:mm (24-hour)");
const uuid = z.string().regex(/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i, "must be a UUID")
  .transform((id) => id.toLowerCase());
export const idSchema = uuid;

/** 일정의 날짜. 시각이 없으면 종일이다(end_day 포함). 시간 일정의 끝은 end_day의 end_time이다. */
export const scheduleSchema = z.object({
  start_day: daySchema,
  end_day: daySchema,
  start_time: timeSchema.nullable(),
  end_time: timeSchema.nullable(),
});
export type Schedule = z.infer<typeof scheduleSchema>;

/** 날짜를 뺀 모양(Core ScheduleHint). "나중에" 항목에 다시 날짜를 정할 때 기본값이 된다. */
export const hintSchema = z.object({
  day_count: z.number().int().min(1),
  start_time: timeSchema.nullable(),
  duration_minutes: z.number().int().min(0),
});
export type Hint = z.infer<typeof hintSchema>;

export const itemSchema = z.object({
  id: uuid,
  title: z.string(),
  body: z.string().nullable(),
  is_task: z.boolean(),
  category_id: uuid.nullable(),
  /** 없으면 "나중에" */
  schedule: scheduleSchema.nullable(),
  hint: hintSchema.nullable(),
  completed_at: z.string().nullable(),
  cancelled_at: z.string().nullable(),
  reminders: z.array(z.enum(REMINDERS)),
  inbox_order: z.number(),
});
export type MirrorItem = z.infer<typeof itemSchema>;

export const categorySchema = z.object({
  id: uuid,
  name: z.string(),
  color_hex: z.string(),
  sort_order: z.number().int(),
});
export type MirrorCategory = z.infer<typeof categorySchema>;

export type CreatePayload = Pick<MirrorItem, "title" | "body" | "is_task" | "category_id" | "schedule" | "reminders">;
export type UpdatePayload = Partial<Pick<MirrorItem, "title" | "body" | "is_task" | "category_id" | "reminders">>;
export type Status = "open" | "completed" | "cancelled";

export type Change =
  | { kind: "create"; payload: CreatePayload }
  | { kind: "update"; payload: UpdatePayload }
  | { kind: "reschedule"; payload: { schedule: Schedule | null } }
  | { kind: "set_status"; payload: { status: Status } };

export type Command = Change & { seq: number; item_id: string; title: string; created_at: string };

// MARK: - 변경 → 사본

/**
 * 변경 하나를 사본에 반영한다. 앱의 규칙(Item.swift)과 결과가 같아야 한다.
 * 사본에 없는 항목(앱에서 지웠거나 올리는 범위 밖)이면 null이다.
 */
export function apply(command: Command, item: MirrorItem | null, topInboxOrder: number): MirrorItem | null {
  if (command.kind === "create") {
    return item ?? {
      id: command.item_id,
      ...command.payload,
      hint: null,
      completed_at: null,
      cancelled_at: null,
      inbox_order: command.payload.schedule ? 0 : topInboxOrder,
    };
  }
  if (!item) return null;
  switch (command.kind) {
    case "update": {
      const next = { ...item, ...command.payload };
      // 할일이 아니게 되면 완료 표시도 지운다(ItemDraft.apply).
      return next.is_task ? next : { ...next, completed_at: null };
    }
    case "reschedule": {
      const { schedule } = command.payload;
      // 모양(hint)은 "나중에" 항목에만 둔다. 날짜가 있으면 지금 일정에서 구한다(hintOf).
      if (schedule) return { ...item, schedule, hint: null };
      if (!item.schedule) return item;
      return { ...item, schedule: null, hint: hintOf(item.schedule), inbox_order: topInboxOrder };
    }
    case "set_status": {
      const { status } = command.payload;
      return {
        ...item,
        completed_at: status === "completed" ? item.completed_at ?? command.created_at : null,
        cancelled_at: status === "cancelled" ? item.cancelled_at ?? command.created_at : null,
      };
    }
  }
}

// MARK: - 날짜

/** 날짜 → 1970-01-01부터 지난 날수. 없는 날짜면 null. */
export function parseDay(text: string): number | null {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(text)) return null;
  const ms = Date.parse(`${text}T00:00:00Z`);
  if (Number.isNaN(ms) || new Date(ms).toISOString().slice(0, 10) !== text) return null;
  return ms / 86_400_000;
}

const dayNumber = (text: string) => parseDay(text)!;

export function addDays(day: string, days: number): string {
  return new Date((dayNumber(day) + days) * 86_400_000).toISOString().slice(0, 10);
}

export const daysBetween = (from: string, to: string) => dayNumber(to) - dayNumber(from);

const minuteOf = (time: string) => Number(time.slice(0, 2)) * 60 + Number(time.slice(3));

export function today(timeZone: string, now = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

export function weekday(day: string): string {
  return ["일", "월", "화", "수", "목", "금", "토"][(dayNumber(day) + 4) % 7];
}

/** 달력에 보이는 마지막 날. 자정에 끝나는 시간 일정은 그 전날까지다(Core CalendarEntry.timed). */
export function lastDay(schedule: Schedule): string {
  if (schedule.end_time === "00:00" && schedule.end_day > schedule.start_day) return addDays(schedule.end_day, -1);
  return schedule.end_day;
}

export function hintOf(schedule: Schedule): Hint {
  const days = daysBetween(schedule.start_day, schedule.end_day);
  if (schedule.start_time === null) return { day_count: days + 1, start_time: null, duration_minutes: 60 };
  const duration = days * 1440 + minuteOf(schedule.end_time!) - minuteOf(schedule.start_time);
  return { day_count: 1, start_time: schedule.start_time, duration_minutes: Math.max(0, duration) };
}

export interface ScheduleInput {
  date?: string;
  end_date?: string;
  start_time?: string;
  end_time?: string;
  all_day?: boolean;
}

/**
 * 받은 값으로 날짜를 정한다. 적지 않은 것은 `shape`(지금 모양)를 따른다.
 * 예: 날짜만 바꾸면 시각과 길이가 그대로다. 잘못된 조합이면 문구를 던진다.
 */
export function resolveSchedule(input: ScheduleInput, current: { day: string | null; shape: Hint }): Schedule {
  const startDay = input.date ?? current.day;
  if (!startDay) throw new InputError("date is required");
  if (input.all_day && (input.start_time || input.end_time)) {
    throw new InputError("all_day cannot be combined with start_time or end_time");
  }
  const startTime = input.all_day ? null : input.start_time ?? current.shape.start_time;

  if (startTime === null) {
    if (input.end_time) throw new InputError("end_time needs start_time");
    // 시간 일정을 종일로 바꾸면 하루짜리다.
    const endDay = input.end_date ?? addDays(startDay, current.shape.day_count - 1);
    if (endDay < startDay) throw new InputError("end_date is before date");
    return { start_day: startDay, end_day: endDay, start_time: null, end_time: null };
  }

  if (input.end_time) {
    const endDay = input.end_date ?? startDay;
    if (`${endDay}T${input.end_time}` < `${startDay}T${startTime}`) {
      throw new InputError("the end is before the start (for an event past midnight, give end_date too)");
    }
    return { start_day: startDay, end_day: endDay, start_time: startTime, end_time: input.end_time };
  }
  if (input.end_date) throw new InputError("a timed item with end_date needs end_time");
  const duration = current.shape.start_time === null ? 60 : current.shape.duration_minutes;
  const end = minuteOf(startTime) + duration;
  const two = (n: number) => String(n).padStart(2, "0");
  return {
    start_day: startDay,
    end_day: addDays(startDay, Math.floor(end / 1440)),
    start_time: startTime,
    end_time: `${two(Math.floor((end % 1440) / 60))}:${two(end % 60)}`,
  };
}

/** 종일 일정에는 종일 알림만, 시간 일정에는 시간 알림만 쓸 수 있다. "나중에"는 어느 쪽이든 된다. */
export function checkReminders(reminders: readonly string[], schedule: Schedule | null) {
  if (!schedule) return;
  const allowed: readonly string[] = schedule.start_time === null ? ALL_DAY_REMINDERS : TIMED_REMINDERS;
  const wrong = reminders.filter((reminder) => !allowed.includes(reminder));
  if (wrong.length > 0) {
    const kind = schedule.start_time === null ? "all-day" : "timed";
    throw new InputError(`${wrong.join(", ")} cannot be used on a ${kind} item. Use: ${allowed.join(", ")}`);
  }
}

/** 도구를 부른 쪽(Claude)이 고칠 수 있는 잘못. 문구를 그대로 돌려준다. */
export class InputError extends Error {}

// MARK: - 고르기

const startKey = (item: MirrorItem) => `${item.schedule!.start_day} ${item.schedule!.start_time ?? ""}`;
const byStart = (a: MirrorItem, b: MirrorItem) => startKey(a) < startKey(b) ? -1 : startKey(a) > startKey(b) ? 1 : 0;

const isDone = (item: MirrorItem) => item.completed_at !== null || item.cancelled_at !== null;

export function itemsBetween(items: MirrorItem[], from: string, to: string, includeDone: boolean): MirrorItem[] {
  return items
    .filter((item) => item.schedule && item.schedule.start_day <= to && lastDay(item.schedule) >= from)
    .filter((item) => includeDone || !isDone(item))
    .sort(byStart);
}

/** 시작일이 오늘이거나 지난 미완료 할일. 앱 아이콘 배지(Core TaskBadge)와 같은 기준이다. */
export function pendingTasks(items: MirrorItem[], day: string): MirrorItem[] {
  return items.filter((item) => item.is_task && !isDone(item) && item.schedule && item.schedule.start_day <= day).sort(byStart);
}

export function inbox(items: MirrorItem[], includeDone: boolean): MirrorItem[] {
  return items.filter((item) => !item.schedule && (includeDone || !isDone(item))).sort((a, b) => a.inbox_order - b.inbox_order);
}

export function search(items: MirrorItem[], query: string): MirrorItem[] {
  const words = query.normalize("NFC").toLowerCase().split(/\s+/).filter(Boolean);
  return items.filter((item) => {
    const text = `${item.title}\n${item.body ?? ""}`.normalize("NFC").toLowerCase();
    return words.length > 0 && words.every((word) => text.includes(word));
  });
}
