-- =========================================================
-- 0012_move_rls_helpers_to_private：RLS 用の判定関数を public から private スキーマに移す
--   is_admin()・is_org_member(uuid)・is_org_owner(uuid)
--
-- ・なぜ移すか：public は API（PostgREST）に出ているので、public の関数は
--   POST /rest/v1/rpc/is_admin などで、だれでも名前で呼べる（authenticated は結果も見える）。
--   この 3 つはポリシーの中で使うだけで、アプリ（src/）は呼んでいない。is_org_owner はどのポリシーも
--   使っておらず、RPC で呼べるだけだった。API に出ない private に置けば、RPC は 404（PGRST202）になる
-- ・private は API に出さない（supabase/config.toml の [api] schemas・本番の Data API の Exposed schemas に
--   入れない）。入れると、この移動の意味がなくなる
--
-- ■ ポリシーは作り直さない
--   ポリシーの式は関数を名前ではなく OID で持っている。alter function … set schema は OID を変えないので、
--   16 件のポリシー（public の 14 件と storage.objects の 2 件）はそのまま private の関数を呼ぶ
--   （pg_policies の表示が is_admin() から private.is_admin() に変わるだけ）
--
-- ■ USAGE はどの role にも付けない
--   ・ポリシーは OID で関数を呼ぶので、スキーマの USAGE（名前を引くときの権限）が無くても動く。
--     要るのは関数の EXECUTE だけ（外すとポリシーの評価で 42501 になり、表もストレージも読めなくなる）
--   ・USAGE を付けないことで、SQL から名前で直接呼ぶ道もふさぐ
--     （select private.is_admin() は 42501「permission denied for schema private」）
--   ・ローカルの使い捨ての確認で、USAGE なしでも 4 人（管理者・A社オーナー・A社スタッフ・B社）の
--     9 つの表・ストレージの件数が移す前と同じだった（scripts/local-seed/reports/private-schema-probe.md）
--
-- ■ EXECUTE は authenticated だけ（明示で）
--   PUBLIC・anon は今も無いが、明示で revoke する。service_role は RLS を通らないので使わない（外す）
--
-- ■ FORCE RLS は入れない
--   関数の持ち主の postgres は rolbypassrls = true。FORCE をかけても、security definer の関数の中では
--   RLS を通らないので効かない（ローカルで、profiles に FORCE をかけても is_admin() の結果は同じだった）
--
-- ■ 0011 の default privileges は public だけ
--   private に関数を足すときは、0011 は効かない（組み込みの初期値で PUBLIC に EXECUTE が付く）。
--   関数ごとに revoke execute … from public, anon, service_role してから、呼ぶ role にだけ grant する
--
-- ■ 0012 の後の古い確認・戻し方
--   supabase/sql/ の 0005・0006・0009・0010 の verify / rollback は public.is_… を名前で書いている。
--   0012 の後に使うときは private. に読み替える
--
-- ■ 本番に当てる前に
--   0012_verify.sql の [PRE] を流す（1 行目の current_user が postgres・private が無いこと・
--   3 つの関数の proacl を控える）。当てた後に [POST] と [PROBE]。戻すときは 0012_rollback.sql
-- =========================================================

begin;

-- 持ち主は postgres（この文を流す role）
create schema if not exists private;

-- USAGE（と CREATE）はどの role にも付けない
revoke all on schema private from public, anon, authenticated, service_role;

-- OID は変わらないので、ポリシーはそのまま動く。security definer・search_path = ''・持ち主・proacl も付いてくる
alter function public.is_admin() set schema private;
alter function public.is_org_member(uuid) set schema private;
alter function public.is_org_owner(uuid) set schema private;

-- EXECUTE は authenticated だけ（ポリシーの評価に要る）
revoke execute on function private.is_admin()            from public, anon, service_role;
revoke execute on function private.is_org_member(uuid)   from public, anon, service_role;
revoke execute on function private.is_org_owner(uuid)    from public, anon, service_role;
grant  execute on function private.is_admin()            to authenticated;
grant  execute on function private.is_org_member(uuid)   to authenticated;
grant  execute on function private.is_org_owner(uuid)    to authenticated;

commit;
