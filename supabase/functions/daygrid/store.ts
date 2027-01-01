import { apply, type Change, type Command, InputError, type MirrorCategory, type MirrorItem } from "./model.ts";

/** DB 연결에서 쓰는 것만 추린 모양. 배포에서는 postgres.js, 테스트에서는 PGlite다. */
export interface Db {
  query<T>(text: string, params?: unknown[]): Promise<T[]>;
  transaction<T>(work: (tx: Db) => Promise<T>): Promise<T>;
}

export interface SyncState {
  time_zone: string;
  last_synced_at: string | null;
}

export interface Problem {
  title: string;
  kind: string;
  status: string;
  requested_at: string;
}

/** 앱이 명령을 반영한 결과. */
export interface CommandResult {
  seq: number;
  status: "applied" | "conflict" | "not_found" | "invalid";
}

export interface Snapshot {
  time_zone: string;
  items: MirrorItem[];
  categories: MirrorCategory[];
  results: CommandResult[];
}

const iso = (value: unknown) => new Date(value as string | Date).toISOString();

export class Store {
  constructor(private readonly db: Db) {}

  async state(): Promise<SyncState> {
    return await readState(this.db, false);
  }

  async items(): Promise<MirrorItem[]> {
    return (await this.db.query<{ doc: MirrorItem }>("select doc from daygrid.items")).map((row) => row.doc);
  }

  async item(id: string): Promise<MirrorItem | null> {
    return await readItem(this.db, id);
  }

  async categories(): Promise<MirrorCategory[]> {
    return await this.db.query<MirrorCategory>(
      "select id::text, name, color_hex, sort_order from daygrid.categories order by sort_order, name",
    );
  }

  async pending(): Promise<Command[]> {
    return await readPending(this.db);
  }

  /** 최근 7일 동안 앱에 반영하지 못한 변경. */
  async problems(): Promise<Problem[]> {
    const rows = await this.db.query<Problem>(
      `select title, kind, status, created_at as requested_at from daygrid.commands
       where status in ('conflict', 'not_found', 'invalid') and resolved_at > now() - interval '7 days'
       order by seq desc limit 20`,
    );
    return rows.map((row) => ({ ...row, requested_at: iso(row.requested_at) }));
  }

  /** Claude의 변경을 대기열에 넣고 사본에도 바로 반영한다. `make`는 잠근 뒤의 최신 항목을 받는다. */
  async enqueue(itemID: string, make: (item: MirrorItem | null) => Change): Promise<MirrorItem> {
    return await this.db.transaction(async (tx) => {
      await readState(tx, true);
      const item = await readItem(tx, itemID);
      const change = make(item);
      if (change.kind !== "create" && !item) throw new InputError("no item with this id");
      const title = change.kind === "create" ? change.payload.title : item!.title;
      const [row] = await tx.query<{ seq: unknown; created_at: unknown }>(
        "insert into daygrid.commands (item_id, kind, payload, title) values ($1, $2, $3::text::jsonb, $4) returning seq, created_at",
        [itemID, change.kind, JSON.stringify(change.payload), title],
      );
      const command: Command = { ...change, seq: Number(row.seq), item_id: itemID, title, created_at: iso(row.created_at) };
      return (await applyToMirror(tx, command))!;
    });
  }

  /**
   * 앱이 올린 내용으로 사본을 통째로 바꾸고, 앱이 아직 받지 못한 변경을 그 위에 다시 얹는다.
   * 같은 요청이 두 번 와도 결과가 같다. 남은 변경을 돌려준다.
   */
  async replace(snapshot: Snapshot): Promise<Command[]> {
    return await this.db.transaction(async (tx) => {
      await readState(tx, true);
      for (const result of snapshot.results) {
        await tx.query(
          "update daygrid.commands set status = $2, resolved_at = now() where seq = $1 and status = 'pending'",
          [result.seq, result.status],
        );
      }
      await tx.query("delete from daygrid.items");
      await tx.query("delete from daygrid.categories");
      await tx.query(
        "insert into daygrid.items (id, doc) select (doc->>'id')::uuid, doc from jsonb_array_elements($1::text::jsonb) doc",
        [JSON.stringify(unique(snapshot.items))],
      );
      await tx.query(
        `insert into daygrid.categories (id, name, color_hex, sort_order)
         select id, name, color_hex, sort_order
         from jsonb_to_recordset($1::text::jsonb) as c(id uuid, name text, color_hex text, sort_order integer)`,
        [JSON.stringify(unique(snapshot.categories))],
      );
      const pending = await readPending(tx);
      for (const command of pending) await applyToMirror(tx, command);
      await tx.query("update daygrid.sync_state set time_zone = $1, last_synced_at = now()", [snapshot.time_zone]);
      await tx.query("delete from daygrid.commands where resolved_at < now() - interval '30 days'");
      return pending;
    });
  }

  /** 사본과 대기 중인 변경을 모두 지운다. */
  async erase(): Promise<void> {
    await this.db.transaction(async (tx) => {
      await readState(tx, true);
      await tx.query("delete from daygrid.items");
      await tx.query("delete from daygrid.categories");
      await tx.query("delete from daygrid.commands");
      await tx.query("update daygrid.sync_state set last_synced_at = null");
    });
  }
}

/** iCloud 동기화 중에는 같은 id가 잠깐 둘일 수 있다(DuplicateMerger가 합치기 전). 하나만 남긴다. */
function unique<T extends { id: string }>(rows: T[]): T[] {
  return [...new Map(rows.map((row) => [row.id, row])).values()];
}

async function readState(db: Db, lock: boolean): Promise<SyncState> {
  const [row] = await db.query<SyncState>(
    `select time_zone, last_synced_at from daygrid.sync_state${lock ? " for update" : ""}`,
  );
  return { time_zone: row.time_zone, last_synced_at: row.last_synced_at === null ? null : iso(row.last_synced_at) };
}

async function readItem(db: Db, id: string): Promise<MirrorItem | null> {
  const [row] = await db.query<{ doc: MirrorItem }>("select doc from daygrid.items where id = $1", [id]);
  return row?.doc ?? null;
}

async function readPending(db: Db): Promise<Command[]> {
  const rows = await db.query<Command>(
    `select seq, item_id::text, kind, payload, title, created_at from daygrid.commands where status = 'pending' order by seq`,
  );
  // seq(bigint)는 문자열로, created_at은 Date로 올 수 있다.
  return rows.map((row) => ({ ...row, seq: Number(row.seq), created_at: iso(row.created_at) }));
}

async function applyToMirror(db: Db, command: Command): Promise<MirrorItem | null> {
  const [{ top }] = await db.query<{ top: number }>(
    `select coalesce(min((doc->>'inbox_order')::float8), 0)::float8 - 1 as top from daygrid.items where doc->'schedule' = 'null'::jsonb`,
  );
  const next = apply(command, await readItem(db, command.item_id), Number(top));
  if (next) {
    await db.query(
      "insert into daygrid.items (id, doc) values ($1, $2::text::jsonb) on conflict (id) do update set doc = excluded.doc",
      [next.id, JSON.stringify(next)],
    );
  }
  return next;
}
