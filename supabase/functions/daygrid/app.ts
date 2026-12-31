import { createMcpHandler } from "@modelcontextprotocol/server";
import { json, reject } from "./auth.ts";
import { makeServer } from "./mcp.ts";
import type { Store } from "./store.ts";
import { handleSync } from "./sync.ts";

export interface Keys {
  /** Claude 커넥터에 넣는 키 */
  mcp: string | undefined;
  /** 앱 설정에 넣는 키 */
  app: string | undefined;
}

/**
 * `/daygrid/mcp`는 Claude용, `/daygrid/sync`는 앱용이다. 키를 따로 확인한다.
 * 키를 확인하기 전에는 DB를 건드리지 않는다.
 */
export function makeHandler(store: () => Store, keys: () => Keys, now?: () => Date) {
  const mcp = createMcpHandler(() => makeServer(store(), now));
  return async (req: Request): Promise<Response> => {
    const path = new URL(req.url).pathname.replace(/\/+$/, "");
    try {
      if (path.endsWith("/mcp")) return (await reject(req, keys().mcp)) ?? await mcp.fetch(req);
      if (path.endsWith("/sync")) return (await reject(req, keys().app)) ?? await handleSync(req, store());
      return json({ error: "not found" }, 404);
    } catch (error) {
      console.error("request failed:", error instanceof Error ? error.name : typeof error);
      return json({ error: "server error" }, 500);
    }
  };
}
