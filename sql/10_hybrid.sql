-- =====================================================================
-- 동물원 클래식 — 하이브리드 레슨 (온라인 + 월 1~2회 대면)
--   1) 권역·대면 장소           region, venue, teacher_region
--   2) 신청별 대면 횟수·장소     application.offline_per_month, venue_id
--   3) 이동 버퍼                대면 레슨 앞뒤 1시간에 다른 장소의 대면 레슨 금지
--   4) 권역 매칭                대면 레슨은 그 권역을 맡는 강사만 배정
--   5) 강사 직접 선택           수강생이 강사를 고르거나 자동 배정
-- Supabase SQL Editor 새 창에 이 파일만 붙여넣고 Run. 여러 번 실행해도 안전합니다.
-- (01~06, 08 실행 후)
-- =====================================================================

-- ---------- 1. 테이블 ----------
create table if not exists region (
  id     text primary key,
  name   text not null check (length(trim(name)) > 0),
  sort   smallint not null default 0,
  active boolean  not null default true
);
create table if not exists venue (
  id        uuid primary key default gen_random_uuid(),
  region_id text not null references region(id) on update cascade,
  name      text not null check (length(trim(name)) > 0),
  address   text not null default '',
  sort      smallint not null default 0,
  active    boolean  not null default true
);
create table if not exists teacher_region (
  teacher_id uuid not null references teacher(id) on delete cascade,
  region_id  text not null references region(id) on update cascade on delete cascade,
  primary key (teacher_id, region_id)
);

alter table application add column if not exists offline_per_month smallint not null default 0;
alter table application add column if not exists venue_id uuid references venue(id);
alter table application add column if not exists chosen_teacher boolean not null default false;
do $$ begin
  alter table application add constraint application_offline_chk check (offline_per_month between 0 and 2);
exception when duplicate_object then null; end $$;

alter table finance_config add column if not exists offline_surcharge integer not null default 10000;
do $$ begin
  alter table finance_config add constraint finance_offline_chk check (offline_surcharge between 0 and 200000);
exception when duplicate_object then null; end $$;

-- 손익 가정: 고정비 = 대표 인건비 300만 + 마케팅 100만, 아파트너 배분 없음(입주민 할인으로 대체)
-- 디렉터가 이미 값을 바꿨다면 건드리지 않음
update finance_config set fixed_cost = 4000000, aptner_share = 0, updated_at = now()
where id and fixed_cost = 4450000 and aptner_share = 0.20;

-- 예시 권역·장소 (권역이 하나도 없을 때만). 실제 장소로 「레슨비·손익」 탭에서 수정하세요.
insert into region (id, name, sort)
select * from (values ('r-east', '서울 동부 (예시)', 1), ('r-west', '서울 서부 (예시)', 2), ('r-south', '경기 남부 (예시)', 3)) v(id, name, sort)
where not exists (select 1 from region);
insert into venue (region_id, name, address, sort)
select * from (values
  ('r-east',  '○○아파트 커뮤니티센터 음악실 (예시)', '주소를 입력해 주세요', 1),
  ('r-west',  '△△아파트 주민공동시설 연습실 (예시)', '주소를 입력해 주세요', 1),
  ('r-south', '□□아파트 문화센터 레슨실 (예시)',     '주소를 입력해 주세요', 1)) v(region_id, name, address, sort)
where not exists (select 1 from venue) and exists (select 1 from region where id = 'r-east');

-- 데모 강사(09번 파일)가 있으면 권역 배정
insert into teacher_region (teacher_id, region_id)
select t.id, x.r from (values
  ('d0000000-0000-4000-8000-000000000001'::uuid, 'r-east'), ('d0000000-0000-4000-8000-000000000002'::uuid, 'r-west'),
  ('d0000000-0000-4000-8000-000000000003'::uuid, 'r-east'), ('d0000000-0000-4000-8000-000000000004'::uuid, 'r-east'),
  ('d0000000-0000-4000-8000-000000000004'::uuid, 'r-west'), ('d0000000-0000-4000-8000-000000000005'::uuid, 'r-west'),
  ('d0000000-0000-4000-8000-000000000006'::uuid, 'r-south')) x(id, r)
join teacher t on t.id = x.id
where exists (select 1 from region where id = x.r)
on conflict do nothing;

