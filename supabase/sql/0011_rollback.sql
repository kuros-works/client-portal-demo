-- =========================================================
-- 0011_rollback：migration 0011（postgres が作るものの default privileges を閉じる）を元に戻す
--
-- ■ ローカルと本番で、元の形（Supabase の初期設定）が違うので、節が 2 つある
--   0011 の後はどちらも同じ形（postgres の public の行に postgres 以外の grantee が無い）になるので、
--   今の状態からはどちらの環境かを見分けられない。流す節を、自分で選ぶ
--     [LOCAL]       ローカル（supabase start / db reset）の元の形に戻す
--                   表 anon・authenticated・service_role=arwdDxtm / シーケンス rwU / 関数 X
--     [PRODUCTION]  本番の元の形に戻す（2026-12-04 に SQL Editor で読んだ結果）
--                   表 anon・authenticated・service_role=Dxtm（TRUNCATE・REFERENCES・TRIGGER・MAINTAIN）だけ /
--                   シーケンスと関数は postgres だけ（3 つの role には何も付けない）
--
-- ■ 流し方
--   - 0 の「止める文」があるので、ファイル全体を流すと最初で止まり、何も変わらない
--     （SQL Editor は 1 つの文がエラーになると、その後の文を流さない。
--      psql で流すときは -v ON_ERROR_STOP=1 を付ける）
--   - 流す節（begin から commit まで）だけを選んで実行する
--   - 各節の先頭の確認（postgres で動いているか・0011 が当たっているか）で止まったら、何も変わらない
--
-- ■ 注意：戻すと、これから postgres が public に作る表（ローカルはシーケンス・関数も）に、
--   また anon・authenticated に権限が自動で付く。表を足す migration では、
--   今までどおり表ごと・関数ごとに revoke してから grant すること
--
-- ■ このファイルがしないこと
--   - 今ある表・シーケンス・関数の権限には触らない（0011 も触っていない）
--   - supabase_admin の分・public 以外のスキーマ・全スキーマ共通の行には触らない（0011 も触っていない）
--   - supabase_migrations.schema_migrations（CLI の履歴）には触らない。
--     0011 を CLI（supabase migration up など）で当てた場合は、
--     `pnpm supabase migration repair 0011 --status reverted` で直す
--
-- ■ 実行した後に
--   - 0011_verify.sql の [PRE] を流して、0011 を当てる前に控えた [PRE] と同じ表示（10〜13・指紋）に
--     戻ったことを確かめる
-- =========================================================


-- ---------------------------------------------------------
-- 0. 止める文：ファイル全体を流したときは、ここで止まる（何も変わらない）
-- ---------------------------------------------------------
do $$
begin
  raise exception '0011_rollback stopped: select the [LOCAL] or [PRODUCTION] section (begin ... commit) and run only that';
end
$$;


-- =========================================================
-- [LOCAL] ローカルの元の形に戻す
-- =========================================================
begin;

-- 先に止める確認：ここで例外になれば、何も変わらずに全体が取り消される
-- postgres で動いていない、または 0011 が当たっていない（postgres の public の行に 3 つの role が残っている・
-- 全スキーマ共通の行がある）なら止める
do $$
begin
  if current_user <> 'postgres' then
    raise exception 'rollback stopped: current_user is % (must be postgres)', current_user;
  end if;

  if exists (
    select 1
    from pg_default_acl d cross join lateral aclexplode(d.defaclacl) a
    where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace
      and d.defaclobjtype in ('r', 'S', 'f')
      and a.grantee in ('anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole)
  ) or exists (
    select 1 from pg_default_acl d where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 0
  ) then
    raise exception 'rollback stopped: migration 0011 is not applied (anon / authenticated / service_role still in the postgres rows of public, or an all-schemas row exists)';
  end if;
end
$$;

alter default privileges for role postgres in schema public
  grant execute on functions to anon, authenticated, service_role;

alter default privileges for role postgres in schema public
  grant all on sequences to anon, authenticated, service_role;

alter default privileges for role postgres in schema public
  grant all on tables to anon, authenticated, service_role;

commit;


-- =========================================================
-- [PRODUCTION] 本番の元の形に戻す
-- シーケンスと関数は、元から 3 つの role に何も付いていなかったので、戻すものは無い
-- =========================================================
begin;

-- 先に止める確認（[LOCAL] と同じ）
do $$
begin
  if current_user <> 'postgres' then
    raise exception 'rollback stopped: current_user is % (must be postgres)', current_user;
  end if;

  if exists (
    select 1
    from pg_default_acl d cross join lateral aclexplode(d.defaclacl) a
    where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace
      and d.defaclobjtype in ('r', 'S', 'f')
      and a.grantee in ('anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole)
  ) or exists (
    select 1 from pg_default_acl d where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 0
  ) then
    raise exception 'rollback stopped: migration 0011 is not applied (anon / authenticated / service_role still in the postgres rows of public, or an all-schemas row exists)';
  end if;
end
$$;

alter default privileges for role postgres in schema public
  grant truncate, references, trigger, maintain on tables to anon, authenticated, service_role;

commit;
