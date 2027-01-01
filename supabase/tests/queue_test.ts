import { assertEquals, assertStringIncludes } from "@std/assert";
import { allDay, item, timed, withServer, WORK } from "./support.ts";

const titles = (result: any) => result.items.map((entry: any) => entry.title);

Deno.test("추가하면 바로 보이고, 앱이 받을 때까지 대기 중으로 남는다", () =>
  withServer(async ({ push, call, sync }) => {
    await push([]);
    const created = await call("create_item", {
      title: " 치과 ",
      kind: "event",
      date: "2026-10-23",
      start_time: "23:30",
      category: "업무",
      reminders: ["1_hour_before"],
    });
    assertEquals(created.item.title, "치과");
    assertEquals([created.item.end_date, created.item.end_time], ["2026-10-24", "00:30"]);
    assertEquals(created.item.waiting_for_the_app, true);
    assertEquals(created.sync.changes_waiting_for_the_app, 1);

    const { body } = await sync("GET");
    assertEquals(body.commands.length, 1);
    assertEquals(body.commands[0].item_id, created.item.id);
    assertEquals(body.commands[0].payload.category_id, WORK);

    // 앱이 받기 전에 사본을 올려도 새 일정이 사라지지 않는다.
    assertEquals((await push([])).length, 1);
    assertEquals(titles(await call("search_items", { query: "치과" })), ["치과"]);

    // 앱이 반영하고 올리면 대기가 끝난다. 같은 요청이 두 번 와도 같다.
    const applied = item(1, { id: created.item.id.toUpperCase(), title: "치과", schedule: timed("2026-10-23", "23:30", "00:30", "2026-10-24") });
    const results = [{ seq: body.commands[0].seq, status: "applied" }];
    assertEquals(await push([applied], results), []);
    assertEquals(await push([applied], results), []);
    const after = await call("get_item", { id: created.item.id });
    assertEquals([after.item.waiting_for_the_app, after.sync.changes_waiting_for_the_app], [undefined, 0]);
  }));

Deno.test("앱이 반영하지 않은 변경은 이유와 함께 알린다", () =>
  withServer(async ({ push, call, sync }) => {
    const meeting = item(1, { title: "회의", schedule: allDay("2026-10-20") });
    await push([meeting]);
    await call("update_item", { id: meeting.id, title: "바꾼 제목" });
    const [command] = (await sync("GET")).body.commands;
    await push([meeting], [{ seq: command.seq, status: "conflict" }]);
    const result = await call("get_item", { id: meeting.id });
    assertEquals(result.item.title, "회의");
    assertEquals(result.sync.recent_changes_not_applied[0].status, "conflict");
  }));

Deno.test("앱에서 지운 항목의 대기 변경은 사본에 되살아나지 않는다", () =>
  withServer(async ({ push, call }) => {
    const meeting = item(1, { schedule: allDay("2026-10-20") });
    await push([meeting]);
    await call("update_item", { id: meeting.id, title: "바꿈" });
    assertEquals((await push([])).length, 1);
    assertStringIncludes((await call("get_item", { id: meeting.id })).error, "no item");
  }));
