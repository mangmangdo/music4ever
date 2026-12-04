-- =====================================================================
-- 웹 API (GitHub Pages에서 호출) — Supabase 로그인(auth.uid()) 기반
-- 01~05 실행 후 이 파일을 실행하세요.
--
-- 원칙
--  · 브라우저는 공개 키(sb_publishable_…)만 가짐 → 테이블 직접 접근 불가(05에서 차단)
--  · 브라우저가 부를 수 있는 것은 아래 api_* 함수뿐
--  · 신청자·강사 본인 확인은 auth.uid()로 DB가 직접 함 (화면이 보낸 ID는 쓰지 않음)
--  · 관리 기능은 app_admin 테이블에 등록된 사용자만
-- =====================================================================

create table if not exists app_admin (
  user_id    uuid primary key,
  email      text,
  created_at timestamptz not null default now()
);
alter table app_admin enable row level security;

-- ---------- 공통 ----------
create or replace function _require_login() returns text
language plpgsql stable set search_path = public as $$
declare u uuid := auth.uid();
begin
  if u is null then raise exception 'LOGIN_REQUIRED'; end if;
  return u::text;
end $$;

create or replace function _is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists (select 1 from app_admin where user_id = auth.uid())
$$;

create or replace function _require_admin() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not _is_admin() then raise exception 'FORBIDDEN'; end if;
end $$;

-- ---------- 누구나 (로그인 전 포함) ----------
create or replace function api_catalog() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'classes',     (select coalesce(jsonb_agg(to_jsonb(c) order by c.sort), '[]') from lesson_class c where c.active),
    'plans',       (select coalesce(jsonb_agg(to_jsonb(p) order by p.sort), '[]') from lesson_plan p where p.active),
    'coupons',     (select coalesce(jsonb_agg(to_jsonb(k) order by k.sort), '[]') from lesson_coupon k where k.active),
    'instruments', (select coalesce(jsonb_agg(i.name order by i.sort), '[]') from instrument i)
  )
$$;

-- 고를 수 있는 칸 + (선택이 끝났으면) 자동 배정될 강사
create or replace function api_available_slots(p_instrument text, p_pay_type text, p_plan_id text, p_selected int[] default '{}')
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare m record; sel int[] := coalesce(p_selected, '{}');
begin
  select * into m from fn_lesson_mode(p_pay_type, p_plan_id);
  return jsonb_build_object(
    'weekly',  m.weekly,
    'n_slots', m.n_slots,
    'slots',   (select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'teachers', s.teachers) order by s.code), '[]')
                from fn_available_slots(p_instrument, m.weekly, sel) s
                where coalesce(array_length(sel, 1), 0) < m.n_slots),
    'best',    case when coalesce(array_length(sel, 1), 0) = m.n_slots then
                 (select jsonb_build_object('name', c.name, 'rank', c.rank_no)
                  from fn_candidates(p_instrument, m.weekly, sel) c limit 1)
               end
  );
end $$;

create or replace function api_me() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'logged_in',  auth.uid() is not null,
    'is_admin',   _is_admin(),
    'is_teacher', exists (select 1 from teacher where member_id = auth.uid()::text)
  )
$$;

-- ---------- 로그인 사용자 ----------
create or replace function api_submit_application(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u text := _require_login();
begin
  if coalesce(regexp_replace(p->>'phone', '\s', '', 'g'), '') !~ '^0\d{1,2}-?\d{3,4}-?\d{4}$' then
    raise exception 'INVALID_PHONE';
  end if;
  return fn_submit_application(u, jsonb_set(p, '{phone}', to_jsonb(regexp_replace(p->>'phone', '\s', '', 'g'))));
end $$;

create or replace function api_my_applications() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', a.id, 'status', a.status, 'created_at', a.created_at, 'class_name', a.class_name,
           'minutes', a.minutes, 'instrument', a.instrument, 'level', a.level, 'pay_name', a.pay_name,
           'amount', a.amount, 'weekly', a.weekly, 'teacher_name', a.teacher_name, 'slot_label', a.slot_label,
           'student_name', a.student_name, 'trial', a.trial) order by a.created_at desc), '[]')
  from v_application_admin a
  where a.member_id = _require_login()
$$;

