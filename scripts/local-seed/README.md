# local-seed

RLS 検証用のテストデータを、**ローカルの Supabase だけ**に作るスクリプト。

## 使い方

```bash
pnpm supabase start -x realtime,imgproxy,mailpit,edge-runtime,logflare,vector,supavisor
pnpm supabase status -o env > .env.seed.local   # git に入らない（.gitignore の .env*）
node scripts/local-seed/seed.mjs
```

- 何度実行しても同じ結果になる。実行のたびに `@seed.test` のユーザーと、その人たちの会社・案件・ファイルを消して作り直す（後片付けは organization_id 経由）。
- `.env.seed.local` にはキーが入る。画面に表示したり、コミットしたりしない。

## 作られるデータ

- ユーザー（パスワードは全員同じローカル専用の値。`seed.mjs` の `SEED_PASSWORD`）
  - `admin@seed.test`（管理者・どの会社にも入らない）
  - `client-a@seed.test`（Company A の owner）
  - `client-a-staff@seed.test`（Company A の staff）
  - `client-b@seed.test`（Company B の owner）
- 会社 2 社（メンバー 3 行）・案件 6 件・ファイル 7 件・案件メモ（project_notes）6 行・chunk（project_chunks）13 行
- 案件は `organization_id` で会社に紐づける（`projects.client_id` は 0006 で削除済み）
- 0007（RAG 用の DB）が当たっていないと、project_notes の insert で止まる
- 質問の回数（question_usage・0008）の行は作らない。ユーザーを消すと連動して消えるので、seed を流すと seed ユーザーの回数も 0 に戻る

| 案件 | 会社 | status | amount | 支払い | ファイル（お客様から） |
|---|---|---|---|---|---|
| A-1 | A | in_progress | なし | - | 見える |
| A-2 | A | in_review | 50000 | unpaid | 見えない |
| A-3 | A | delivered | 30000 | paid | 見える（2 件・日本語名あり） |
| B-1 | B | in_progress | なし | - | 見える |
| B-2 | B | delivered | 20000 | unpaid | 見えない |
| B-3 | B | in_review | 50 | paid | 見える |

### メモと chunk（RAG）

- 案件ごとにメモ 1 行。本文に目印（`CANARY-A1-NOTE` など）を入れる
- chunk は 13 行。メモ由来 7 行（A-1 だけ 2 行）と、ファイル由来 6 行（A-3 の日本語名のファイルには作らない）
- ファイル由来の chunk は、seed で作った project_files の行を指す（`(file_id, project_id)` の複合外部キー）
- 埋め込みは偽物：1024 次元で `slot` 番目だけ 1（乱数なし・毎回同じ）。`embedding_model` は `dummy-1024`
  - slot が違えばコサイン類似度は 0、同じなら 1。verify-rls はベクトルを DB から読んで検索に使う

| slot | 案件 | 出所 | 目印 | お客様から |
|---|---|---|---|---|
| 0・1 | A-1 | メモ | CANARY-A1-NOTE・CANARY-A1-NOTE-2 | 見える |
| 2 | A-1 | brief.txt | CANARY-A1-FILE-NOINVOICE | 見える |
| 3 | A-2 | メモ | CANARY-A2-NOTE | 見える（メモは未払いでも見える） |
| 4 | A-2 | draft.txt | CANARY-A2-FILE-UNPAID | 見えない |
| 5 | A-3 | メモ | CANARY-A3-NOTE | 見える |
| 6 | A-3 | report.txt | CANARY-A3-FILE-PAID | 見える |
| 7 | B-1 | メモ | CANARY-B1-NOTE | 見える |
| 8 | B-1 | brief.txt | CANARY-B1-FILE-NOINVOICE | 見える |
| 9 | B-2 | メモ | CANARY-B2-NOTE | 見える |
| 10 | B-2 | draft.txt | CANARY-B2-FILE-UNPAID | 見えない |
| 11 | B-3 | メモ | CANARY-B3-NOTE | 見える |
| 12 | B-3 | notes.txt | CANARY-B3-FILE-PAID | 見える |