alter table region         enable row level security;
alter table venue          enable row level security;
alter table teacher_region enable row level security;

-- ---------- 2. 배정 규칙 ----------
-- 이동 버퍼: 대면 레슨(p_venue)이면 앞뒤 1시간에 "다른 장소"의 대면 레슨이 없어야 함.
-- 같은 장소의 앞뒤 레슨과 온라인 레슨은 강사가 그 장소에서 이어서 진행할 수 있으므로 허용.
create or replace function fn_buffer_ok(p_teacher uuid, p_code int, p_venue uuid)
returns boolean language sql stable as $$
  select p_venue is null or not exists (
    select 1 from booking b join application a on a.id = b.application_id
    where b.teacher_id = p_teacher and b.dow = p_code / 100 and abs(b.hour - p_code % 100) = 1
      and a.offline_per_month > 0 and a.venue_id is distinct from p_venue)
$$;

-- 후보 강사 (권역·지정 강사·이동 버퍼까지 반영)
create or replace function fn_candidates(p_instrument text, p_weekly boolean, p_codes int[], p_venue uuid, p_teacher uuid)
returns table (teacher_id uuid, name text, points int, students int, rank_no int)
language sql stable as $$
  select c.teacher_id, c.name, c.points, c.students, c.rank_no
  from fn_candidates(p_instrument, p_weekly, p_codes) c
  where (p_teacher is null or c.teacher_id = p_teacher)
    and (p_venue is null or exists (select 1 from teacher_region tr join venue v on v.region_id = tr.region_id
                                    where tr.teacher_id = c.teacher_id and v.id = p_venue))
    and not exists (select 1 from unnest(coalesce(p_codes, '{}'::int[])) x where not fn_buffer_ok(c.teacher_id, x, p_venue))
  order by c.points desc, c.students asc, c.teacher_id
$$;

create or replace function fn_available_slots(p_instrument text, p_weekly boolean, p_selected int[], p_venue uuid, p_teacher uuid)
returns table (code int, dow int, hour int, teachers int)
language sql stable as $$
  select (s.dow * 100 + s.hour)::int, s.dow::int, s.hour::int, count(distinct s.teacher_id)::int
  from teacher_slot s
  join fn_candidates(p_instrument, p_weekly, p_selected, p_venue, p_teacher) c on c.teacher_id = s.teacher_id
  where not ((s.dow * 100 + s.hour) = any (coalesce(p_selected, '{}'::int[])))
    and fn_slot_free(s.teacher_id, s.dow, s.hour, p_weekly)
    and fn_buffer_ok(s.teacher_id, (s.dow * 100 + s.hour)::int, p_venue)
  group by s.dow, s.hour
  order by s.dow, s.hour
$$;

-- 수강 신청 (기존 규칙 + 대면 횟수·장소·강사 선택)
-- p 추가 항목: "offline_per_month":0|1|2, "venue_id":"…", "teacher_id":"…"(비우면 자동 배정)
create or replace function fn_submit_application(p_member text, p jsonb)
returns jsonb language plpgsql as $$
declare
  v_mode  record; v_q record; v_codes int[]; v_t record; v_app uuid;
  v_off   int  := coalesce(nullif(p->>'offline_per_month', '')::int, 0);
  v_venue uuid := nullif(p->>'venue_id', '')::uuid;
  v_tch   uuid := nullif(p->>'teacher_id', '')::uuid;
  v_amt   int;
