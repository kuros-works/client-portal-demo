-- =========================================================
-- 0012_verify：migration 0012（RLS 用の関数を private スキーマに移す）を
-- 当てる前と後の確認（ローカルでも本番でも同じファイルを使う）
--
-- ・[PRE] / [POST] / [DETAIL] は select だけ。書き込みは一切しない
-- ・[PROBE] は authenticated・anon になって関数を呼んでみるが、最後に必ず例外で止めるので、
--   何も残らない（例外のメッセージに結果が出る。エラーとして表示されるのが正しい）
-- ・Supabase の SQL Editor は最後の文の結果しか表示しないので、
--   セクションごとに範囲を選んで実行する
--     [PRE]    0012 を当てる直前に流す（rollback の後にも流す）。今の状態を表示するだけ
--     [POST]   0012 を当てた直後に流す
--     [PROBE]  当てた後に流す（当てる前に流すと all_ok = false になるのが正しい）
--     [DETAIL] どこかが不合格だったときに、原因を探すために流す
-- ・結果の列：n（順番）/ check_name / actual（実際の値）/ expected（期待する値）/ ok
--     ok = true  … 合格
--     ok = false … 不合格（expected と actual を見比べる）
--     ok = null  … 表示だけの行（expected がかっこ書き。合否を出す行の expected はかっこで始めない）
-- ・権限の行は「grantee=権限の文字」を名前順に並べたもの（aclitem の / より前）。
--   X=EXECUTE U=USAGE C=CREATE。PUBLIC は「PUBLIC=…」と書く。項目が無いときは none
--
-- ■ [PRE] は合否を出さない（current_user だけ合否を出す）
--   本番とローカルで元の形が違うかもしれないため。分かっている違い：
--     3 つの関数の proacl … ローカルは authenticated・postgres・service_role に X。
--     service_role の X は migration に書いておらず、ローカルの初期の default privileges
--     （関数を 3 つの role に付ける）で付いたもの。本番の初期の default privileges は「関数は postgres だけ」
--     （2026-12-04 に確認）なので、本番は authenticated・postgres だけの見込み。PRE の 21〜23 行で確かめる
--     （0012_rollback.sql の [LOCAL] / [PRODUCTION] の違いはここだけ）
--   [POST] と [PROBE] の期待値は、ローカルでも本番でも同じ終わりの形
--
-- ・件数と指紋は、PRE と POST で同じ check_name の行に出る。2 つの結果を並べて、actual が同じなら合格
--   ポリシーの指紋（82）は、式の表示から「private.」を取り除いてから取る
--   （0012 で変わるのは、式の表示の関数名にスキーマが付くことだけなので）
-- ・名前の並びは collate "C"（文字コード順）でそろえる
-- =========================================================


-- =========================================================
-- [PRE] 0012 を当てる直前に流す（0012_rollback.sql の後にも流す）
-- 合格の条件：1 行目（current_user）の ok が true であること。
-- ほかの行は表示だけ。スクリーンショットなどで控えて、POST・rollback の後と見比べる
-- =========================================================
select
  c.n,
  c.check_name,
  c.actual,
  c.expected,
  case when c.expected like '(%' then null
       else c.actual is not distinct from c.expected
  end as ok
