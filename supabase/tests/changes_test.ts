import { assertEquals, assertStringIncludes } from "@std/assert";
import { allDay, item, timed, withServer } from "./support.ts";

const titles = (result: any) => result.items.map((entry: any) => entry.title);

Deno.test("날짜만 바꾸면 시각과 길이가 남고, 나중에로 보냈다 돌려도 남는다", () =>
  withServer(async ({ push, call }) => {
    const meeting = item(1, { title: "회의", schedule: timed("2026-10-21", "14:00", "15:30") });
    const trip = item(2, { title: "출장", schedule: allDay("2026-10-21", "2026-10-23") });
    await push([meeting, trip, item(3, { title: "먼저 있던 것", inbox_order: -5 })]);

    const moved = (await call("reschedule_item", { id: meeting.id, date: "2026-10-22" })).item;
    assertEquals([moved.date, moved.start_time, moved.end_time], ["2026-10-22", "14:00", "15:30"]);
    const later = (await call("reschedule_item", { id: meeting.id, start_time: "16:00" })).item;
    assertEquals([later.date, later.start_time, later.end_time], ["2026-10-22", "16:00", "17:30"]);
    assertEquals((await call("reschedule_item", { id: trip.id, date: "2026-11-01" })).item.end_date, "2026-11-03");

    assertEquals((await call("reschedule_item", { id: meeting.id, to_inbox: true })).item.date, null);
    assertEquals(titles(await call("list_inbox")), ["회의", "먼저 있던 것"]);
    const back = (await call("reschedule_item", { id: meeting.id, date: "2026-10-30" })).item;
    assertEquals([back.start_time, back.end_time], ["16:00", "17:30"]);
    assertEquals((await call("reschedule_item", { id: meeting.id, all_day: true })).item.all_day, true);
  }));

Deno.test("완료와 취소선은 함께 두지 않고, 일정은 완료할 수 없다", () =>
  withServer(async ({ push, call }) => {
    const task = item(1, { is_task: true, schedule: allDay("2026-10-20") });
    const event = item(2, { schedule: allDay("2026-10-20") });
    await push([task, event]);
    for (const status of ["completed", "cancelled", "completed", "open"]) {
      assertEquals((await call("set_item_status", { id: task.id, status })).item.status, status);
    }
    assertStringIncludes((await call("set_item_status", { id: event.id, status: "completed" })).error, "only tasks");
    assertEquals((await call("set_item_status", { id: event.id, status: "cancelled" })).item.status, "cancelled");
    // 할일이 아니게 되면 완료 표시가 지워진다.
    await call("set_item_status", { id: task.id, status: "completed" });
    assertEquals((await call("update_item", { id: task.id, kind: "event" })).item.status, "open");
  }));

Deno.test("잘못된 요청은 이유를 알리고 대기열에 남기지 않는다", () =>
  withServer(async ({ push, call, sync }) => {
    const id = item(1, {}).id;
    await push([item(1, { schedule: allDay("2026-10-20") })]);
    const wrong: [string, Record<string, unknown>, string][] = [
      ["create_item", { title: " ", kind: "task" }, "title"],
      ["create_item", { title: "a", kind: "task", start_time: "10:00" }, "date is required"],
      ["create_item", { title: "a", kind: "task", date: "2026-10-20", end_date: "2026-10-19" }, "before"],
      ["create_item", { title: "a", kind: "task", date: "2026-10-20", start_time: "10:00", end_time: "09:00" }, "before the start"],
      ["create_item", { title: "a", kind: "task", date: "2026-10-20", reminders: ["at_start"] }, "all-day"],
      ["create_item", { title: "a", kind: "task", category: "없는 것" }, "업무"],
      ["update_item", { id }, "nothing to change"],
      ["update_item", { id: item(9, {}).id, title: "a" }, "no item"],
      ["reschedule_item", { id, to_inbox: true, date: "2026-10-21" }, "cannot be combined"],
    ];
    for (const [name, args, message] of wrong) assertStringIncludes((await call(name, args)).error, message, name);
    assertEquals((await sync("GET")).body.commands, []);
  }));
