import { assertEquals } from "@std/assert";
import { makeHandler } from "../functions/daygrid/app.ts";
import { APP_KEY, MCP_KEY } from "./support.ts";

Deno.test("키가 없거나 틀리거나 서로 바뀌면 401이고 DB를 건드리지 않는다", async () => {
  const handler = makeHandler(() => {
    throw new Error("DB를 열면 안 된다");
  }, () => ({ mcp: MCP_KEY, app: APP_KEY }));
  const cases: [string, string | null][] = [
    ["mcp", null],
    ["mcp", "Bearer wrong"],
    ["mcp", `Bearer ${APP_KEY}`],
    ["mcp", MCP_KEY],
    ["sync", null],
    ["sync", `Bearer ${MCP_KEY}`],
  ];
  for (const [path, authorization] of cases) {
    const headers: Record<string, string> = authorization ? { authorization } : {};
    const response = await handler(new Request(`https://example.test/daygrid/${path}`, { method: "POST", headers, body: "{}" }));
    assertEquals(response.status, 401, `${path} ${authorization}`);
    await response.body?.cancel();
  }
});

Deno.test("서버 키가 없거나 짧으면 503이다", async () => {
  for (const key of [undefined, "", "short"]) {
    const handler = makeHandler(() => {
      throw new Error();
    }, () => ({ mcp: key, app: key }));
    const response = await handler(
      new Request("https://example.test/daygrid/mcp", { method: "POST", headers: { authorization: `Bearer ${key}` } }),
    );
    assertEquals(response.status, 503);
    await response.body?.cancel();
  }
});
