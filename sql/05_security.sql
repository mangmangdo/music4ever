-- =====================================================================
-- 보안 — 브라우저(anon/authenticated)에서는 아무것도 직접 못 하게 막고,
-- Wix 백엔드가 service_role 키로만 접근한다. (키는 Wix Secrets Manager에 보관)
-- Supabase가 아닌 일반 PostgreSQL이면 이 파일의 역할 이름을 실제 앱 계정으로 바꾸세요.
-- =====================================================================

do $$
declare t text;
begin
  foreach t in array array['lesson_class','lesson_plan','lesson_coupon','finance_config','instrument',
                           'teacher','teacher_instrument','teacher_slot','application','booking'] loop
    execute format('alter table %I enable row level security', t);
  end loop;
end $$;
-- 정책(policy)을 하나도 만들지 않음 = anon/authenticated는 모든 행 접근 불가.
-- service_role은 RLS를 우회하므로 Wix 백엔드만 읽고 쓸 수 있다.

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on all tables    in schema public from anon, authenticated';
    execute 'revoke all on all functions in schema public from public, anon, authenticated';
    execute 'grant execute on all functions in schema public to service_role';
    execute 'grant select on all tables in schema public to service_role';
  end if;
end $$;
