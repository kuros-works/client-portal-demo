// デモ：Supabase でよく出る「infinite recursion detected in policy for relation ...」を再現して直す。
//   ① 自分の表を読むポリシー → 無限ループ → security definer の関数で直す
//   ② やってはいけない直し方：RLS を切る
//   ③ 陽性対照：①の形に戻すとまたエラーになり、関数の形に戻すと直る
// ローカルの Supabase だけで動く（guard.mjs が接続先を確認する。.env.local は読まない）。
// 準備と後片付けは postgres 直結（RLS を通らない）、アプリ役は supabase-js（anon キー＋ログイン）。
// 作るのは一時的な表 public.demo_recursion_profiles と関数 public.demo_is_admin() だけ。
// 本物の public.profiles には触らない。最後に必ず drop する。
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import pg from "pg";
import { loadLocalConfig, loadLocalDbConfig } from "./guard.mjs";

const NAME = "demo_recursion_profiles";
const TABLE = `public.${NAME}`;
const FUNCTION = "public.demo_is_admin()";
const POLICY = "demo read own or admin";
const DOMAIN = "@seed.test";
const SEED_PASSWORD = "seed-local-only-pw"; // seed.mjs と同じ値
const REPORT_DIR = resolve(dirname(fileURLToPath(import.meta.url)), "reports");
const REPORT_FILE = resolve(REPORT_DIR, "demo-rls-recursion-latest.md");

const USERS = [
  { who: "admin", name: "Admin", role: "admin" },
  { who: "client-a", name: "Client A", role: "client" },
  { who: "client-b", name: "Client B", role: "client" },
];

// ① ポリシーの中で、ポリシーが付いている表そのものを読む
const RECURSIVE_USING = `id = (select auth.uid()) or exists (select 1 from ${TABLE} p where p.id = (select auth.uid()) and p.role = 'admin')`;
// 直した形：admin かどうかは security definer の関数で調べる
const FIXED_USING = "id = (select auth.uid()) or (select public.demo_is_admin())";

const RECURSIVE_SHAPE = "① self-referencing subquery";
const FIXED_SHAPE = "security definer function";

const cfg = await loadLocalConfig({ requireAnon: true });
const db = new pg.Client({
  ...loadLocalDbConfig(), // ホストが 127.0.0.1 以外ならここで終了する
  connectionTimeoutMillis: 5000,
  application_name: "demo-rls-recursion",
});

const rows = [];
const mismatches = [];

// アプリ役の select。結果を表に記録し、期待と違えば控える
async function observe(step, who, client, shape, expected) {
  const { data, error, status } = await client.from(NAME).select("id, name, role");
  const row = {
    step,
    who,
    shape,
    count: data ? data.length : null,
    status,
    code: error?.code ?? null,
    message: error?.message ?? null,
  };
  rows.push(row);
  const ok = expected.code
    ? row.code === expected.code && row.count === null
    : row.code === null && row.message === null && row.count === expected.count;
  if (!ok) mismatches.push({ ...row, expected });
}

const RECURSION = { code: "42P17" };
const returns = (count) => ({ count });

async function setPolicy(using) {
  await db.query(`drop policy if exists "${POLICY}" on ${TABLE}`);
  await db.query(`create policy "${POLICY}" on ${TABLE} for select to authenticated using (${using})`);
}

async function createAdminFunction() {
  await db.query(`
    create function ${FUNCTION} returns boolean
    language sql stable security definer set search_path = ''
    as $$ select exists (select 1 from ${TABLE} where id = (select auth.uid()) and role = 'admin') $$
  `);
  await db.query(`revoke execute on function ${FUNCTION} from public, anon`);
  await db.query(`grant execute on function ${FUNCTION} to authenticated`);
}

// ポリシー → 関数 → 表の順に消す（ポリシーが関数に依存するため）
async function dropDemoObjects() {
  // drop policy は if exists を付けても、表が無いとエラーになる
  const { rows: r } = await db.query(`select to_regclass($1) as t`, [TABLE]);
  if (r[0].t !== null) await db.query(`drop policy if exists "${POLICY}" on ${TABLE}`);
  await db.query(`drop function if exists ${FUNCTION}`);
  await db.query(`drop table if exists ${TABLE}`);
  await db.query(`notify pgrst, 'reload schema'`);
}

async function assertDropped() {
  const { rows: r } = await db.query(`select to_regclass($1) as t, to_regprocedure($2) as f`, [TABLE, FUNCTION]);
  if (r[0].t !== null || r[0].f !== null) throw new Error("demo objects still exist after cleanup");
}