見える行数：A社オーナー・A社スタッフはメモ 3・chunk 6、B社オーナーはメモ 3・chunk 5、管理者はメモ 6・chunk 13。

## 安全策（guard.mjs）

- 読むのは `.env.seed.local` だけ。`.env.local` と `process.env` は読まない。
- `API_URL` のホストが `127.0.0.1` か `localhost` でなければ、何もせず終了する。
- キーは、JWT 形式（`iss` が `supabase-demo` の service_role）か `sb_secret_` 形式のときだけ通す。
- ローカル Supabase が応答しなければ終了する。
- すべての通信の直前にも、ホストを確認する。
- 消すのは `@seed.test` のユーザーに紐づくものだけ。

## verify-rls.mjs（RLS の検証）

先に seed.mjs でテストデータを作ってから実行する。

```bash
node scripts/local-seed/verify-rls.mjs
```

- anon・A社 owner（client-a）・A社 staff（client-a-staff）・B社 owner（client-b）・管理者の立場で、読み取り・書き込み・Storage・RPC を試し、表で PASS / FAIL を出す。
- 攻撃役は anon キー＋パスワードログインだけ。service_role は、準備・書き込み後の読み直し・このスクリプトが作った Storage の残骸の掃除にだけ使う。
- ローカルの Postgres（`DB_URL`・127.0.0.1 だけ）には、ふだんは読むだけでつなぐ。書き込みもできる接続は、次の 2 つだけに使う（question_usage は service_role からも読み書きできないため）
  - `deleteSeedQuotaRows()`：question_usage の、seed ユーザー（admin・client-a・client-a-staff・client-b）の行を消す
  - `inRolledBackTransaction(fn)`：必ず rollback で終わるトランザクションの中で確かめる
- FAIL が出ても、RLS や migrations は直さない。報告だけ。
- 結果は `scripts/local-seed/reports/verify-rls-latest.md` に保存される（git 無視。キー・パスワード・トークンは書かない）。
- 終了コードは、FAIL があれば 1。
- 全部で 518 checks（ビューの見張りの前は 510、0012 の前は 482、0011 の前は 467、0010 の前は 459、0009 の前は 422、0008 の前は 384、0007 の前は 279）。

### RAG（0007）の確認

- メモ・chunk：自社の分だけ見えるか。未払い案件のファイル由来の chunk・他社の行が、id を指定しても 0 行か。書き込みはすべて拒否されるか。
- `match_project_chunks`：
  - 他社の支払い済みファイル由来の chunk と同じベクトルで探しても、他社の行は 0 件（自社の見える行だけが返る）。対照として、自社のベクトルなら 1 件目がその行（類似度 1）
  - `filter_project_id` に他社の案件なら 0 件、自社の未払い案件ならメモ由来の行だけ
  - 件数は 1〜10：管理者に 1000 を渡すと 10 件、0 を渡すと 1 件
  - anon は呼べない。EXECUTE は authenticated だけ（service_role は false。`has_function_privilege` で確認）
- 支払い後に見える・ファイルを消すと chunk も消える：A社にテスト用の案件（amount あり・unpaid）・ファイル 1 行・chunk 1 行を service_role で作り、未払いでは見えない → paid にすると見える → 管理者がファイルの行を消すと chunk も消える → 案件を消す。途中で失敗しても finally で消す。seed の既存データは触らない。

### 質問の回数制限（0008）の確認（38 checks）

