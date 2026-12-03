-- =========================================================
-- 0011_close_default_privileges：postgres が これから作る 表・シーケンス・関数の初期の権限
-- （default privileges）を閉じる
--
-- ・Supabase の初期設定では、postgres が public に作った表・シーケンス・関数に、
--   anon・authenticated・service_role の全部の権限が自動で付く（表は arwdDxtm、シーケンスは rwU、
--   関数は EXECUTE）。今までは表ごと・関数ごとに revoke してから grant して締めていた（0004〜0010）
-- ・0011 からは、postgres が public に作る新しい表・シーケンスには anon・authenticated の権限が付かず、
--   service_role の表は select / insert / update / delete だけ（TRUNCATE・REFERENCES・TRIGGER・
--   MAINTAIN は付かない）、新しい関数は anon・authenticated から呼べない
-- ・今ある表・シーケンス・関数の権限は変わらない。default privileges は、これから作るものにだけ効く
--   （今ある 10 表と関数の権限は 0004〜0010 のまま）
-- ・表ごと・関数ごとの revoke / grant は、これからも migration に書く（2 重の守り）
--
-- ■ なぜ FOR ROLE postgres が要るか
--   default privileges は「だれが作ったものに効くか」を持ち主の role ごとに持つ。FOR ROLE を省くと、
--   この文を実行した role の分だけが変わる。SQL Editor や CLI が別の role で動いていると、
--   postgres の分は開いたまま残るので、必ず FOR ROLE postgres と書く
--
-- ■ なぜ関数は schema なしの revoke も要るか（(b)）
--   関数の EXECUTE は、Postgres の組み込みの初期値で PUBLIC にも付く。PUBLIC は全 role を含むので、
--   (a) の in schema public で anon・authenticated から外しても、PUBLIC 経由で呼べてしまう
--   （ローカルの調査で確認：proacl が {=X/postgres,...} のまま、anon の has_function_privilege は true）。
--   PUBLIC の分は全スキーマ共通の行（schema なし）でしか外せないので、(b) を足す。
--   (b) の後は、postgres が作る関数は、どのスキーマでも PUBLIC に EXECUTE が付かない。
--   拡張（vector など）の関数は supabase_admin の持ち物なので、(b) は効かない（ローカルで確認済み）
--
-- ■ supabase_admin の分は変えられない
--   postgres は superuser でも supabase_admin のメンバーでもないので、
--   alter default privileges for role supabase_admin ... は 42501
--   「permission denied to change default privileges」で止まる（ローカルで確認済み）。
--   supabase_admin が作るものには、このファイルは効かない（表ごとの revoke と verify-rls で守る）
--
-- ■ 触らないもの
--   public 以外のスキーマ（storage など。Supabase が管理する）、supabase_admin の分
--
-- ■ 本番に当てる前に
--   SQL Editor が postgres で動くことを確かめる（0011_verify.sql の [PRE] の 1 行目：current_user）。
--   当てる前と後に supabase/sql/0011_verify.sql の [PRE] / [POST] / [PROBE] を流す。戻すときは 0011_rollback.sql
-- =========================================================

begin;

-- 表：anon・authenticated には何も付けない。service_role は select / insert / update / delete だけ
alter default privileges for role postgres in schema public
  revoke all on tables from anon, authenticated;
alter default privileges for role postgres in schema public
  revoke truncate, references, trigger, maintain on tables from service_role;

-- シーケンス（identity 列など）：anon・authenticated には何も付けない（service_role は insert に要るので残す）
alter default privileges for role postgres in schema public
  revoke all on sequences from anon, authenticated;

-- 関数 (a)：public の行から anon・authenticated の EXECUTE を外す
alter default privileges for role postgres in schema public
  revoke execute on functions from anon, authenticated;

-- 関数 (b)：全スキーマ共通の行で PUBLIC の EXECUTE を外す（(a) だけでは PUBLIC 経由で呼べるため）
alter default privileges for role postgres
  revoke execute on functions from public;

commit;
