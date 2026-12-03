-- =========================================================
-- 0011_verify：migration 0011（postgres が作るものの default privileges を閉じる）を
-- 当てる前と後の確認（ローカルでも本番でも同じファイルを使う）
--
-- ・[PRE] / [POST] / [DETAIL] は select だけ。書き込みは一切しない
-- ・[PROBE] だけは使い捨ての表・シーケンス・関数を作るが、最後に必ず例外で止めるので、
--   何も残らない（例外のメッセージに結果が出る。エラーとして表示されるのが正しい）
-- ・Supabase の SQL Editor は最後の文の結果しか表示しないので、
--   セクションごとに範囲を選んで実行する
--     [PRE]    0011 を当てる直前に流す（rollback の後にも流す）。今の状態を表示するだけ
--     [POST]   0011 を当てた直後に流す
--     [PROBE]  当てた後に流す（当てる前に流すと all_ok = false になるのが正しい）
--     [DETAIL] どこかが不合格だったときに、原因を探すために流す
-- ・結果の列：n（順番）/ check_name / actual（実際の値）/ expected（期待する値）/ ok
--     ok = true  … 合格
--     ok = false … 不合格（expected と actual を見比べる）
--     ok = null  … 表示だけの行（expected がかっこ書き。合否を出す行の expected はかっこで始めない）
-- ・default privileges の行は「grantee=権限の文字」を名前順に並べたもの（aclitem の / より前）。
--   文字は a=INSERT r=SELECT w=UPDATE d=DELETE D=TRUNCATE x=REFERENCES t=TRIGGER m=MAINTAIN
--   U=USAGE X=EXECUTE。PUBLIC は「PUBLIC=…」と書く。行が無いときは none
--
-- ■ ローカルと本番で、元の形（Supabase の初期設定）が違う（2026-12-04 に確認）
--   postgres の public の行：
--     ローカル：表 anon・authenticated・postgres・service_role=arwdDxtm / シーケンス 4 つとも rwU /
--               関数 4 つとも X
--     本番    ：表 anon・authenticated・service_role=Dxtm / シーケンスと関数は postgres だけ
--   どちらも全スキーマ共通の行は無い。
--   そのため [PRE] は合否を出さずに表示だけにした（current_user だけは合否を出す）。
--   [POST] と [PROBE] の期待値は、ローカルでも本番でも同じ終わりの形：
--     ・postgres の public の行（表・シーケンス・関数）に postgres 以外の grantee が無い
--       （postgres 自身の項目があるかどうかは環境で違ってよいので、見ない）
--     ・全スキーマ共通の行が無い（schema なしの revoke は 0011 に入れていない）
--     ・新しい表・シーケンスに anon・authenticated・service_role の権限が何も無い
--     ・新しい関数の proacl に 3 つの role が無く、PUBLIC の EXECUTE は残る（0011 の限界）
--
-- ・今ある表・列・関数の権限の指紋（md5）と、0011 が触らない pg_default_acl の行の指紋は、
--   PRE と POST で同じ check_name の行に出る。2 つの結果を並べて、actual が同じなら合格
-- ・MAINTAIN（m）は Postgres 17 から。本番が 17 であることが前提（0006 でも MAINTAIN を revoke している）
-- ・名前の並びは collate "C"（文字コード順）でそろえる
-- =========================================================