- 権限：question_usage は anon・authenticated・service_role のどれも 8 種類とも無い（`has_table_privilege`）。`consume_question_quota` の EXECUTE は authenticated だけ（anon・service_role は false）
- 拒否：anon の RPC と insert、お客様 3 人の「自分の行」への insert・update・delete、service_role キーでの RPC が、すべてエラー（42501）で止まる。0 件ではなくエラーであることを見る（権限そのものが無いため）
- 回数（PostgREST 経由・本人のセッション）：
  - client-a の 1 回目は `allowed=true, remaining=19`。行は本人・UTC の今日・1 回
  - スタッフ・B社オーナーの 1 回目もそれぞれ `remaining=19`（人ごとに数える）
  - 行を消してから client-a で 25 回を同時に呼ぶ → ちょうど 20 回受け付け・5 回拒否（remaining=0）・エラー 0。remaining は 0〜19 がちょうど 1 回ずつ。行は 20
  - 21 回目以降は `allowed=false, remaining=0`。行は 20 のまま
- 回数（rollback で終わるトランザクション）：
  - JWT の sub が無い（uid が null）と `error 42501: not authenticated`
  - 昨日（UTC）が 20 でも、今日は `allowed=true, remaining=19`（日付の境目）
  - 終わった後、トランザクションの中の変更が残っていない
- 後片付け：
  - テストの前（基準のスナップショットを取る前）に、seed ユーザーの回数の行を消す。アプリの手動確認で残った行があっても、最後の data unchanged が崩れないようにするため（消したときは件数を表示する）
  - 回数のテストの最初と finally でも消し、最後に seed ユーザーの行が 0 件であることを確かめる
  - スナップショットには question_usage の全行も入る（service_role では読めないので、読むだけの pg 接続で読む）
- 日付は UTC。日本時間の朝 9 時より前に流すと、行の日付は前の日になる

### 行の無い Storage の実体（0010）の確認（8 checks）

- ファイルの行を消した後に Storage の削除だけ失敗した状態をまねる。A社の支払い済みの案件のフォルダに、project_files の行が無い実体（`<案件ID>/verify-orphan-<uuid>`）を service_role で 1 つ上げる
- お客様（client-a・client-a-staff）：その実体の download・createSignedUrl・createSignedUrls がすべて拒否される（3 件 × 2 人）
- 管理者：その実体を download できる（1 件）
- 実体は finally で消し、消えたことを確かめる（1 件）。失敗しても、最後の掃除（probePaths）で消え、既存の bucket file count はそのまま通る
- 0010_rollback.sql で戻すと、お客様の 6 件だけが FAIL になる（461 PASS / 6 FAIL。2026-11-23 に確認）

### Default privileges (0011) (15 checks)

On Supabase, new tables, sequences and functions that `postgres` creates in `public` get privileges for `anon`, `authenticated` and `service_role` by default. Migration 0011 removes those three roles from the `postgres` rows for `public` (tables, sequences, functions). Existing objects keep the grants set in 0004–0010. We still write per-table / per-function revoke and grant in every migration (two layers), and `service_role` now gets nothing by default either, so grant it what each new table needs.

- **Local and production start from different defaults** (checked on 2026-12-04; production was only read in the SQL Editor). The `postgres` rows for `public`:
  - local: tables give `anon` / `authenticated` / `service_role` everything (`arwdDxtm`), sequences `rwU`, functions `EXECUTE`
  - production: tables give the three roles only `TRUNCATE`, `REFERENCES`, `TRIGGER`, `MAINTAIN` (`Dxtm`); sequences and functions list only `postgres`
  - neither has an all-schemas row. 0011 revokes everything from the three roles, so both end in the same shape: no grantee other than `postgres` in those rows, and no all-schemas row. `supabase/sql/0011_verify.sql` `[POST]` / `[PROBE]` and these checks expect that shape; `[PRE]` only shows the current state. `0011_rollback.sql` has a `[LOCAL]` and a `[PRODUCTION]` section, one for each starting shape.
