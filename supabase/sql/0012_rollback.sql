-- =========================================================
-- 0012_rollback：migration 0012（RLS 用の関数を private スキーマに移す）を元に戻す
--
-- ■ ローカルと本番で、元の形が違う（かもしれない）ので、節が 2 つある
--   違いは 3 つの関数の proacl の service_role だけ：
--     [LOCAL]       authenticated・postgres・service_role に X（2026-12-05 に 0012_verify.sql の [PRE] 21〜23 で確認）
--                   service_role の X は migration に書いておらず、ローカルの初期の default privileges で付いたもの
--     [PRODUCTION]  authenticated・postgres だけの見込み（本番の初期の default privileges は「関数は postgres だけ」
--                   だったため）。**本番で 0012 を当てる前に、[PRE] の 21〜23 行で確かめること**。
--                   service_role=X があったら、[PRODUCTION] ではなく [LOCAL] を流す
--   0012 の後はどちらも同じ形（authenticated・postgres だけ）になるので、今の状態からは見分けられない。
--   流す節を、自分で選ぶ
--
-- ■ 流し方
--   - 0 の「止める文」があるので、ファイル全体を流すと最初で止まり、何も変わらない
--     （SQL Editor は 1 つの文がエラーになると、その後の文を流さない。
--      psql で流すときは -v ON_ERROR_STOP=1 を付ける）
--   - 流す節（begin から commit まで）だけを選んで実行する
--   - 各節の先頭の確認（postgres で動いているか・0012 が当たっているか）で止まったら、何も変わらない
--
-- ■ すること
--   - 3 つの関数を set schema public で戻す（OID は変わらないので、ポリシーは作り直さない）
--   - EXECUTE を元の形に戻す（PUBLIC・anon は無し、authenticated は有り、service_role は節による）
--   - private が空なら drop する（ほかのものが入っていたら残して notice を出す）。
--     0012 の前から private があった場合（[PRE] の 3 行目が exists）は、drop しないよう最後の do ブロックを外す
--
-- ■ このファイルがしないこと
--   - 表・ポリシー・ほかの関数には触らない（0012 も触っていない）
--   - supabase_migrations.schema_migrations（CLI の履歴）には触らない。
--     0012 を CLI（supabase migration up など）で当てた場合は、
--     `pnpm supabase migration repair 0012 --status reverted` で直す
--
-- ■ 実行した後に
--   - 0012_verify.sql の [PRE] を流して、0012 を当てる前に控えた [PRE] と同じ表示（全行）に戻ったことを確かめる
-- =========================================================


-- ---------------------------------------------------------
-- 0. 止める文：ファイル全体を流したときは、ここで止まる（何も変わらない）
-- ---------------------------------------------------------
do $$
begin
  raise exception '0012_rollback stopped: select the [LOCAL] or [PRODUCTION] section (begin ... commit) and run only that';
end
$$;


-- =========================================================
-- [LOCAL] ローカルの元の形に戻す（service_role にも EXECUTE）
-- =========================================================
begin;

-- 先に止める確認：ここで例外になれば、何も変わらずに全体が取り消される
do $$
begin
  if current_user <> 'postgres' then
    raise exception 'rollback stopped: current_user is % (must be postgres)', current_user;
  end if;

  if to_regprocedure('private.is_admin()') is null
     or to_regprocedure('private.is_org_member(uuid)') is null
     or to_regprocedure('private.is_org_owner(uuid)') is null
     or to_regprocedure('public.is_admin()') is not null
     or to_regprocedure('public.is_org_member(uuid)') is not null
     or to_regprocedure('public.is_org_owner(uuid)') is not null then
    raise exception 'rollback stopped: migration 0012 is not applied (the 3 functions are not all in private, or one is still in public)';
  end if;
end
$$;

alter function private.is_admin() set schema public;
alter function private.is_org_member(uuid) set schema public;
alter function private.is_org_owner(uuid) set schema public;

revoke execute on function public.is_admin()          from public, anon;
revoke execute on function public.is_org_member(uuid) from public, anon;
revoke execute on function public.is_org_owner(uuid)  from public, anon;
grant  execute on function public.is_admin()          to authenticated, service_role;
grant  execute on function public.is_org_member(uuid) to authenticated, service_role;
grant  execute on function public.is_org_owner(uuid)  to authenticated, service_role;

-- private が空なら drop（restrict。何か残っていたら drop せずに notice）
do $$
begin
  drop schema private;
exception when dependent_objects_still_exist then
  raise notice 'schema private is not empty; kept it';
end
$$;

commit;


-- =========================================================
-- [PRODUCTION] 本番の元の形に戻す（service_role には EXECUTE を付けない）
-- 先に、0012 を当てる前の [PRE] の 21〜23 行に service_role=X が無かったことを確かめる
-- =========================================================
begin;

-- 先に止める確認（[LOCAL] と同じ）
do $$
begin
  if current_user <> 'postgres' then
    raise exception 'rollback stopped: current_user is % (must be postgres)', current_user;
  end if;

  if to_regprocedure('private.is_admin()') is null
     or to_regprocedure('private.is_org_member(uuid)') is null
     or to_regprocedure('private.is_org_owner(uuid)') is null
     or to_regprocedure('public.is_admin()') is not null
     or to_regprocedure('public.is_org_member(uuid)') is not null
     or to_regprocedure('public.is_org_owner(uuid)') is not null then
    raise exception 'rollback stopped: migration 0012 is not applied (the 3 functions are not all in private, or one is still in public)';
  end if;
end
$$;

alter function private.is_admin() set schema public;
alter function private.is_org_member(uuid) set schema public;
alter function private.is_org_owner(uuid) set schema public;

revoke execute on function public.is_admin()          from public, anon, service_role;
revoke execute on function public.is_org_member(uuid) from public, anon, service_role;
revoke execute on function public.is_org_owner(uuid)  from public, anon, service_role;
grant  execute on function public.is_admin()          to authenticated;
grant  execute on function public.is_org_member(uuid) to authenticated;
grant  execute on function public.is_org_owner(uuid)  to authenticated;

do $$
begin
  drop schema private;
exception when dependent_objects_still_exist then
  raise notice 'schema private is not empty; kept it';
end
$$;

commit;
