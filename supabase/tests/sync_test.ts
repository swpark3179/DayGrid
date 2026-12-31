import { assert, assertEquals, assertStringIncludes } from "@std/assert";
import { allDay, item, withServer } from "./support.ts";

const titles = (result: any) => result.items.map((entry: any) => entry.title);

Deno.test("잘못된 사본은 400이고 있던 사본을 지우지 않는다", () =>
  withServer(async ({ push, call, sync }) => {
    await push([item(1, { title: "그대로", schedule: allDay("2026-10-20") })]);
    const bad = await sync("POST", { time_zone: "Asia/Seoul", items: [{ id: "x", title: "비밀" }], categories: [], results: [] });
    assertEquals(bad.status, 400);
    assert(!JSON.stringify(bad.body).includes("비밀"));
    assertEquals((await sync("POST", { time_zone: "Mars/Base", items: [], categories: [], results: [] })).status, 400);
    assertEquals(titles(await call("list_items")), ["그대로"]);
  }));

Deno.test("지우기는 사본과 대기 변경을 모두 없앤다", () =>
  withServer(async ({ push, call, sync }) => {
    await push([item(1, { schedule: allDay("2026-10-20") })]);
    await call("create_item", { title: "새 할일", kind: "task" });
    assertEquals((await sync("DELETE")).status, 200);
    assertEquals((await sync("GET")).body.commands, []);
    const result = await call("list_inbox");
    assertEquals([result.items, result.sync.last_synced_at], [[], null]);
  }));

Deno.test("다른 역할은 표를 읽지 못한다", () =>
  withServer(async ({ db }) => {
    for (const role of ["anon", "authenticated"]) {
      await db.exec(`set role ${role}`);
      let message = "";
      try {
        await db.query("select * from daygrid.items");
      } catch (error) {
        message = String(error);
      }
      await db.exec("reset role");
      assertStringIncludes(message, "permission denied");
    }
  }));