- **Why `FOR ROLE postgres`**: default privileges are stored per creating role. Without `FOR ROLE`, the statement only changes the defaults of whoever runs it, so the `postgres` defaults could stay open.
- **Known limit: functions keep `PUBLIC` execute**. Postgres grants `EXECUTE` on new functions to `PUBLIC` (every role), so `anon` / `authenticated` can still call a new function through `PUBLIC`. Keep revoking `execute ... from public, anon` per function.
- **Why there is no schema-less `revoke execute on functions from public`**: the first version of 0011 had it. In production `postgres` owns some extensions (`pg_stat_statements`, `pgcrypto`, `uuid-ossp`) and has no row for the `extensions` schema, so an all-schemas revoke could make functions of extensions that `postgres` installs later uncallable from the app. Locally, extensions are owned by `supabase_admin`, so this did not show up.
- **`supabase_admin` cannot be changed**: `postgres` is neither a superuser nor a member of `supabase_admin`, so `alter default privileges for role supabase_admin ...` fails with `42501 permission denied to change default privileges`. Objects created by `supabase_admin` still get the old defaults.
- **How it is checked** (inside a transaction that always rolls back, so nothing is left):
  - the connection runs as the owner role of 0011 (1 check)
  - the `postgres` rows of `pg_default_acl` for public tables / sequences / functions have no grantee other than the owner, and there is no all-schemas row (4 checks). The report shows `postgres` as `owner`, because `redact()` would hide the word when the local DB password is `postgres`
  - a throwaway table and identity sequence: `anon` / `authenticated` / `service_role` have no privileges (`has_*_privilege`, 6 checks)
  - a throwaway function: its `proacl` has no entry for the three roles (3 checks), and `PUBLIC` keeps `EXECUTE` (the known limit, 1 check)
- **Positive control**: after the `[LOCAL]` section of `supabase/sql/0011_rollback.sql`, 12 of the 15 checks FAIL (470 PASS / 12 FAIL, checked on 2026-12-04; the owner check, the all-schemas row and the `PUBLIC` check still PASS). Re-apply 0011 and they PASS again (482 PASS).
- The same checks for the SQL Editor are in `supabase/sql/0011_verify.sql` (`[PRE]` / `[POST]` / `[PROBE]`).

### RLS helpers in a private schema (0012) (28 checks)

Migration 0012 moves `is_admin()`, `is_org_member(uuid)` and `is_org_owner(uuid)` from `public` to a new `private` schema.

- **Why private**: `public` is exposed through the Data API, so every function in it can be called as an RPC (`POST /rest/v1/rpc/is_admin`). These helpers are only meant for policies; the app never calls them, and no policy even uses `is_org_owner`. `private` is not in `[api] schemas` (and must not be added to the production Exposed schemas), so the RPC now returns `404 PGRST202`, and `Content-Profile: private` returns `406 PGRST106`.
- **Why no role gets `USAGE` on `private`**: a policy stores the function by OID, not by name, and `alter function ... set schema` keeps the OID. Schema `USAGE` is only checked when a name is looked up, so policies keep working without it (all 16 policies, row counts unchanged for the admin, both company A users and company B). Only `EXECUTE` is needed: without it every table and storage read fails with `42501 permission denied for function is_admin`. Leaving `USAGE` off also blocks calling the helpers by name from SQL (`42501 permission denied for schema private`). `EXECUTE` is granted to `authenticated` only.
- **`FORCE ROW LEVEL SECURITY` had no effect**: `postgres` owns the helpers and has `rolbypassrls = true` (not superuser). With `force row level security` on `profiles` (inside a rolled-back transaction), `is_admin()` still returned true for the admin and false for clients, and row counts were the same. 0012 does not add `FORCE`.
- **0011 does not cover `private`**: its default privileges are for `public` only. A new function in `private` gets `EXECUTE` for `PUBLIC`; revoke and grant per function.
- **How it is checked**: the three functions exist only in `private` (3), the schema owner and no grantee other than the owner (2), no `USAGE` for `anon` / `authenticated` / `service_role` (3), each function's `proacl`, owner / security definer / `search_path` and `EXECUTE` for the three roles (15), 16 policies depend on `private` functions and show `private.` (2), a call by name as `authenticated` fails with `42501` (1, rolled back), and `Content-Profile: private` gives `406 PGRST106` for anon and client-a (2). The 19 existing RPC checks for the helpers (anon, the three clients, admin) now expect `404 PGRST202`.
- **Positive control**: after the `[LOCAL]` section of `supabase/sql/0012_rollback.sql`, 47 checks FAIL (463 PASS / 47 FAIL, checked on 2026-12-05): 26 of the 28 new checks, the 19 RPC checks and the 2 OpenAPI RPC lists. The two `Content-Profile` checks still PASS, because they check the API config, not 0012. Re-apply 0012 and all 510 PASS.
- The same checks for the SQL Editor are in `supabase/sql/0012_verify.sql` (`[PRE]` / `[POST]` / `[PROBE]`).