create or replace function api_cancel_my_application(p_app uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform fn_cancel_application(p_app, _require_login());
end $$;

create or replace function _teacher_detail(p_teacher uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', r.id, 'name', r.name, 'intro', r.intro, 'approved', r.approved, 'rank_no', r.rank_no,
    'rating', r.rating, 'students', r.students, 'capacity', r.capacity, 'instruments', to_jsonb(r.instruments),
    'open',   (select coalesce(jsonb_agg(s.dow * 100 + s.hour), '[]') from teacher_slot s where s.teacher_id = r.id),
    'booked', (select coalesce(jsonb_agg(jsonb_build_object('code', b.dow * 100 + b.hour, 'week', b.week)), '[]')
               from booking b where b.teacher_id = r.id))
  from v_teacher_ranking r where r.id = p_teacher
$$;

create or replace function api_my_teacher() returns jsonb
language sql stable security definer set search_path = public as $$
  select _teacher_detail(t.id) from teacher t where t.member_id = _require_login()
$$;

create or replace function api_save_my_teacher(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  return fn_save_teacher(_require_login(), null, p, false);
end $$;

-- ---------- 관리자 ----------
create or replace function api_admin_kpi() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_admin();
  return jsonb_build_object('kpi', (select to_jsonb(k) from v_ops_kpi k),
                            'finance', (select to_jsonb(f) from finance_config f));
end $$;

create or replace function api_admin_applications(p_status text default 'all') returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_admin();
  return (select coalesce(jsonb_agg(to_jsonb(a) order by a.created_at desc), '[]')
          from v_application_admin a
          where p_status = 'all' or a.status = p_status);
end $$;

create or replace function api_admin_set_status(p_app uuid, p_status text, p_memo text default null) returns void
language plpgsql security definer set search_path = public as $$
begin perform _require_admin(); perform fn_set_status(p_app, p_status, p_memo); end $$;

create or replace function api_admin_cancel(p_app uuid) returns void
language plpgsql security definer set search_path = public as $$
begin perform _require_admin(); perform fn_cancel_application(p_app, null); end $$;

create or replace function api_admin_move_options(p_app uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_admin();
  return (select coalesce(jsonb_agg(to_jsonb(o)), '[]') from fn_move_options(p_app) o);
end $$;

create or replace function api_admin_move(p_app uuid, p_teacher uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin perform _require_admin(); return fn_move_teacher(p_app, p_teacher); end $$;

create or replace function api_admin_teachers() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_admin();
  return (select coalesce(jsonb_agg(to_jsonb(r) - 'member_id' order by r.approved desc, r.points desc, r.students), '[]')
          from v_teacher_ranking r);
end $$;

create or replace function api_admin_teacher_detail(p_teacher uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin perform _require_admin(); return _teacher_detail(p_teacher); end $$;

create or replace function api_admin_update_teacher(p_teacher uuid, p_approved boolean, p_rating numeric, p_capacity int) returns void
language plpgsql security definer set search_path = public as $$
begin perform _require_admin(); perform fn_update_teacher_meta(p_teacher, p_approved, p_rating, p_capacity); end $$;

-- p_teacher가 NULL이면 계정 없는 강사 신규 등록(자동 승인)
create or replace function api_admin_save_teacher(p_teacher uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin perform _require_admin(); return fn_save_teacher(null, p_teacher, p, true); end $$;

create or replace function api_admin_schedule(p_teacher uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_admin();
  return (select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'week', s.week, 'student_name', s.student_name,
                                                       'application_id', s.application_id) order by s.code, s.week), '[]')
          from v_schedule s where s.teacher_id = p_teacher);
end $$;

-- p: {"fixed_cost":4450000,"tutor_rate":0.66,"pg_rate":0.03,"aptner_share":0.2,"default_capacity":12}
create or replace function api_admin_save_finance(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform _require_admin();
  update finance_config set
    fixed_cost       = coalesce((p->>'fixed_cost')::int, fixed_cost),
    tutor_rate       = coalesce((p->>'tutor_rate')::numeric, tutor_rate),
    pg_rate          = coalesce((p->>'pg_rate')::numeric, pg_rate),
    aptner_share     = coalesce((p->>'aptner_share')::numeric, aptner_share),
    default_capacity = coalesce((p->>'default_capacity')::int, default_capacity),
    updated_at       = now()
  where id;
end $$;

-- p: {"classes":[{id,name,target,minutes,unit_price}], "plans":[{id,name,tempo,monthly_count,discount}],
--     "coupons":[{id,name,lesson_count,discount,valid_days}]}  — 이미 있는 행만 수정
create or replace function api_admin_save_pricing(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare x jsonb;
begin
  perform _require_admin();
  for x in select * from jsonb_array_elements(coalesce(p->'classes', '[]')) loop
    update lesson_class set name = coalesce(x->>'name', name), target = coalesce(x->>'target', target),
      minutes = coalesce((x->>'minutes')::smallint, minutes), unit_price = coalesce((x->>'unit_price')::int, unit_price)
    where id = x->>'id';
  end loop;
  for x in select * from jsonb_array_elements(coalesce(p->'plans', '[]')) loop
    update lesson_plan set name = coalesce(x->>'name', name), tempo = coalesce(x->>'tempo', tempo),
      monthly_count = coalesce((x->>'monthly_count')::smallint, monthly_count), discount = coalesce((x->>'discount')::numeric, discount)
    where id = x->>'id';
  end loop;
  for x in select * from jsonb_array_elements(coalesce(p->'coupons', '[]')) loop
    update lesson_coupon set name = coalesce(x->>'name', name), lesson_count = coalesce((x->>'lesson_count')::smallint, lesson_count),
      discount = coalesce((x->>'discount')::numeric, discount), valid_days = coalesce((x->>'valid_days')::smallint, valid_days)
    where id = x->>'id';
  end loop;
end $$;

-- ---------- 실행 권한 ----------
-- 내부 함수(fn_*, _*)는 브라우저에서 부를 수 없게 하고, api_*만 열어 둔다.
do $$
begin
  execute 'revoke all on all functions in schema public from public';
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on all functions in schema public from anon, authenticated';
    execute 'revoke all on all tables in schema public from anon, authenticated';
    execute 'grant execute on function api_catalog(), api_available_slots(text, text, text, int[]), api_me() to anon, authenticated';
    execute 'grant execute on function
       api_submit_application(jsonb), api_my_applications(), api_cancel_my_application(uuid),
       api_my_teacher(), api_save_my_teacher(jsonb),
       api_admin_kpi(), api_admin_applications(text), api_admin_set_status(uuid, text, text), api_admin_cancel(uuid),
       api_admin_move_options(uuid), api_admin_move(uuid, uuid), api_admin_teachers(), api_admin_teacher_detail(uuid),
       api_admin_update_teacher(uuid, boolean, numeric, int), api_admin_save_teacher(uuid, jsonb), api_admin_schedule(uuid),
       api_admin_save_finance(jsonb), api_admin_save_pricing(jsonb)
       to authenticated';
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant execute on all functions in schema public to service_role';
  end if;
end $$;