from (

  -- 合格：postgres（関数の持ち主が postgres なので、移すのも postgres で行う）
  select 1 as n,
    'current_user (must be postgres)'::text as check_name,
    current_user::text as actual,
    'postgres'::text as expected

  -- 表示：0011 が当たっている（postgres の public の関数の行に postgres 以外の grantee が無い）
  union all
  select 2,
    'pre: 0011 applied (no grantee other than postgres in postgres/public/functions default acl)',
    (not exists (
       select 1 from pg_default_acl d cross join lateral aclexplode(d.defaclacl) a
       where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace
         and d.defaclobjtype = 'f' and a.grantee <> 'postgres'::regrole))::text,
    '(true のはず)'

  -- 表示：private スキーマがあるか（無いのが前提。あれば rollback で drop しない）
  union all
  select 3,
    'pre: schema private',
    coalesce((select 'exists (owner=' || pg_get_userbyid(n.nspowner) || ', acl=' || coalesce(n.nspacl::text, 'null') || ')'
              from pg_namespace n where n.nspname = 'private'), 'does not exist'),
    '(does not exist のはず)'

  -- 表示：3 つの関数がどのスキーマにあるか
  union all
  select 10 + k.ord,
    'pre: schema of ' || k.fn,
    coalesce((select string_agg(n.nspname, ', ' order by n.nspname collate "C")
              from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where p.proname = k.fn), 'none'),
    '(public のはず)'
  from (values (1, 'is_admin'), (2, 'is_org_member'), (3, 'is_org_owner')) as k(ord, fn)

  -- 表示：3 つの関数の proacl（rollback で戻す形。上の「[PRE] は合否を出さない」を参照）
  union all
  select 20 + k.ord,
    'pre: proacl of public.' || k.sig,
    (select coalesce(string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                order by split_part(a::text, '/', 1) collate "C"), 'none')
     from pg_proc p cross join lateral unnest(coalesce(p.proacl, acldefault('f', p.proowner))) a
     where p.oid = to_regprocedure('public.' || k.sig)),
    '(ローカル：authenticated=X, postgres=X, service_role=X / 本番：authenticated=X, postgres=X の見込み)'
  from (values (1, 'is_admin()'), (2, 'is_org_member(uuid)'), (3, 'is_org_owner(uuid)')) as k(ord, sig)

  -- 表示：3 つの関数の持ち主・security definer・search_path
  union all
  select 30 + k.ord,
    'pre: attributes of public.' || k.sig,
    (select 'owner=' || pg_get_userbyid(p.proowner) || ' secdef=' || p.prosecdef::text
              || ' config=' || coalesce(p.proconfig::text, 'null')
     from pg_proc p where p.oid = to_regprocedure('public.' || k.sig)),
    '(owner=postgres secdef=true config={"search_path=\"\""} のはず)'
  from (values (1, 'is_admin()'), (2, 'is_org_member(uuid)'), (3, 'is_org_owner(uuid)')) as k(ord, sig)

  -- 表示：3 つの関数に依存するポリシーの数（関数の OID で数える）
  union all
  select 40,
    'policies depending on the 3 functions',
    (select count(distinct d.objid)::text from pg_depend d
     join pg_proc p on p.oid = d.refobjid
     where d.classid = 'pg_policy'::regclass and d.refclassid = 'pg_proc'::regclass
       and p.proname in ('is_admin', 'is_org_member', 'is_org_owner')),
    '(16 のはず)'

  -- ---------------------------------------------------------
  -- 件数と指紋（POST の同じ check_name の行と見比べる）
  -- ---------------------------------------------------------

  union all
  select 80, 'count: policies in public and storage',
    (select count(*) from pg_policies where schemaname in ('public', 'storage'))::text,
    '(PRE と POST で同じ)'

  -- public の表・シーケンス・ビューの権限（relacl）。0012 は表に触らないので、PRE と同じなら合格
  union all
  select 81, 'fingerprint: public relations relacl',
    (select md5(coalesce(string_agg(c.relname || ':' || c.relkind::text || ':' || coalesce(c.relacl::text, '-'),
       ',' order by c.relname collate "C"), ''))
     from pg_class c
     where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')),
    '(PRE と POST で同じ)'

  -- public・storage のポリシー（名前・コマンド・対象 role・式）。式の「private.」は取り除いて比べる
  union all
  select 82, 'fingerprint: policies in public and storage (private. removed)',
    (select md5(coalesce(string_agg(
       pol.schemaname || '.' || pol.tablename || '|' || pol.policyname || '|' || pol.cmd || '|'
         || pol.permissive || '|' || pol.roles::text || '|'
         || coalesce(replace(pol.qual, 'private.', ''), '-') || '|'
         || coalesce(replace(pol.with_check, 'private.', ''), '-'),
       ',' order by pol.schemaname collate "C", pol.tablename collate "C", pol.policyname collate "C"), ''))
     from pg_policies pol where pol.schemaname in ('public', 'storage')),
    '(PRE と POST で同じ)'

  -- public の列ごとの権限（attacl）
  union all
  select 83, 'fingerprint: public column acl (attacl)',
    (select md5(coalesce(string_agg(c.relname || '.' || a.attname || ':' || a.attacl::text,
       ',' order by c.relname collate "C", a.attname collate "C"), ''))
     from pg_attribute a join pg_class c on c.oid = a.attrelid
     where c.relnamespace = 'public'::regnamespace and a.attnum > 0 and not a.attisdropped
       and a.attacl is not null),
    '(PRE と POST で同じ)'

  -- public の関数の EXECUTE（proacl）。動かす 3 つは除く
  union all
  select 84, 'fingerprint: public functions proacl (except the 3 moved)',
    (select md5(coalesce(string_agg(p.oid::regprocedure::text || ':' || coalesce(p.proacl::text, '-'),
       ',' order by p.oid::regprocedure::text collate "C"), ''))
     from pg_proc p where p.pronamespace = 'public'::regnamespace
       and p.proname not in ('is_admin', 'is_org_member', 'is_org_owner')),
    '(PRE と POST で同じ)'

  -- RLS の有効・FORCE の状態（0012 は FORCE を入れない）
  union all
  select 85, 'fingerprint: public tables relrowsecurity / relforcerowsecurity',
    (select md5(coalesce(string_agg(c.relname || ':' || c.relrowsecurity::text || ':' || c.relforcerowsecurity::text,
       ',' order by c.relname collate "C"), ''))
     from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'),
    '(PRE と POST で同じ)'

) c
order by c.n;


-- =========================================================
-- [POST] 0012 を当てた直後に流す（ローカルでも本番でも期待値は同じ）
-- 合格の条件：ok が false の行が 1 つもなく、指紋の行が PRE と同じこと。続けて [PROBE] も流す
-- =========================================================
select
  c.n,
  c.check_name,
  c.actual,
  c.expected,
  case when c.expected like '(%' then null
       else c.actual is not distinct from c.expected
  end as ok
from (

  select 1 as n,
    'current_user (must be postgres)'::text as check_name,
    current_user::text as actual,
    'postgres'::text as expected

  -- 3 つが private にあり、public には無い
  union all
  select 10 + k.ord,
    'schema of ' || k.fn || ' (all overloads)',
    coalesce((select string_agg(n.nspname, ', ' order by n.nspname collate "C")
              from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where p.proname = k.fn), 'none'),
    'private'
  from (values (1, 'is_admin'), (2, 'is_org_member'), (3, 'is_org_owner')) as k(ord, fn)

  -- private の持ち主と権限：持ち主は postgres、nspacl に postgres 以外（PUBLIC・anon・authenticated・
  -- service_role など）が無い
  union all
  select 20, 'schema private: owner',
    coalesce((select pg_get_userbyid(n.nspowner)::text from pg_namespace n where n.nspname = 'private'), 'does not exist'),
    'postgres'

  union all
  select 21, 'schema private: grantees other than postgres',
    (select coalesce(string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                order by split_part(a::text, '/', 1) collate "C"), 'none')
     from pg_namespace n cross join lateral unnest(coalesce(n.nspacl, acldefault('n', n.nspowner))) a
     where n.nspname = 'private' and split_part(a::text, '=', 1) <> 'postgres'),
    'none'

  -- 念のため：実際に USAGE があるか（PUBLIC 経由も含む）
  union all
  select 22, 'schema private: USAGE for anon / authenticated / service_role',
    (select string_agg(r || '=' || has_schema_privilege(r, 'private', 'USAGE')::text, ', ' order by r collate "C")
     from unnest(array['anon', 'authenticated', 'service_role']) r),
    'anon=false, authenticated=false, service_role=false'

  -- private に置くのは 3 つの関数だけ（表・ビュー・シーケンス・ほかの関数が無い）
  union all
  select 23, 'schema private: objects (functions / relations)',
    (select count(*) from pg_proc p where p.pronamespace = 'private'::regnamespace)::text || ' / '
      || (select count(*) from pg_class c where c.relnamespace = 'private'::regnamespace)::text,
    '3 / 0'

  -- proacl：postgres と authenticated だけ
  union all
  select 30 + k.ord,
    'proacl of private.' || k.sig,
    (select coalesce(string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                order by split_part(a::text, '/', 1) collate "C"), 'none')
     from pg_proc p cross join lateral unnest(coalesce(p.proacl, acldefault('f', p.proowner))) a
     where p.oid = to_regprocedure('private.' || k.sig)),
    'authenticated=X, postgres=X'
  from (values (1, 'is_admin()'), (2, 'is_org_member(uuid)'), (3, 'is_org_owner(uuid)')) as k(ord, sig)

  -- 持ち主・security definer・search_path が保たれている
  union all
  select 40 + k.ord,
    'attributes of private.' || k.sig,
    (select 'owner=' || pg_get_userbyid(p.proowner) || ' secdef=' || p.prosecdef::text
              || ' config=' || coalesce(p.proconfig::text, 'null')
     from pg_proc p where p.oid = to_regprocedure('private.' || k.sig)),
    'owner=postgres secdef=true config={"search_path=\"\""}'
  from (values (1, 'is_admin()'), (2, 'is_org_member(uuid)'), (3, 'is_org_owner(uuid)')) as k(ord, sig)

  -- ポリシー：16 件が private の関数を指す（OID で数える）。public の同名の関数を指すものは 0
  union all
  select 50, 'policies depending on private.is_admin / is_org_member / is_org_owner',
    (select count(distinct d.objid)::text from pg_depend d
     join pg_proc p on p.oid = d.refobjid
     where d.classid = 'pg_policy'::regclass and d.refclassid = 'pg_proc'::regclass
       and p.pronamespace = 'private'::regnamespace),
    '16'

  union all
  select 51, 'policies in public / storage whose expression shows private.',
    (select count(*) from pg_policies pol
     where pol.schemaname in ('public', 'storage')
       and (strpos(coalesce(pol.qual, ''), 'private.') > 0 or strpos(coalesce(pol.with_check, ''), 'private.') > 0))::text,
    '16'

  -- ---------------------------------------------------------
  -- 件数と指紋（PRE の同じ check_name の行と見比べる）
  -- ---------------------------------------------------------

  union all
  select 80, 'count: policies in public and storage',
    (select count(*) from pg_policies where schemaname in ('public', 'storage'))::text,
    '(PRE と POST で同じ)'

  union all
  select 81, 'fingerprint: public relations relacl',
    (select md5(coalesce(string_agg(c.relname || ':' || c.relkind::text || ':' || coalesce(c.relacl::text, '-'),
       ',' order by c.relname collate "C"), ''))
     from pg_class c
     where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')),
    '(PRE と POST で同じ)'

  union all
  select 82, 'fingerprint: policies in public and storage (private. removed)',
    (select md5(coalesce(string_agg(
       pol.schemaname || '.' || pol.tablename || '|' || pol.policyname || '|' || pol.cmd || '|'
         || pol.permissive || '|' || pol.roles::text || '|'
         || coalesce(replace(pol.qual, 'private.', ''), '-') || '|'
         || coalesce(replace(pol.with_check, 'private.', ''), '-'),
       ',' order by pol.schemaname collate "C", pol.tablename collate "C", pol.policyname collate "C"), ''))
     from pg_policies pol where pol.schemaname in ('public', 'storage')),
    '(PRE と POST で同じ)'

  union all
  select 83, 'fingerprint: public column acl (attacl)',
    (select md5(coalesce(string_agg(c.relname || '.' || a.attname || ':' || a.attacl::text,
       ',' order by c.relname collate "C", a.attname collate "C"), ''))
     from pg_attribute a join pg_class c on c.oid = a.attrelid
     where c.relnamespace = 'public'::regnamespace and a.attnum > 0 and not a.attisdropped
       and a.attacl is not null),
    '(PRE と POST で同じ)'

  union all
  select 84, 'fingerprint: public functions proacl (except the 3 moved)',
    (select md5(coalesce(string_agg(p.oid::regprocedure::text || ':' || coalesce(p.proacl::text, '-'),
       ',' order by p.oid::regprocedure::text collate "C"), ''))
     from pg_proc p where p.pronamespace = 'public'::regnamespace
       and p.proname not in ('is_admin', 'is_org_member', 'is_org_owner')),
    '(PRE と POST で同じ)'

  union all
  select 85, 'fingerprint: public tables relrowsecurity / relforcerowsecurity',
    (select md5(coalesce(string_agg(c.relname || ':' || c.relrowsecurity::text || ':' || c.relforcerowsecurity::text,
       ',' order by c.relname collate "C"), ''))
     from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'),
    '(PRE と POST で同じ)'

) c
order by c.n;


-- =========================================================
-- [PROBE] 0012 を当てた後に流す：authenticated・anon になって、名前で呼べないこと・ポリシーは動くことを見る
-- ・最後に必ず raise exception で止めるので、何も残らない（エラー表示になるのが正しい）
-- ・メッセージの 1 行目が「[PROBE] all_ok = true」なら合格。2 行目からは n | check | actual | expected | ok
-- ・1 行目が [PROBE] で始まらないエラーは、途中で本当に失敗したもの（それでも何も残らない）
-- ・ログインしているふりは request.jwt.claims の sub に、どのユーザーでもない固定の UUID を入れる
--   （本番の利用者のデータは読まない。件数は見ずに、エラーにならないことだけを見る）
-- ・当てる前に流すと all_ok = false になる（private が無いので 3F000、public の関数は呼べる）
-- =========================================================
do $$
declare
  lines text[] := '{}';
  all_ok boolean := true;
  r record;
  actual text;
begin
  if current_user <> 'postgres' then
    raise exception '[PROBE] stopped: current_user is % (must be postgres)', current_user;
  end if;

  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-0000-0000-00000000f012","role":"authenticated"}', true);

  for r in
    select * from (values
      -- 名前で直接呼ぶ：USAGE が無いので 42501
      (1, 'authenticated', 'select private.is_admin()', '42501 permission denied for schema private'),
      (2, 'authenticated', 'select private.is_org_member(null::uuid)', '42501 permission denied for schema private'),
      (3, 'authenticated', 'select private.is_org_owner(null::uuid)', '42501 permission denied for schema private'),
      (4, 'anon', 'select private.is_admin()', '42501 permission denied for schema private'),
      -- public からは消えている
      (5, 'authenticated', 'select public.is_admin()', '42883'),
      (6, 'authenticated', 'select public.is_org_member(null::uuid)', '42883'),
      -- ポリシーは OID で呼ぶので USAGE なしで動く（件数は見ない。エラーにならないこと）
      (7, 'authenticated', 'select count(*) from public.projects', 'ok'),
      (8, 'authenticated', 'select count(*) from public.profiles', 'ok'),
      (9, 'authenticated', 'select count(*) from public.project_chunks', 'ok'),
      (10, 'authenticated', 'select count(*) from storage.objects', 'ok')
    ) as t(n, role_name, sql, expected)
    order by n
  loop
    begin
      execute format('set local role %I', r.role_name);
      execute r.sql;
      actual := 'ok';
    exception when others then
      actual := sqlstate || case when sqlstate = '42501' then ' ' || sqlerrm else '' end;
    end;
    reset role;
    lines := lines || format('%s | %s: %s | %s | %s | %s', r.n, r.role_name, r.sql, actual, r.expected,
                             (actual = r.expected)::text);
    all_ok := all_ok and actual = r.expected;
  end loop;

  raise exception '%', format(E'[PROBE] all_ok = %s (everything was rolled back)\n%s',
                              all_ok::text, array_to_string(lines, E'\n'));
end
$$;


-- =========================================================
-- [DETAIL] 不合格の行があったときに、1 つずつ選んで流す
-- =========================================================

-- D1（10〜45 用）：3 つの関数の場所・持ち主・属性・proacl
select p.oid::regprocedure::text as signature, n.nspname as schema,
       pg_get_userbyid(p.proowner) as owner, p.prosecdef, p.proconfig::text, p.proacl::text
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where p.proname in ('is_admin', 'is_org_member', 'is_org_owner')
order by 1 collate "C";

-- D2（50・51・82 用）：public・storage のポリシーの式の全文
select pol.schemaname, pol.tablename, pol.policyname, pol.cmd, pol.roles::text, pol.qual, pol.with_check
from pg_policies pol
where pol.schemaname in ('public', 'storage')
order by 1 collate "C", 2 collate "C", 3 collate "C";