// notify の後、API が新しい表を見つけるまで少し待つ
async function waitForApi(client) {
  for (let i = 0; i < 20; i++) {
    const { error } = await client.from(NAME).select("id").limit(1);
    // 表が見えない間は PGRST205（schema cache に無い）
    if (!error) return;
    if (error.code !== "PGRST205") throw new Error(`unexpected API error: ${error.code} ${error.message}`);
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error("API did not pick up the new table (schema cache not reloaded)");
}

async function signIn(who) {
  const client = cfg.makeClient(cfg.anonKey);
  const { error } = await client.auth.signInWithPassword({ email: `${who}${DOMAIN}`, password: SEED_PASSWORD });
  if (error) throw new Error(`sign-in failed for ${who}: ${error.message}`);
  return client;
}

let failed = null;
try {
  await db.connect();

  const { rows: found } = await db.query(`select id, email from auth.users where email = any($1)`, [
    USERS.map((u) => `${u.who}${DOMAIN}`),
  ]);
  const seeded = USERS.map((u) => ({ ...u, id: found.find((f) => f.email === `${u.who}${DOMAIN}`)?.id }));
  if (seeded.some((u) => !u.id)) throw new Error("seed users not found. Run: node scripts/local-seed/seed.mjs");

  // ---------- 準備 ----------
  await dropDemoObjects(); // 前の実行の残りがあれば消す
  await db.query(`
    create table ${TABLE} (
      id uuid primary key references auth.users (id) on delete cascade,
      name text,
      role text not null check (role in ('admin', 'client'))
    )
  `);
  for (const u of seeded) {
    await db.query(`insert into ${TABLE} (id, name, role) values ($1, $2, $3)`, [u.id, u.name, u.role]);
  }
  await db.query(`alter table ${TABLE} enable row level security`);
  // Supabase は新しい表に権限を自動で付けるので、いったん外してから必要な分だけ付ける
  await db.query(`revoke all on ${TABLE} from anon, authenticated, service_role`);
  await db.query(`grant select on ${TABLE} to authenticated`);
  await db.query(`notify pgrst, 'reload schema'`);

  const admin = await signIn("admin");
  const clientA = await signIn("client-a");
  const clientB = await signIn("client-b");
  await waitForApi(clientA);

  // ---------- ① 無限ループ ----------
  await setPolicy(RECURSIVE_USING);
  await observe("① Recursion", "client-a", clientA, RECURSIVE_SHAPE, RECURSION);
  await observe("① Recursion", "admin", admin, RECURSIVE_SHAPE, RECURSION);

  // ---------- 直す ----------
  await createAdminFunction();
  await setPolicy(FIXED_USING);
  await db.query(`notify pgrst, 'reload schema'`);
  await observe("① Fix", "client-a", clientA, FIXED_SHAPE, returns(1));
  await observe("① Fix", "client-b", clientB, FIXED_SHAPE, returns(1));
  await observe("① Fix", "admin", admin, FIXED_SHAPE, returns(3));

  // ---------- ② やってはいけない直し方 ----------
  await db.query(`alter table ${TABLE} disable row level security`);
  try {
    await observe("② Wrong fix: RLS disabled", "client-a", clientA, "RLS disabled (policy ignored)", returns(3));
  } finally {
    await db.query(`alter table ${TABLE} enable row level security`);
  }
  await observe("② RLS enabled again", "client-a", clientA, FIXED_SHAPE, returns(1));

  // ---------- ③ 陽性対照 ----------
  await setPolicy(RECURSIVE_USING);
  await observe("③ Control: broken again", "client-a", clientA, RECURSIVE_SHAPE, RECURSION);
  await setPolicy(FIXED_USING);
  await observe("③ Control: fixed again", "client-a", clientA, FIXED_SHAPE, returns(1));
} catch (e) {
  failed = e;
} finally {
  try {
    await dropDemoObjects();
    await assertDropped();
  } catch (e) {
    console.error(`[demo] cleanup failed: ${e.message}. Drop ${FUNCTION} and ${TABLE} by hand.`);
    process.exitCode = 1;
  }
  await db.end().catch(() => {});
}

if (failed) {
  console.error(`[demo] failed: ${failed.message}`);
  process.exit(1);
}

// ---------- 表を出す ----------
const esc = (s) => String(s).replaceAll("|", "\\|");
const lines = [
  "# demo-rls-recursion",
  "",
  `Run at ${new Date().toISOString()} (local Supabase only). ${TABLE} and ${FUNCTION} were dropped afterwards.`,
  "",
  "| Step | Who | Policy shape | Rows | HTTP | error.code | error.message |",
  "| --- | --- | --- | --- | --- | --- | --- |",
  ...rows.map(
    (r) =>
      `| ${[r.step, r.who, r.shape, r.count ?? "null", r.status, r.code ?? "null", r.message ?? "null"].map(esc).join(" | ")} |`,
  ),
  "",
  "Policy shapes (`for select to authenticated`):",
  "",
  "```sql",
  "-- ① self-referencing subquery",
  `using (${RECURSIVE_USING})`,
  "",
  "-- security definer function",
  `using (${FIXED_USING})`,
  "```",
  "",
];
mkdirSync(REPORT_DIR, { recursive: true });
writeFileSync(REPORT_FILE, lines.join("\n"));
console.log(lines.join("\n"));
console.log(`report: ${REPORT_FILE}`);

if (mismatches.length > 0) {
  console.error(`[demo] ${mismatches.length} step(s) did not match the expected result:`);
  for (const m of mismatches) console.error(`  ${m.step} / ${m.who}: expected ${JSON.stringify(m.expected)}`);
  process.exitCode = 1;
}