### Views and materialized views (8 checks)

A plain view runs with its owner's rights. Here the owner is `postgres`, which has `rolbypassrls = true`, so a view over `projects` skips RLS. Once it is granted, client-a sees company B's projects, and with an `anon` grant anyone with the anon key can read every row through `/rest/v1`. There are no views today; this guards the next one.

- **Create views `with (security_invoker = true)`.** The view then runs as the caller, and RLS applies as if the caller read the table directly.
- **Never grant a materialized view to `anon` / `authenticated` (or `PUBLIC`).** A materialized view cannot have `security_invoker` (`22023 unrecognized parameter`), and its rows are fixed at refresh time, so RLS never applies.
- **0011 does not cover every case.** It only changes the defaults for objects `postgres` creates in `public`. A view created by `supabase_admin` in `public`, or by `postgres` in `storage`, gets every privilege for `anon` / `authenticated` at once (`storage` is not exposed through the API).
- **How it is checked** (`runViewGuards()`):
  - watch (2): in `public` and `graphql_public` (the `[api] schemas`), skipping objects owned by an extension, there is no view whose `security_invoker` is not true, and no materialized view that `anon`, `authenticated` or `PUBLIC` can `SELECT`. `reloptions` keeps the value as written (`on`, `1`, `yes`…), so it is read with `::boolean`
  - control (2, rolled back): a throwaway view without `security_invoker` and a materialized view granted to `authenticated` are both flagged by the same SQL
  - leak demo (4, rolled back): a granted plain view shows client-a every company's rows and anon every row; after `security_invoker = true`, client-a sees only company A and anon gets `42501`
- **Positive control** (2026-12-06, local, then dropped): with a real view without `security_invoker` and a materialized view granted to `anon`, the run was 515 PASS / 3 FAIL: the 2 watch checks and the existing `tables and views in public` check, which compares names only and does not see materialized views. After dropping them, 518 PASS.

### 列の読み取り（SELECT）の確認

期待値は `verify-rls.mjs` の先頭の `EXPECTED_READABLE_COLUMNS`（ロールごと・テーブルごとに読めてよい列）。列が多くても少なくても FAIL。

1. 権限：`.env.seed.local` の `DB_URL` で Postgres に直接つなぎ、`information_schema.columns` の全列に `has_column_privilege`（anon・authenticated、SELECT）を当てる。表全体の権限も数える。public のテーブル・ビューが期待値の 10 以外にあっても FAIL。
   - 接続先のホストは `127.0.0.1` だけ（`localhost` も不可）。クエリ文字列つきの URL も止める（`guard.mjs` の `loadLocalDbConfig()`）。
   - 接続後は `default_transaction_read_only = on` にして、SELECT だけを送る。
2. 実際の読み取り：client-a・client-b・admin でログインし、各テーブルを `select *` して、返ってきた列名を比べる。読めてよい列があるテーブルで 1 行も返らなければ FAIL（確認できていないため）。anon は既存の「エラーか 0 件」の確認で見る。

### service_role の表の権限の確認

期待値は `verify-rls.mjs` の `EXPECTED_SERVICE_ROLE_PRIVILEGES`（0009 の後の形。0010 は表の権限を変えない）。

