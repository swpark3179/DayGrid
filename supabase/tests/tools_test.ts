import { assert, assertEquals, assertStringIncludes } from "@std/assert";
import { allDay, item, timed, withServer } from "./support.ts";

const titles = (result: any) => result.items.map((entry: any) => entry.title);

Deno.test("도구마다 제목과 읽기·바꾸기 힌트가 있고, 지우는 도구는 없다", () =>
  withServer(async ({ client }) => {
    const { tools } = await client.listTools();
    assertEquals(tools.map((tool) => tool.name).sort(), [
      "create_item",
      "get_item",
      "list_categories",
      "list_inbox",
      "list_items",
      "list_overdue_tasks",
      "reschedule_item",
      "search_items",
      "set_item_status",
      "update_item",
    ]);
    for (const tool of tools) {
      assert(tool.title, tool.name);
      assertEquals(tool.annotations?.readOnlyHint, /^(list|get|search)_/.test(tool.name), tool.name);
    }
  }));

Deno.test("오늘은 앱의 시간대로 정하고, 자정에 끝난 일정은 다음 날에 넣지 않는다", () =>
  withServer(async ({ push, call }) => {
    await push([
      item(1, { title: "자정까지", schedule: timed("2026-10-19", "22:00", "00:00", "2026-10-20") }),
      item(2, { title: "자정 넘김", schedule: timed("2026-10-19", "22:00", "00:30", "2026-10-20") }),
      item(3, { title: "기간", schedule: allDay("2026-10-18", "2026-10-20") }),
      item(4, { title: "다음 주", schedule: allDay("2026-10-27") }),
      item(5, { title: "취소", schedule: allDay("2026-10-20"), cancelled_at: "2026-10-01T00:00:00Z" }),
    ]);
    const result = await call("list_items", { to: "2026-10-20" });
    assertEquals([result.today, result.today_weekday], ["2026-10-20", "화"]);
    assertEquals(titles(result), ["기간", "자정 넘김", "취소"]);
    assertEquals(titles(await call("list_items", { to: "2026-10-20", include_done: false })), ["기간", "자정 넘김"]);
    assertStringIncludes((await call("list_items", { from: "2026-02-30" })).error, "real date");
  }));

Deno.test("남은 할일은 앱 배지와 같은 기준이다", () =>
  withServer(async ({ push, call }) => {
    await push([
      item(1, { title: "지난 할일", is_task: true, schedule: allDay("2026-10-18") }),
      item(2, { title: "진행 중인 기간", is_task: true, schedule: allDay("2026-10-20", "2026-10-23") }),
      item(3, { title: "내일", is_task: true, schedule: allDay("2026-10-21") }),
      item(4, { title: "끝냄", is_task: true, schedule: allDay("2026-10-18"), completed_at: "2026-10-18T00:00:00Z" }),
      item(5, { title: "취소", is_task: true, schedule: allDay("2026-10-18"), cancelled_at: "2026-10-18T00:00:00Z" }),
      item(6, { title: "나중에", is_task: true }),
      item(7, { title: "일정", schedule: allDay("2026-10-18") }),
    ]);
    assertEquals(titles(await call("list_overdue_tasks")), ["지난 할일", "진행 중인 기간"]);
  }));