begin
  if coalesce(p_member, '') = '' then raise exception 'LOGIN_REQUIRED'; end if;
  if coalesce((p->>'consent')::boolean, false) is not true then raise exception 'CONSENT_REQUIRED'; end if;
  if p->>'class_id' = 'kid' and coalesce((p->>'guardian_consent')::boolean, false) is not true then
    raise exception 'GUARDIAN_CONSENT_REQUIRED';
  end if;
  if p->>'class_id' in ('kid','teen') and coalesce(trim(p->>'guardian_name'), '') = '' then
    raise exception 'GUARDIAN_NAME_REQUIRED';
  end if;
  if coalesce(trim(p->>'student_name'), '') = '' or coalesce(trim(p->>'phone'), '') = ''
     or coalesce(trim(p->>'complex'), '') = '' then
    raise exception 'REQUIRED_FIELD_MISSING';
  end if;

  select * into v_mode from fn_lesson_mode(p->>'pay_type', p->>'plan_id');
  -- 대면 회차는 월정액만, 격주(월 2회)는 월 1회까지
  if v_off not between 0 and 2 or (v_off > 0 and p->>'pay_type' <> 'plan') or (v_off = 2 and not v_mode.weekly) then
    raise exception 'INVALID_OFFLINE';
  end if;
  if v_off = 0 then v_venue := null;
  elsif v_venue is null or not exists (select 1 from venue v join region r on r.id = v.region_id
                                       where v.id = v_venue and v.active and r.active) then
    raise exception 'VENUE_REQUIRED';
  end if;

  v_codes := array(select distinct (jsonb_array_elements_text(coalesce(p->'slots', '[]'::jsonb)))::int);
  if coalesce(array_length(v_codes, 1), 0) <> v_mode.n_slots then raise exception 'SLOT_COUNT_MISMATCH'; end if;

  select * into v_q from fn_quote(p->>'class_id', p->>'pay_type', p->>'plan_id', p->>'coupon_id');
  if v_q.amount is null then raise exception 'INVALID_PRODUCT'; end if;
  v_amt := v_q.amount + v_off * (select offline_surcharge from finance_config where id);

  perform pg_advisory_xact_lock(hashtext('book:' || (p->>'instrument')));

  select * into v_t from fn_candidates(p->>'instrument', v_mode.weekly, v_codes, v_venue, v_tch) limit 1;
  if v_t.teacher_id is null then
    if v_tch is not null then raise exception 'TEACHER_NOT_AVAILABLE'; end if;
    raise exception 'SLOT_TAKEN';
  end if;

  insert into application (member_id, status, class_id, instrument, level, pay_type, plan_id, coupon_id,
                           monthly_lessons, amount, weekly, teacher_id, trial,
                           student_name, guardian_name, phone, complex, dong, note,
                           consent_at, guardian_consent_at, offline_per_month, venue_id, chosen_teacher)
  values (p_member,
          case when coalesce((p->>'trial')::boolean, true) then 'trial' else 'matched' end,
          p->>'class_id', p->>'instrument', coalesce(p->>'level', ''), p->>'pay_type',
          case when p->>'pay_type' = 'plan' then p->>'plan_id' end,
          case when p->>'pay_type' = 'coupon' then p->>'coupon_id' end,
          v_q.lessons, v_amt, v_mode.weekly, v_t.teacher_id, coalesce((p->>'trial')::boolean, true),
          trim(p->>'student_name'), coalesce(trim(p->>'guardian_name'), ''), trim(p->>'phone'),
          trim(p->>'complex'), coalesce(trim(p->>'dong'), ''), coalesce(p->>'note', ''),
          now(), case when coalesce((p->>'guardian_consent')::boolean, false) then now() end,
          v_off, v_venue, v_tch is not null)
  returning id into v_app;

  perform _book_slots(v_t.teacher_id, v_app, v_codes, v_mode.weekly);

  return jsonb_build_object('application_id', v_app, 'teacher_id', v_t.teacher_id, 'teacher_name', v_t.name,
                            'teacher_rank', v_t.rank_no, 'amount', v_amt, 'weekly', v_mode.weekly,
                            'offline_per_month', v_off, 'chosen_teacher', v_tch is not null,
                            'venue', (select jsonb_build_object('name', v.name, 'address', v.address) from venue v where v.id = v_venue),
                            'status', case when coalesce((p->>'trial')::boolean, true) then 'trial' else 'matched' end);
exception
  when unique_violation then raise exception 'SLOT_TAKEN';
end $$;

-- 관리자 이동: 대면 레슨이면 같은 권역·이동 버퍼 규칙을 지키는 강사로만
create or replace function fn_move_teacher(p_app uuid, p_new_teacher uuid)
returns jsonb language plpgsql as $$
declare v_a application; v_codes int[]; v_ok boolean;
begin
  select * into v_a from application where id = p_app and status <> 'canceled' for update;
  if v_a.id is null then raise exception 'NOT_FOUND'; end if;
  v_codes := array(select distinct (b.dow * 100 + b.hour)::int from booking b where b.application_id = p_app);
  perform pg_advisory_xact_lock(hashtext('book:' || v_a.instrument));
  delete from booking where application_id = p_app;
  select exists (select 1 from fn_candidates(v_a.instrument, v_a.weekly, v_codes, v_a.venue_id, p_new_teacher)) into v_ok;
  if not v_ok then raise exception 'TEACHER_NOT_AVAILABLE'; end if;
  perform _book_slots(p_new_teacher, p_app, v_codes, v_a.weekly);
  update application set teacher_id = p_new_teacher where id = p_app;
  return jsonb_build_object('teacher_id', p_new_teacher, 'teacher_name', (select name from teacher where id = p_new_teacher));
