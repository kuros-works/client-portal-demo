-- =========================================================
-- 0011_rollback：migration 0011（postgres が作るものの default privileges を閉じる）を元に戻す
-- postgres の default privileges を Supabase の初期設定（0010 の後と同じ）に戻す
--
-- ■ 注意：戻すと、これから postgres が public に作る表・シーケンス・関数に、また anon・authenticated の
--   全部の権限が自動で付き、関数は PUBLIC にも EXECUTE が付く。表を足す migration では、
--   今までどおり表ごと・関数ごとに revoke してから grant すること
--
-- ■ このファイルがしないこと
--   - 今ある表・シーケンス・関数の権限には触らない（0011 も触っていない）
--   - supabase_admin の分・public 以外のスキーマには触らない（0011 も触っていない）
--   - supabase_migrations.schema_migrations（CLI の履歴）には触らない。
--     0011 を CLI（supabase migration up / db push など）で当てた場合は、
--     `pnpm supabase migration repair 0011 --status reverted` で直す
--
-- ■ 実行した後に
--   - 0011_verify.sql の [PRE] を流して、元の初期設定に戻ったことを確認する
--     （ok が false の行が無く、指紋が 0011 を当てる前と同じなら合格。
--      期待値は 2026-12-04 のローカルの調査と同じ）
-- =========================================================

begin;


-- ---------------------------------------------------------
-- 0. 先に止める確認：ここで例外になれば、何も変わらずに全体が取り消される
--    postgres で動いていない、または 0011 が当たっていない（全スキーマ共通の関数の行が無い）なら止める
-- ---------------------------------------------------------
do $$
begin
  if current_user <> 'postgres' then
    raise exception 'rollback stopped: current_user is % (must be postgres)', current_user;
  end if;

  if not exists (
    select 1 from pg_default_acl d
    where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 0 and d.defaclobjtype = 'f'
  ) then
    raise exception 'rollback stopped: migration 0011 is not applied (no all-schemas function entry for postgres)';
  end if;
end
$$;


-- ---------------------------------------------------------
-- 1. 0011 の逆を、逆の順で行う
--    関数 (b) を戻すと、全スキーマ共通の行は組み込みの初期値と同じになるので、Postgres が行ごと消す
-- ---------------------------------------------------------
alter default privileges for role postgres
  grant execute on functions to public;

alter default privileges for role postgres in schema public
  grant execute on functions to anon, authenticated;

alter default privileges for role postgres in schema public
  grant all on sequences to anon, authenticated;

alter default privileges for role postgres in schema public
  grant truncate, references, trigger, maintain on tables to service_role;
alter default privileges for role postgres in schema public
  grant all on tables to anon, authenticated;


commit;
