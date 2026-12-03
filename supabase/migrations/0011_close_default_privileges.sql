-- =========================================================
-- 0011_close_default_privileges：postgres が public に これから作る 表・シーケンス・関数の初期の権限
-- （default privileges）を閉じる
--
-- ・0011 の後は、ローカルでも本番でも同じ終わりの形になる：
--   postgres の public の行（表・シーケンス・関数）に、anon・authenticated・service_role が 1 つも無い
--   → postgres が public に作る新しい表・シーケンスには、3 つの role の権限が何も付かない。
--     新しい関数にも 3 つの role の EXECUTE は明示では付かない（PUBLIC の分は残る：下の「限界」）
-- ・今ある表・シーケンス・関数の権限は変わらない。default privileges は、これから作るものにだけ効く
--   （今ある 10 表と関数の権限は 0004〜0010 のまま）
-- ・表ごと・関数ごとの revoke / grant は、これからも migration に書く（2 重の守り）。
--   service_role にも何も付かないので、新しい表・identity のシーケンスは、使う分を表ごとに grant する
--
-- ■ ローカルと本番で、元の形（Supabase の初期設定）が違う
--   postgres の public の行（2026-12-04 に確認。本番は SQL Editor で読むだけ）：
--     ローカル：表は anon・authenticated・service_role に arwdDxtm（全部）、シーケンスは rwU、関数は EXECUTE
--     本番    ：表は 3 つとも Dxtm（TRUNCATE・REFERENCES・TRIGGER・MAINTAIN）だけ、
--               シーケンスと関数は postgres だけ
--   どちらも全スキーマ共通の行（schema なし）は無い。そのため revoke は 3 つの role から all を外す形にして、
--   どちらから当てても同じ終わりの形になるようにした（無い権限の revoke は何もしないだけで、エラーにならない）
--
-- ■ なぜ FOR ROLE postgres が要るか
--   default privileges は「だれが作ったものに効くか」を持ち主の role ごとに持つ。FOR ROLE を省くと、
--   この文を実行した role の分だけが変わる。SQL Editor や CLI が別の role で動いていると、
--   postgres の分は開いたまま残るので、必ず FOR ROLE postgres と書く
--
-- ■ 限界：関数の PUBLIC の EXECUTE は残す
--   関数の EXECUTE は、Postgres の組み込みの初期値で PUBLIC にも付く。PUBLIC は全 role を含むので、
--   in schema public で 3 つの role から外しても、新しい関数は PUBLIC 経由で anon・authenticated から呼べる
--   （proacl は {=X/postgres,postgres=X/postgres}）。新しい関数は、これまでどおり関数ごとに
--   `revoke execute ... from public, anon, ...` してから、呼ぶ role にだけ grant する
--
--   PUBLIC の分は全スキーマ共通の行（schema なしの `revoke execute on functions from public`）でしか
--   外せないが、それは入れない。理由：本番では postgres が拡張（pg_stat_statements・pgcrypto・uuid-ossp）の
--   持ち主で、extensions スキーマに postgres の行が無い。全スキーマ共通で PUBLIC を外すと、
--   将来 postgres が入れる拡張の関数にも EXECUTE が付かず、アプリ（authenticated など）から
--   呼べなくなるおそれがある（ローカルでは拡張は supabase_admin の持ち物なので、この違いは見えなかった）
--
-- ■ supabase_admin の分は変えられない
--   postgres は superuser でも supabase_admin のメンバーでもないので、
--   alter default privileges for role supabase_admin ... は 42501
--   「permission denied to change default privileges」で止まる（ローカルで確認済み）。
--   supabase_admin が作るものには、このファイルは効かない（表ごとの revoke と verify-rls で守る）
--
-- ■ 触らないもの
--   public 以外のスキーマ（storage・extensions など）、全スキーマ共通の行、supabase_admin の分
--
-- ■ 本番に当てる前に
--   SQL Editor が postgres で動くことを確かめる（0011_verify.sql の [PRE] の 1 行目：current_user）。
--   当てる前と後に supabase/sql/0011_verify.sql の [PRE] / [POST] / [PROBE] を流す。
--   戻すときは 0011_rollback.sql の [PRODUCTION]（ローカルは [LOCAL]）
-- =========================================================

begin;

-- 表：anon・authenticated・service_role には何も付けない
alter default privileges for role postgres in schema public
  revoke all on tables from anon, authenticated, service_role;

-- シーケンス（identity 列など）：anon・authenticated・service_role には何も付けない
alter default privileges for role postgres in schema public
  revoke all on sequences from anon, authenticated, service_role;

-- 関数：public の行から anon・authenticated・service_role の EXECUTE を外す
-- （PUBLIC の EXECUTE は組み込みの初期値で残る。上の「限界」を参照）
alter default privileges for role postgres in schema public
  revoke execute on functions from anon, authenticated, service_role;

commit;