exception
  when unique_violation then raise exception 'SLOT_TAKEN';
end $$;

create or replace function fn_move_options(p_app uuid)
returns table (teacher_id uuid, name text, students int)
language plpgsql stable as $$
declare v_a application; v_codes int[];
begin
  select * into v_a from application where id = p_app;
  v_codes := array(select distinct (b.dow * 100 + b.hour)::int from booking b where b.application_id = p_app);
  return query
    select c.teacher_id, c.name, c.students
    from fn_candidates(v_a.instrument, v_a.weekly, v_codes, v_a.venue_id, null) c
    where c.teacher_id is distinct from v_a.teacher_id;
end $$;

-- ---------- 3. 웹 API ----------
create or replace function api_catalog() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'classes',     (select coalesce(jsonb_agg(to_jsonb(c) order by c.sort), '[]') from lesson_class c where c.active),
    'plans',       (select coalesce(jsonb_agg(to_jsonb(p) order by p.sort), '[]') from lesson_plan p where p.active),
    'coupons',     (select coalesce(jsonb_agg(to_jsonb(k) order by k.sort), '[]') from lesson_coupon k where k.active),
    'instruments', (select coalesce(jsonb_agg(i.name order by i.sort), '[]') from instrument i),
    'regions',     (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name) order by r.sort, r.name), '[]')
                    from region r where r.active),
    'venues',      (select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'region_id', v.region_id, 'name', v.name,
                                                             'address', v.address) order by v.sort, v.name), '[]')
                    from venue v join region r on r.id = v.region_id where v.active and r.active),
    'offline_surcharge', (select offline_surcharge from finance_config where id)
  )
$$;

-- (기존 api_available_slots는 그대로 두고 새 이름으로 추가: 06번 파일을 다시 실행해도 충돌 없음)
create or replace function api_available_slots_v2(p_instrument text, p_pay_type text, p_plan_id text, p_selected int[] default '{}',
                                               p_venue uuid default null, p_teacher uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare m record; sel int[] := coalesce(p_selected, '{}');
begin
  select * into m from fn_lesson_mode(p_pay_type, p_plan_id);
  return jsonb_build_object(
    'weekly',  m.weekly,
    'n_slots', m.n_slots,
    'slots',   (select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'teachers', s.teachers) order by s.code), '[]')
                from fn_available_slots(p_instrument, m.weekly, sel, p_venue, p_teacher) s
                where coalesce(array_length(sel, 1), 0) < m.n_slots),
    'best',    case when coalesce(array_length(sel, 1), 0) = m.n_slots then
                 (select jsonb_build_object('name', c.name, 'rank', c.rank_no)
                  from fn_candidates(p_instrument, m.weekly, sel, p_venue, p_teacher) c limit 1)
               end
  );
end $$;

-- 수강생이 고를 수 있는 강사 목록 (빈 시간이 있는 강사만, 랭킹순)
create or replace function api_teacher_options(p_instrument text, p_pay_type text, p_plan_id text, p_venue uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare m record;
begin
  select * into m from fn_lesson_mode(p_pay_type, p_plan_id);
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', c.teacher_id, 'name', c.name, 'rank', c.rank_no, 'rating', r.rating, 'intro', r.intro,
             'instruments', to_jsonb(r.instruments), 'free_slots', x.n) order by c.points desc, c.students, c.teacher_id), '[]')
    from fn_candidates(p_instrument, m.weekly, '{}'::int[], p_venue, null) c
    join v_teacher_ranking r on r.id = c.teacher_id
    cross join lateral (select count(*)::int as n from fn_available_slots(p_instrument, m.weekly, '{}'::int[], p_venue, c.teacher_id)) x
    where x.n > 0);
end $$;

