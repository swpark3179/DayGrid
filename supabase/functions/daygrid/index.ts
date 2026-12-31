import postgres from "postgres";
import { makeHandler } from "./app.ts";
import { type Db, Store } from "./store.ts";

// DayGrid 중계 서버(docs/MCP.md). 비밀 값: DAYGRID_MCP_KEY(Claude), DAYGRID_APP_KEY(앱).

let store: Store | undefined;

function sharedStore(): Store {
  if (!store) {
    // SUPABASE_DB_URL은 Supabase가 넣어 준다. 풀러를 거쳐도 되도록 prepared statement를 쓰지 않는다.
    const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { max: 3, prepare: false, idle_timeout: 20 });
    store = new Store(wrap(sql));
  }
  return store;
}

function wrap(sql: postgres.Sql | postgres.TransactionSql): Db {
  return {
    query: async <T>(text: string, params: unknown[] = []) =>
      [...await sql.unsafe(text, params as postgres.ParameterOrJSON<never>[])] as T[],
    transaction: <T>(work: (tx: Db) => Promise<T>) =>
      (sql as postgres.Sql).begin((tx) => work(wrap(tx))) as Promise<T>,
  };
}

Deno.serve(makeHandler(sharedStore, () => ({
  mcp: Deno.env.get("DAYGRID_MCP_KEY"),
  app: Deno.env.get("DAYGRID_APP_KEY"),
})));