- 列の確認と同じく `DB_URL` で Postgres に読み取り専用でつなぎ、public の 10 の表それぞれに `has_table_privilege('service_role', …)` で 8 種類（SELECT・INSERT・UPDATE・DELETE・TRUNCATE・REFERENCES・TRIGGER・MAINTAIN）を当てる。MAINTAIN は `information_schema` に出ないので、この関数で見る。
- 期待値と完全に一致すれば PASS（8 つの表は SELECT・INSERT・UPDATE・DELETE、stripe_events は SELECT・INSERT だけ、question_usage は何も無い）。1 表で 1 件、合計 10 件。
  - SELECT・INSERT・UPDATE・DELETE の 8 つ：profiles・projects・project_files・organizations・organization_members・project_notes・project_chunks・project_file_ingests（project_notes・project_chunks・project_file_ingests は seed 用）
- FAIL のときの表示：
  - `extra (should be revoked)`：外したはずの権限が残っている（0006 が当たっていない、新しい表で revoke を忘れた、など）
  - `missing (app needs it)`：アプリが使う権限が無い（Server Action・Webhook が失敗する）
- 新しい表を作ったら、期待値にその表を足す（足さないと、その表は見張られない）。
- 0006_rollback.sql で 0006 の前に戻すと、6 件とも `extra` で FAIL になることを確かめてある。

### 陽性対照（列の確認が FAIL を出せるかの確認）

```bash
node scripts/local-seed/verify-rls.mjs --positive-control                  # 既定：projects.stripe_session_id
node scripts/local-seed/verify-rls.mjs --positive-control=profiles.email   # 対象の列を指定
```

- 期待値の写しから指定の列を抜き、存在しない列 `__control_missing__` を足して、列の確認だけを走らせる。本物の期待値は変えない。
- 対象のテーブルでは「抜いた列が extra、足した列が missing として検出された」ときだけ PASS。検出できなければ FAIL（終了コード 1）。ほかのテーブルは通常どおりの判定。
- 結果は `reports/verify-rls-control.md` に保存する（`verify-rls-latest.md` は上書きしない）。
- 全部で 55 checks（0008 の前は 49、0007 の前は 37。表が 9 つになり、列の権限で +2、4 人の読み取りで +4）。

### RAG の陽性対照（ポリシーをわざと緩めて、FAIL が出るかの確認）

`positive-control/` の SQL で、ローカルの DB の project_chunks「client select own」ポリシーを一時的に壊し、verify-rls が FAIL を出せることを確かめる。**ローカル専用**。

- `run-sql.mjs`：SQL ファイルを `.env.seed.local` の `DB_URL` に流す。接続先は 127.0.0.1:54322 だけで、流す前に表示する。`pnpm supabase db ...`（リンク先に向くもの）は使わない
- どの SQL も先頭で、seed のユーザー（`admin@seed.test`）がいない DB では止まる

| ファイル | すること |
|---|---|
| `qual.sql` | 今のポリシーの式（qual）を表示する（select だけ） |
| `break-a.sql` | A：`using (true)`（全社・全部見える） |
| `break-b.sql` | B：会社の条件だけ残し、支払いの条件を外す |
| `restore.sql` | 0007_rag.sql と同じ式に戻す |

```bash
R=scripts/local-seed/positive-control
node $R/run-sql.mjs $R/qual.sql          # 1. 式を控える
node $R/run-sql.mjs $R/break-a.sql       # 2. A を流す
node scripts/local-seed/verify-rls.mjs   #    → 32 FAIL（終了コード 1）
node $R/run-sql.mjs $R/restore.sql       # 3. 戻す
node $R/run-sql.mjs $R/qual.sql          #    → 1. と文字まで同じ
node $R/run-sql.mjs $R/break-b.sql       # 4. B を流す
node scripts/local-seed/verify-rls.mjs   #    → 25 FAIL（終了コード 1）
node $R/run-sql.mjs $R/restore.sql       # 5. 戻す
node $R/run-sql.mjs $R/qual.sql          #    → 1. と文字まで同じ
node scripts/local-seed/verify-rls.mjs   #    → 全部 PASS / FAIL 0 に戻る
```

