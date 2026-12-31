-- DayGrid 중계 서버. 원본은 앱(SwiftData + iCloud)이고, 여기에는 사본과 Claude가 요청한 변경만 둔다.
-- 스키마 daygrid는 Data API(PostgREST)에 노출하지 않는다. Edge Function만 DB에 직접 연결해 쓴다.
create schema if not exists daygrid;

-- 일정·할일 사본. doc의 모양은 functions/daygrid/model.ts의 MirrorItem이다.
create table daygrid.items (
  id uuid primary key,
  doc jsonb not null
);

create table daygrid.categories (
  id uuid primary key,
  name text not null,
  color_hex text not null,
  sort_order integer not null default 0
);

-- Claude가 요청한 변경. 앱이 seq 순서로 반영하고 결과를 돌려준다.
create table daygrid.commands (
  seq bigint generated always as identity primary key,
  item_id uuid not null,
  kind text not null check (kind in ('create', 'update', 'reschedule', 'set_status')),
  payload jsonb not null,
  -- 충돌을 알릴 때 보일 제목(요청할 때의 제목)
  title text not null,
  status text not null default 'pending' check (status in ('pending', 'applied', 'conflict', 'not_found', 'invalid')),
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);

create index commands_pending on daygrid.commands (seq) where status = 'pending';

-- 한 줄만 둔다. 사본을 바꾸는 작업은 이 줄을 잠그고 차례로 한다.
create table daygrid.sync_state (
  id boolean primary key default true check (id),
  time_zone text not null default 'Asia/Seoul',
  last_synced_at timestamptz
);

insert into daygrid.sync_state default values;

-- 정책이 없으므로 anon/authenticated는 아무것도 읽지 못한다. 권한도 함께 뺀다.
alter table daygrid.items enable row level security;
alter table daygrid.categories enable row level security;
alter table daygrid.commands enable row level security;
alter table daygrid.sync_state enable row level security;

revoke all on schema daygrid from public, anon, authenticated;
revoke all on all tables in schema daygrid from public, anon, authenticated;
revoke all on all sequences in schema daygrid from public, anon, authenticated;