create or replace function api_my_applications() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', a.id, 'status', a.status, 'created_at', a.created_at, 'class_name', a.class_name,
           'minutes', a.minutes, 'instrument', a.instrument, 'level', a.level, 'pay_name', a.pay_name,
           'amount', a.amount, 'weekly', a.weekly, 'teacher_name', a.teacher_name, 'slot_label', a.slot_label,
           'student_name', a.student_name, 'trial', a.trial, 'slot_codes', to_jsonb(a.slot_codes),
           'zoom_url', case when a.status <> 'canceled' then t.zoom_url end,
           'offline_per_month', ap.offline_per_month, 'chosen_teacher', ap.chosen_teacher,
           'venue_name', v.name, 'venue_address', v.address, 'region_name', rg.name) order by a.created_at desc), '[]')
  from v_application_admin a
  join application ap on ap.id = a.id
  left join teacher t on t.id = a.teacher_id
  left join venue v   on v.id = ap.venue_id
  left join region rg on rg.id = v.region_id
  where a.member_id = _require_login()
$$;

create or replace function _teacher_detail(p_teacher uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', r.id, 'name', r.name, 'intro', r.intro, 'approved', r.approved, 'rank_no', r.rank_no,
    'rating', r.rating, 'students', r.students, 'capacity', r.capacity, 'instruments', to_jsonb(r.instruments),
    'zoom_url', t.zoom_url,
    'regions', (select coalesce(jsonb_agg(tr.region_id), '[]') from teacher_region tr where tr.teacher_id = r.id),
    'open',   (select coalesce(jsonb_agg(s.dow * 100 + s.hour), '[]') from teacher_slot s where s.teacher_id = r.id),
    'booked', (select coalesce(jsonb_agg(jsonb_build_object('code', b.dow * 100 + b.hour, 'week', b.week)), '[]')
               from booking b where b.teacher_id = r.id))
  from v_teacher_ranking r join teacher t on t.id = r.id
  where r.id = p_teacher
$$;

create or replace function _save_teacher_regions(p_teacher uuid, p jsonb) returns void
language plpgsql as $$
begin
  if p ? 'regions' then
    delete from teacher_region where teacher_id = p_teacher;
    insert into teacher_region (teacher_id, region_id)
    select p_teacher, x from jsonb_array_elements_text(coalesce(p->'regions', '[]'::jsonb)) x
    where x in (select id from region)
    on conflict do nothing;
  end if;
end $$;

create or replace function api_save_my_teacher(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; z text := _clean_zoom_url(p->>'zoom_url');
begin
  r := fn_save_teacher(_require_login(), null, p, false);
  update teacher set zoom_url = z where id = (r->>'teacher_id')::uuid;
  perform _save_teacher_regions((r->>'teacher_id')::uuid, p);
  return r;
end $$;

create or replace function api_admin_save_teacher(p_teacher uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; z text := _clean_zoom_url(p->>'zoom_url');
begin
  perform _require_admin();
  r := fn_save_teacher(null, p_teacher, p, true);
  update teacher set zoom_url = z where id = (r->>'teacher_id')::uuid;
  perform _save_teacher_regions((r->>'teacher_id')::uuid, p);
  return r;
end $$;

create or replace function api_admin_applications(p_status text default 'all') returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_admin();
  return (select coalesce(jsonb_agg(to_jsonb(a) || jsonb_build_object('offline_per_month', ap.offline_per_month,
                                    'chosen_teacher', ap.chosen_teacher, 'venue_name', v.name, 'region_name', rg.name)
                                    order by a.created_at desc), '[]')
          from v_application_admin a
          join application ap on ap.id = a.id
          left join venue v   on v.id = ap.venue_id
          left join region rg on rg.id = v.region_id
          where p_status = 'all' or a.status = p_status);
end $$;

create or replace function api_admin_save_finance(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform _require_admin();
  update finance_config set
    fixed_cost        = coalesce((p->>'fixed_cost')::int, fixed_cost),
    tutor_rate        = coalesce((p->>'tutor_rate')::numeric, tutor_rate),
    pg_rate           = coalesce((p->>'pg_rate')::numeric, pg_rate),
    aptner_share      = coalesce((p->>'aptner_share')::numeric, aptner_share),
    default_capacity  = coalesce((p->>'default_capacity')::int, default_capacity),
    offline_surcharge = coalesce((p->>'offline_surcharge')::int, offline_surcharge),
    updated_at        = now()
  where id;
end $$;

-- 권역·장소 (비활성 포함 전체)
create or replace function api_admin_places() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform _require_admin();
  return jsonb_build_object(
    'regions', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'active', r.active,
                  'teachers', (select count(*) from teacher_region tr where tr.region_id = r.id)) order by r.sort, r.name), '[]') from region r),
    'venues',  (select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'region_id', v.region_id, 'name', v.name,
                  'address', v.address, 'active', v.active) order by v.sort, v.name), '[]') from venue v));