- FAIL の件数は 0007 の時点（全 384 件）で測った数。そのときは A が 32 FAIL / 352 PASS、B が 25 FAIL / 359 PASS、戻して 384 PASS。0008 のテスト（38 件）は project_chunks のポリシーに関係しないので、0008 の後は PASS だけが 38 件増える見込み（A は 390 PASS、B は 397 PASS、戻して 422 PASS。0008 の後には測っていない）

- A（32 FAIL）：テナント 3 人 × 9 件（chunk の select・id 指定・埋め込み・他社のベクトルでの検索・未払いのベクトル・filter 2 種・match_count 1000）と、テスト用の案件での 5 件（未払いの select・rpc × A社 2 人、他社からの select）。書き込み拒否・管理者・anon・列の確認は PASS のまま
- B（25 FAIL）：テナント 3 人 × 6 件（chunk の select・未払いの id 指定・埋め込み・未払いのベクトル・filter 自社の未払い・match_count 1000）と、テスト用の案件の未払いの select・rpc × A社 2 人の 4 件、他社のベクトルでの検索（#4）の 3 件。他社に関わるテストは PASS のまま
  - #4 は B では「他社の行 0 件」は守られ、自社の見えない行が混ざって FAIL する。A社の 2 人は自社の行が 7 行あって 6 件しか返らず、類似度 0 の同点の並び順しだいで PASS もありうる（そのときは 23〜24 FAIL）。B社は必ず FAIL
- 壊すのは SELECT のポリシーだけなので、verify-rls の書き込みのテストは壊している間も拒否される。テスト用の案件も finally で消すので、最後の data unchanged は identical のまま
- 途中で止まったら、必ず `restore.sql` を流してから `qual.sql` と verify-rls で元どおりかを確かめる

### 質問の回数制限の陽性対照 C（上限の where をわざと外して、FAIL が出るかの確認）

同じ `positive-control/` の SQL で、ローカルの DB の `consume_question_quota` から `where u.question_count < daily_limit` を一時的に外し、上限を過ぎても数え続ける状態で verify-rls が FAIL を出せることを確かめる。**ローカル専用**。流し方・安全策は RAG の陽性対照と同じ（`run-sql.mjs`・seed の admin がいない DB では止まる）。

| ファイル | すること |
|---|---|
| `prosrc-c.sql` | 関数の本文（prosrc）と md5・長さ・definer・volatile・search_path・持ち主・ACL を表示する（select だけ） |
| `break-c.sql` | C：`create or replace` で、上限の where の 1 行だけを外す（持ち主・EXECUTE の権限はそのまま） |
| `restore-c.sql` | 0008_question_quota.sql と本文が文字まで同じ関数に戻す |

```bash
R=scripts/local-seed/positive-control
node $R/run-sql.mjs $R/prosrc-c.sql      # 1. 本文と md5 を控える
node $R/run-sql.mjs $R/break-c.sql       # 2. C を流す
node scripts/local-seed/verify-rls.mjs   #    → 6 FAIL / 461 PASS（終了コード 1）
node $R/run-sql.mjs $R/restore-c.sql     # 3. 戻す
node $R/run-sql.mjs $R/prosrc-c.sql      #    → 1. と同じ行（md5 も同じ）
node scripts/local-seed/verify-rls.mjs   #    → 467 PASS / FAIL 0 に戻る
```

- C（6 FAIL）：同時 25 回の 2 件（25 回とも受け付け・remaining が -5〜19）、25 回の後の回数（25）、21 回目（`allowed=true, remaining=-6`）、上限の後の回数（26）、rollback の後の確認（today: 26）。1 回目・人ごと・uid が null・日付の境目・権限・拒否は PASS のまま
- 戻した後の本文の md5 は、0008_question_quota.sql の `$$ … $$` の中身と同じ（2026-11-19 に確認：674 文字）
- 回数の行は finally で消すので、壊している間も最後の data unchanged は identical のまま
- 上の件数（6 FAIL / 461 PASS・戻して 467 PASS）は 2026-11-24 に CLI 3.2.0 で測った数（全 467 件）。0008 の時点（全 422 件）は 6 FAIL / 416 PASS・戻して 422 PASS だった。0009・0010 のテストは回数制限に関係しないので、増えたのは PASS の 45 件だけで、落ちる 6 件は同じ
- 途中で止まったら、必ず `restore-c.sql` を流してから `prosrc-c.sql` と verify-rls で元どおりかを確かめる

