import { PGlite } from "@electric-sql/pglite";
import { Client, StreamableHTTPClientTransport } from "@modelcontextprotocol/client";
import { makeHandler } from "../functions/daygrid/app.ts";
import type { MirrorItem } from "../functions/daygrid/model.ts";
import { type Db, Store } from "../functions/daygrid/store.ts";

export const MCP_KEY = "test-mcp-key-".padEnd(40, "m");
export const APP_KEY = "test-app-key-".padEnd(40, "a");
const BASE = "https://example.test/daygrid";

/** 2026-10-20 00:30(서울). UTC로는 아직 10-19이다. */
export const NOW = new Date("2026-10-19T15:30:00Z");
export const WORK = "d4a9c0e1-1f2b-4c3d-8e00-000000000002";

export function item(n: number, values: Partial<MirrorItem>): MirrorItem {
  return {
    id: `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`,
    title: `항목 ${n}`,
    body: null,
    is_task: false,
    category_id: null,
    schedule: null,
    hint: null,
    completed_at: null,
    cancelled_at: null,
    reminders: [],
    inbox_order: 0,
    ...values,
  };
}

export const allDay = (start: string, end = start) => ({ start_day: start, end_day: end, start_time: null, end_time: null });
export const timed = (day: string, start: string, end: string, endDay = day) => ({
  start_day: day,
  end_day: endDay,
  start_time: start,
  end_time: end,
});

export interface Harness {
  handler: (req: Request) => Promise<Response>;
  db: PGlite;
  sync(method: string, body?: unknown): Promise<{ status: number; body: any }>;
  push(items: MirrorItem[], results?: unknown[]): Promise<any[]>;
  call(name: string, args?: Record<string, unknown>): Promise<any>;
  client: Client;
}

/** 메모리 Postgres에 마이그레이션을 그대로 적용하고, 진짜 MCP 클라이언트로 부른다. */
export async function withServer(work: (h: Harness) => Promise<void>) {
  const db = new PGlite();
  await db.exec("create role anon; create role authenticated;");
  for (const file of [...Deno.readDirSync(new URL("../migrations", import.meta.url))].map((f) => f.name).sort()) {
    await db.exec(await Deno.readTextFile(new URL(`../migrations/${file}`, import.meta.url)));
  }
  const store = new Store(wrap(db));
  const handler = makeHandler(() => store, () => ({ mcp: MCP_KEY, app: APP_KEY }), () => NOW);

  const sync = async (method: string, body?: unknown) => {
    const response = await handler(
      new Request(`${BASE}/sync`, {
        method,
        headers: { authorization: `Bearer ${APP_KEY}` },
        body: body === undefined ? undefined : JSON.stringify(body),
      }),
    );
    return { status: response.status, body: await response.json() };
  };
  const client = new Client({ name: "test", version: "1.0.0" });
  await client.connect(
    new StreamableHTTPClientTransport(new URL(`${BASE}/mcp`), {
      fetch: (url, init) => handler(new Request(url, init)),
      requestInit: { headers: { authorization: `Bearer ${MCP_KEY}` } },
    }),
  );
  try {
    await work({
      handler,
      db,
      sync,
      client,
      push: async (items, results = []) => {
        const response = await sync("POST", {
          time_zone: "Asia/Seoul",
          items,
          categories: [{ id: WORK, name: "업무", color_hex: "#E8590C", sort_order: 1 }],
          results,
        });
        if (response.status !== 200) throw new Error(JSON.stringify(response.body));
        return response.body.commands;
      },
      call: async (name, args = {}) => {
        const result = await client.callTool({ name, arguments: args });
        const text = (result.content as { text: string }[])[0].text;
        return result.isError ? { error: text } : JSON.parse(text);
      },
    });
  } finally {
    await client.close();
    await db.close();
  }
}

function wrap(db: Pick<PGlite, "query"> & Partial<PGlite>): Db {
  return {
    query: async <T>(text: string, params: unknown[] = []) => (await db.query<T>(text, params)).rows,
    transaction: <T>(work: (tx: Db) => Promise<T>) => db.transaction!((tx) => work(wrap(tx as unknown as PGlite))) as Promise<T>,
  };
}
