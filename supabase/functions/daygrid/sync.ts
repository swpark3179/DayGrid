import { z } from "zod";
import { json } from "./auth.ts";
import { categorySchema, itemSchema } from "./model.ts";
import type { Store } from "./store.ts";

const MAX_BYTES = 8 * 1024 * 1024;

const snapshotSchema = z.object({
  time_zone: z.string().refine(isTimeZone, "unknown time zone"),
  items: z.array(itemSchema),
  categories: z.array(categorySchema),
  results: z.array(z.object({
    seq: z.number().int(),
    status: z.enum(["applied", "conflict", "not_found", "invalid"]),
  })),
});

/**
 * 앱용 API(`/sync`).
 * - GET: 앱이 반영할 변경
 * - POST: 사본 전체와 반영 결과를 올린다. 그 사이에 새로 들어온 변경을 돌려준다.
 * - DELETE: 사본과 변경을 모두 지운다.
 */
export async function handleSync(req: Request, store: Store): Promise<Response> {
  switch (req.method) {
    case "GET":
      return json({ commands: await store.pending() });
    case "POST": {
      const text = await req.text();
      if (text.length > MAX_BYTES) return json({ error: "snapshot is too large" }, 413);
      let body: unknown;
      try {
        body = JSON.parse(text);
      } catch {
        return json({ error: "body is not JSON" }, 400);
      }
      const parsed = snapshotSchema.safeParse(body);
      if (!parsed.success) {
        // 어느 칸이 잘못됐는지만 알린다. 일정 내용은 싣지 않는다.
        const issue = parsed.error.issues[0];
        return json({ error: `${issue.path.join(".")}: ${issue.message}` }, 400);
      }
      return json({ commands: await store.replace(parsed.data) });
    }
    case "DELETE":
      await store.erase();
      return json({ commands: [] });
    default:
      return json({ error: "method not allowed" }, 405);
  }
}

function isTimeZone(name: string): boolean {
  try {
    new Intl.DateTimeFormat("en", { timeZone: name });
    return true;
  } catch {
    return false;
  }
}