## Demo: why a Supabase query returns nothing (no error)

`demo-empty-result.mjs` reproduces three common causes of "the data is there, but my query comes back empty, with no error", then fixes each one:

1. **No policy**: RLS is on, but no policy lets the user read the rows.
2. **Wrong column**: a policy exists, but it compares the wrong column (`id = auth.uid()` instead of `owner_id = auth.uid()`).
3. **Not signed in**: the policy is `to authenticated`, but the app queries with the anon client before sign-in.

```bash
node scripts/local-seed/demo-empty-result.mjs
```

It creates a temporary table `public.demo_empty_notes` (3 rows for client-a, 2 for client-b), and compares what the app sees (supabase-js, anon key + client-a sign-in) with a direct Postgres count. The result table is printed and written to `scripts/local-seed/reports/demo-empty-result-latest.md` (git-ignored). The table is dropped in a `finally` block, even if a step fails. Run the seed first.

SQL Editor bypasses RLS, the app doesn't. That is why the data looks fine in the dashboard and empty in the app.

Local only: `guard.mjs` refuses any host other than 127.0.0.1 / localhost, and `.env.local` is never read. It never touches production.

### テストでデータが変わってしまったとき

書き込みの検証が破れてデータが変わった場合は、seed.mjs で作り直せる。

```bash
node scripts/local-seed/seed.mjs
```

## Demo: "infinite recursion detected in policy for relation"

`demo-rls-recursion.mjs` reproduces this common Supabase error (`42P17`) and fixes it.

- **Cause**: a policy on a table runs a subquery on the same table (for example, "can this user read the row? check their role in this table"). Reading the table inside the policy applies the policy again, so Postgres stops with an error.
- **Fix**: move the role check into a `security definer` function. It runs as its owner (here `postgres`, which also owns the table), so RLS is not applied inside it and the loop is gone.
- **Not a fix**: disabling RLS also makes the error go away, but then every signed-in user with `select` on the table reads every row. The script shows client-a reading all 3 rows, then enables RLS again.
- **Positive control**: the script puts the broken policy back, checks that the error returns, and restores the fix.

```bash
node scripts/local-seed/demo-rls-recursion.mjs
```

It creates a temporary table `public.demo_recursion_profiles` and a function `public.demo_is_admin()`, and signs in as the seed admin, client-a and client-b with supabase-js (anon key). The result table is printed and written to `scripts/local-seed/reports/demo-rls-recursion-latest.md` (git-ignored). The policy, function and table are dropped in a `finally` block, even if a step fails. The script exits with code 1 if any step gives an unexpected result. Run the seed first. It does not touch the real `public.profiles` table and adds no migration.

Local only: `guard.mjs` refuses any host other than 127.0.0.1 / localhost, and `.env.local` is never read. It never touches production.

### Be careful with `security definer`

A `security definer` function bypasses the caller's RLS, so keep it small and locked down:

- Add `set search_path = ''` and write every object with its schema (`public.…`, `auth.uid()`), so a caller cannot swap in their own objects.
- Grant `execute` only to the roles that need it. Revoke it from `public` and `anon`, then grant it to `authenticated`. New functions also get `EXECUTE` for `PUBLIC` by default (0011 does not change that), and before 0011 the local defaults gave `service_role` execute too; revoke what nothing needs (the demo leaves `service_role`).
- Answer only about the caller (`auth.uid()`). A function in an exposed schema can also be called through the API as an RPC; this project keeps its real helpers in the unexposed `private` schema (0012).