-- =========================================================
-- [PRE] 0011 を当てる直前に流す（0011_rollback.sql の後にも流す）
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

  -- 合格：postgres（SQL Editor が postgres で動く。0011 は FOR ROLE postgres なので、
  -- 当てる人も postgres であることを確かめてから当てる）
  select 1 as n,
    'current_user (must be postgres)'::text as check_name,
    current_user::text as actual,
    'postgres'::text as expected

  -- 表示：true のはず（0010 の形：client select own が project_files の storage_path を見る）
  union all
  select 2,
    'pre: 0010 applied (storage client select own checks project_files.storage_path)',
    (select (strpos(pol.qual, 'project_files') > 0 and strpos(pol.qual, 'storage_path') > 0)::text
     from pg_policies pol
     where pol.schemaname = 'storage' and pol.tablename = 'objects'
       and pol.policyname = 'project-files: client select own'),
    '(true のはず)'

  -- ---------------------------------------------------------
  -- postgres の default privileges（今の状態の表示。中身は [DETAIL] D1）
  -- ---------------------------------------------------------

  union all
  select 10,
    'default privileges: postgres / public / tables',
    (select coalesce(string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                order by split_part(a::text, '/', 1) collate "C"), 'none')
     from pg_default_acl d cross join lateral unnest(d.defaclacl) a
     where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace
       and d.defaclobjtype = 'r'),
    '(ローカル：anon・authenticated・postgres・service_role=arwdDxtm / 本番：anon・authenticated・service_role=Dxtm)'

  union all
  select 11,
    'default privileges: postgres / public / sequences',
    (select coalesce(string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                order by split_part(a::text, '/', 1) collate "C"), 'none')
     from pg_default_acl d cross join lateral unnest(d.defaclacl) a
     where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace
       and d.defaclobjtype = 'S'),
    '(ローカル：4 つとも rwU / 本番：postgres=rwU だけ)'

  union all
  select 12,
    'default privileges: postgres / public / functions',
    (select coalesce(string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                order by split_part(a::text, '/', 1) collate "C"), 'none')
     from pg_default_acl d cross join lateral unnest(d.defaclacl) a
     where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace
       and d.defaclobjtype = 'f'),
    '(ローカル：4 つとも X / 本番：postgres=X だけ)'

  union all
  select 13,
    'default privileges: postgres / all schemas (kind: grantees)',
    (select coalesce(string_agg(
       case d.defaclobjtype when 'r' then 'tables' when 'S' then 'sequences' when 'f' then 'functions'
            when 'T' then 'types' when 'n' then 'schemas' else d.defaclobjtype::text end
         || ': ' || (select string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                       order by split_part(a::text, '/', 1) collate "C")
                     from unnest(d.defaclacl) a),
       '; ' order by d.defaclobjtype::text collate "C"), 'none')
     from pg_default_acl d
     where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 0),
    '(ローカル・本番とも none)'

  -- ---------------------------------------------------------
  -- 件数と指紋（POST の同じ check_name の行と見比べる）
  -- ---------------------------------------------------------

  union all
  select 80, 'count: tables in public',
    (select count(*) from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r')::text,
    '(10 のはず)'

  -- public の表・シーケンス・ビューの権限（relacl）。0011 は今あるものを変えないので、PRE と同じなら合格
  union all
  select 81, 'fingerprint: public relations relacl',
    (select md5(coalesce(string_agg(c.relname || ':' || c.relkind::text || ':' || coalesce(c.relacl::text, '-'),
       ',' order by c.relname collate "C"), ''))
     from pg_class c
     where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')),
    '(PRE と POST で同じ)'

  -- public の列ごとの権限（attacl。projects の列ごとの insert / update など）
  union all
  select 82, 'fingerprint: public column acl (attacl)',
    (select md5(coalesce(string_agg(c.relname || '.' || a.attname || ':' || a.attacl::text,
       ',' order by c.relname collate "C", a.attname collate "C"), ''))
     from pg_attribute a join pg_class c on c.oid = a.attrelid
     where c.relnamespace = 'public'::regnamespace and a.attnum > 0 and not a.attisdropped
       and a.attacl is not null),
    '(PRE と POST で同じ)'

  -- public の関数の EXECUTE（proacl）
  union all
  select 83, 'fingerprint: public functions proacl',
    (select md5(coalesce(string_agg(p.oid::regprocedure::text || ':' || coalesce(p.proacl::text, '-'),
       ',' order by p.oid::regprocedure::text collate "C"), ''))
     from pg_proc p where p.pronamespace = 'public'::regnamespace),
    '(PRE と POST で同じ)'

  -- 0011 が触らない pg_default_acl の行（postgres の public と全スキーマ共通の行以外。
  -- extensions・storage・supabase_admin・supabase_auth_admin など）
  union all
  select 84, 'fingerprint: pg_default_acl rows outside 0011',
    (select md5(coalesce(string_agg(
       pg_get_userbyid(d.defaclrole) || '|' || coalesce(n.nspname, '-') || '|' || d.defaclobjtype::text
         || '|' || d.defaclacl::text,
       ',' order by pg_get_userbyid(d.defaclrole) collate "C", coalesce(n.nspname, '-') collate "C",
                    d.defaclobjtype::text collate "C"), ''))
     from pg_default_acl d left join pg_namespace n on n.oid = d.defaclnamespace
     where not (d.defaclrole = 'postgres'::regrole
                and (d.defaclnamespace = 'public'::regnamespace or d.defaclnamespace = 0))),
    '(PRE と POST で同じ)'

) c
order by c.n;


-- =========================================================
-- [POST] 0011 を当てた直後に流す（ローカルでも本番でも期待値は同じ）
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

  -- ---------------------------------------------------------
  -- postgres の default privileges（0011 の後。中身は [DETAIL] D1）
  -- 合格：postgres の public の行に、postgres 以外の grantee（anon・authenticated・service_role・PUBLIC など）が無い
  -- ---------------------------------------------------------

  union all
  select 10,
    'default privileges: postgres / public / tables (grantees other than postgres)',
    (select coalesce(string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                order by split_part(a::text, '/', 1) collate "C"), 'none')
     from pg_default_acl d cross join lateral unnest(d.defaclacl) a
     where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace
       and d.defaclobjtype = 'r' and split_part(a::text, '=', 1) <> 'postgres'),
    'none'

  union all
  select 11,
    'default privileges: postgres / public / sequences (grantees other than postgres)',
    (select coalesce(string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                order by split_part(a::text, '/', 1) collate "C"), 'none')
     from pg_default_acl d cross join lateral unnest(d.defaclacl) a
     where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace
       and d.defaclobjtype = 'S' and split_part(a::text, '=', 1) <> 'postgres'),
    'none'

  union all
  select 12,
    'default privileges: postgres / public / functions (grantees other than postgres)',
    (select coalesce(string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                order by split_part(a::text, '/', 1) collate "C"), 'none')
     from pg_default_acl d cross join lateral unnest(d.defaclacl) a
     where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace
       and d.defaclobjtype = 'f' and split_part(a::text, '=', 1) <> 'postgres'),
    'none'

  -- 合格：none（0011 は全スキーマ共通の行を作らない。schema なしの revoke を入れていないことの確認）
  union all
  select 13,
    'default privileges: postgres / all schemas (kind: grantees)',
    (select coalesce(string_agg(
       case d.defaclobjtype when 'r' then 'tables' when 'S' then 'sequences' when 'f' then 'functions'
            when 'T' then 'types' when 'n' then 'schemas' else d.defaclobjtype::text end
         || ': ' || (select string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                       order by split_part(a::text, '/', 1) collate "C")
                     from unnest(d.defaclacl) a),
       '; ' order by d.defaclobjtype::text collate "C"), 'none')
     from pg_default_acl d
     where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 0),
    'none'

  -- 表示：行の全体（postgres 自身の項目があるかは環境で違ってよい。ローカルは postgres=… の 1 つが残る）
  union all
  select 20,
    'default privileges: postgres / public (kind: all grantees)',
    (select coalesce(string_agg(
       case d.defaclobjtype when 'r' then 'tables' when 'S' then 'sequences' when 'f' then 'functions'
            else d.defaclobjtype::text end
         || ': ' || (select string_agg(regexp_replace(split_part(a::text, '/', 1), '^=', 'PUBLIC='), ', '
                                       order by split_part(a::text, '/', 1) collate "C")
                     from unnest(d.defaclacl) a),
       '; ' order by d.defaclobjtype::text collate "C"), 'none')
     from pg_default_acl d
     where d.defaclrole = 'postgres'::regrole and d.defaclnamespace = 'public'::regnamespace),
    '(postgres の項目だけ。または none)'

  -- ---------------------------------------------------------
  -- 件数と指紋（PRE の同じ check_name の行と見比べる）
  -- ---------------------------------------------------------

  union all
  select 80, 'count: tables in public',
    (select count(*) from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r')::text,
    '10'

  union all
  select 81, 'fingerprint: public relations relacl',
    (select md5(coalesce(string_agg(c.relname || ':' || c.relkind::text || ':' || coalesce(c.relacl::text, '-'),
       ',' order by c.relname collate "C"), ''))
     from pg_class c
     where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')),
    '(PRE と POST で同じ)'

  union all
  select 82, 'fingerprint: public column acl (attacl)',
    (select md5(coalesce(string_agg(c.relname || '.' || a.attname || ':' || a.attacl::text,
       ',' order by c.relname collate "C", a.attname collate "C"), ''))
     from pg_attribute a join pg_class c on c.oid = a.attrelid
     where c.relnamespace = 'public'::regnamespace and a.attnum > 0 and not a.attisdropped
       and a.attacl is not null),
    '(PRE と POST で同じ)'

  union all
  select 83, 'fingerprint: public functions proacl',
    (select md5(coalesce(string_agg(p.oid::regprocedure::text || ':' || coalesce(p.proacl::text, '-'),
       ',' order by p.oid::regprocedure::text collate "C"), ''))
     from pg_proc p where p.pronamespace = 'public'::regnamespace),
    '(PRE と POST で同じ)'

  union all
  select 84, 'fingerprint: pg_default_acl rows outside 0011',
    (select md5(coalesce(string_agg(
       pg_get_userbyid(d.defaclrole) || '|' || coalesce(n.nspname, '-') || '|' || d.defaclobjtype::text
         || '|' || d.defaclacl::text,
       ',' order by pg_get_userbyid(d.defaclrole) collate "C", coalesce(n.nspname, '-') collate "C",
                    d.defaclobjtype::text collate "C"), ''))
     from pg_default_acl d left join pg_namespace n on n.oid = d.defaclnamespace
     where not (d.defaclrole = 'postgres'::regrole
                and (d.defaclnamespace = 'public'::regnamespace or d.defaclnamespace = 0))),
    '(PRE と POST で同じ)'

) c
order by c.n;


-- =========================================================
-- [PROBE] 0011 を当てた後に流す：使い捨ての表・identity シーケンス・関数を作って、実際に付く権限を見る
-- ・最後に必ず raise exception で止めるので、作ったものは全部取り消される（エラー表示になるのが正しい）
-- ・メッセージの 1 行目が「[PROBE] all_ok = true」なら合格。2 行目からは n | check | actual | expected | ok
-- ・1 行目が [PROBE] で始まらないエラーは、途中で本当に失敗したもの（それでも何も残らない）
-- ・期待値はローカルでも本番でも同じ：
--     表・シーケンス：anon・authenticated・service_role の実際の権限（has_*_privilege）が none
--     関数：proacl に 3 つの role の項目が none、PUBLIC は EXECUTE（0011 の限界。PUBLIC 経由では呼べる）
-- ・当てる前に流すと all_ok = false になる（ローカルは表・シーケンス・関数、本番は表が不合格）
-- =========================================================
do $$
declare
  seq regclass;
  r record;
  lines text[] := '{}';
  all_ok boolean := true;
begin
  if current_user <> 'postgres' then
    raise exception '[PROBE] stopped: current_user is % (must be postgres)', current_user;
  end if;

  create table public._verify_0011_t (id int);
  create table public._verify_0011_s (id int generated always as identity);
  create function public._verify_0011_f() returns int language sql as 'select 1';
  seq := pg_get_serial_sequence('public._verify_0011_s', 'id')::regclass;

  for r in
    select row_number() over (order by k.ord, g.ord) as n,
           k.kind || ': ' || g.role as check_name,
           x.actual,
           case when k.kind = 'function' and g.role = 'PUBLIC' then 'EXECUTE' else 'none' end as expected
    from (values (1, 'table'), (2, 'sequence'), (3, 'function')) as k(ord, kind)
    join (values (1, 'anon'), (2, 'authenticated'), (3, 'service_role'), (4, 'PUBLIC')) as g(ord, role)
      on k.kind = 'function' or g.role <> 'PUBLIC'  -- PUBLIC の行は関数だけ
    cross join lateral (
      select case
        when k.kind = 'function' then
          -- 関数：proacl に明示で付いた項目（PUBLIC 経由では 3 つの role とも呼べるので、項目そのものを見る）
          (select coalesce(string_agg(e.privilege_type, ',' order by e.privilege_type collate "C"), 'none')
           from pg_proc pr
           cross join lateral aclexplode(coalesce(pr.proacl, acldefault('f', pr.proowner))) e
           where pr.oid = 'public._verify_0011_f()'::regprocedure
             and e.grantee = case when g.role = 'PUBLIC' then 0::oid
                                  else (select ro.oid from pg_roles ro where ro.rolname = g.role) end)
        else
          -- 表・シーケンス：実際の権限（PUBLIC 経由も含む）
          (select coalesce(string_agg(p.priv, ',' order by p.priv collate "C"), 'none')
           from unnest(case k.kind
                         when 'table' then array['SELECT', 'INSERT', 'UPDATE', 'DELETE',
                                                 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN']
                         else array['USAGE', 'SELECT', 'UPDATE'] end) as p(priv)
           where case k.kind
                   when 'table' then has_table_privilege(g.role::name, 'public._verify_0011_t'::regclass, p.priv)
                   else has_sequence_privilege(g.role::name, seq, p.priv) end)
      end as actual
    ) as x
  loop
    lines := lines || format('%s | %s | %s | %s | %s', r.n, r.check_name, r.actual, r.expected,
                             r.actual = r.expected);
    all_ok := all_ok and r.actual = r.expected;
  end loop;

  raise exception '%', format(E'[PROBE] all_ok = %s (everything was rolled back)\n%s',
                              all_ok, array_to_string(lines, E'\n'));
end
$$;


-- =========================================================
-- [DETAIL] 不合格の行があったときに、1 つずつ選んで流す
-- =========================================================

-- D1（10〜20 用）：postgres の default privileges の全部（スキーマ・種類・相手ごと）
-- schema が「(all schemas)」の行は全スキーマ共通（0011 の前も後も無いのが正しい）
select coalesce(n.nspname, '(all schemas)') as schema,
       case d.defaclobjtype when 'r' then 'table' when 'S' then 'sequence' when 'f' then 'function'
            when 'T' then 'type' when 'n' then 'schema' else d.defaclobjtype::text end as kind,
       case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
       string_agg(a.privilege_type || case when a.is_grantable then '*' else '' end, ', '
                  order by a.privilege_type collate "C") as privileges
from pg_default_acl d
left join pg_namespace n on n.oid = d.defaclnamespace
cross join lateral aclexplode(d.defaclacl) a
where d.defaclrole = 'postgres'::regrole
group by 1, 2, 3
order by 1 collate "C", 2 collate "C", 3 collate "C";

-- D2（81〜83 用）：public の表・関数の権限の全文
select c.relname, c.relkind, c.relacl::text
from pg_class c
where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')
order by c.relname collate "C";