end $$;

-- p: {"regions":[{"id":"r-east"|null,"name":"…","active":true}], "venues":[{"id":uuid|null,"region_id":"…","name":"…","address":"…","active":true}]}
-- 새 권역은 id 없이 보내고, 같은 요청의 장소는 "region_name"으로 새 권역을 가리킬 수 있음. 삭제 대신 active=false.
create or replace function api_admin_save_places(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare x jsonb; v_id text; v_region text;
begin
  perform _require_admin();
  for x in select * from jsonb_array_elements(coalesce(p->'regions', '[]')) loop
    if coalesce(trim(x->>'name'), '') = '' then raise exception 'NAME_REQUIRED'; end if;
    v_id := nullif(x->>'id', '');
    if v_id is null then
      insert into region (id, name, sort, active)
      values ('r-' || substr(md5(random()::text || clock_timestamp()::text), 1, 8), trim(x->>'name'),
              (select coalesce(max(sort), 0) + 1 from region), coalesce((x->>'active')::boolean, true));
    else
      update region set name = trim(x->>'name'), active = coalesce((x->>'active')::boolean, active) where id = v_id;
    end if;
  end loop;
  for x in select * from jsonb_array_elements(coalesce(p->'venues', '[]')) loop
    if coalesce(trim(x->>'name'), '') = '' then raise exception 'NAME_REQUIRED'; end if;
    v_region := coalesce(nullif(x->>'region_id', ''),
                         (select id from region where name = trim(x->>'region_name') order by sort desc limit 1));
    if v_region is null or not exists (select 1 from region where id = v_region) then raise exception 'REGION_REQUIRED'; end if;
    if nullif(x->>'id', '') is null then
      insert into venue (region_id, name, address, active, sort)
      values (v_region, trim(x->>'name'), coalesce(trim(x->>'address'), ''), coalesce((x->>'active')::boolean, true),
              (select coalesce(max(sort), 0) + 1 from venue));
    else
      update venue set region_id = v_region, name = trim(x->>'name'), address = coalesce(trim(x->>'address'), address),
                       active = coalesce((x->>'active')::boolean, active)
      where id = (x->>'id')::uuid;
    end if;
  end loop;
end $$;

-- ---------- 4. 권한 ----------
do $$
begin
  execute 'revoke all on function fn_buffer_ok(uuid, int, uuid), fn_candidates(text, boolean, int[], uuid, uuid),
           fn_available_slots(text, boolean, int[], uuid, uuid), _save_teacher_regions(uuid, jsonb) from public';
  execute 'revoke all on function api_available_slots_v2(text, text, text, int[], uuid, uuid), api_teacher_options(text, text, text, uuid),
           api_admin_places(), api_admin_save_places(jsonb) from public';
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on region, venue, teacher_region from anon, authenticated';
    execute 'revoke all on function fn_buffer_ok(uuid, int, uuid), fn_candidates(text, boolean, int[], uuid, uuid),
             fn_available_slots(text, boolean, int[], uuid, uuid), _save_teacher_regions(uuid, jsonb),
             fn_submit_application(text, jsonb), fn_move_teacher(uuid, uuid), fn_move_options(uuid), _teacher_detail(uuid)
             from anon, authenticated';
    execute 'grant execute on function api_catalog(), api_available_slots_v2(text, text, text, int[], uuid, uuid),
             api_teacher_options(text, text, text, uuid) to anon, authenticated';
    execute 'grant execute on function api_my_applications(), api_save_my_teacher(jsonb), api_admin_save_teacher(uuid, jsonb),
             api_admin_applications(text), api_admin_save_finance(jsonb), api_admin_places(), api_admin_save_places(jsonb)
             to authenticated';
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant execute on all functions in schema public to service_role';
    execute 'grant select on region, venue, teacher_region to service_role';
  end if;
end $$;
