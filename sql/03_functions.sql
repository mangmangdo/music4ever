-- =====================================================================
-- 업무 함수 (Supabase RPC: POST /rest/v1/rpc/<함수명>)
-- 모든 쓰기는 이 함수들로만 수행 — 한 트랜잭션 안에서 검증·배정·예약을 끝냄
-- =====================================================================

-- 결제 방식 → (주간 슬롯 수, 매주 여부)
--   월 2회 = 격주 1칸 / 월 4회 = 매주 1칸 / 월 8회 = 매주 2칸 / 쿠폰 = 매주 1칸
create or replace function fn_lesson_mode(p_pay_type text, p_plan_id text)
returns table (n_slots int, weekly boolean, monthly_lessons int)
language sql stable as $$
  select case when p_pay_type = 'coupon' then 1
              when p.monthly_count < 4   then 1
              else greatest(1, round(p.monthly_count / 4.0))::int end,
         case when p_pay_type = 'coupon' then true else p.monthly_count >= 4 end,
         case when p_pay_type = 'coupon' then 4 else p.monthly_count end
  from (select 1) one
  left join lesson_plan p on p.id = p_plan_id
$$;

-- 금액 계산 (서버가 최종 금액을 정함 — 프런트 금액은 신뢰하지 않음)
create or replace function fn_quote(p_class_id text, p_pay_type text, p_plan_id text, p_coupon_id text)
returns table (amount int, lessons int, per_lesson int)
language sql stable as $$
  select round(c.unit_price * x.cnt * (1 - x.disc))::int,
         x.cnt,
         round(c.unit_price * (1 - x.disc))::int
  from lesson_class c
  cross join lateral (
    select p.monthly_count::int as cnt, p.discount as disc from lesson_plan p
     where p_pay_type = 'plan' and p.id = p_plan_id
    union all
    select k.lesson_count::int, k.discount from lesson_coupon k
     where p_pay_type = 'coupon' and k.id = p_coupon_id
  ) x
  where c.id = p_class_id
$$;

-- 강사의 한 칸이 비어 있는가 (매주: 예약 0건 / 격주: 예약 1건 이하)
create or replace function fn_slot_free(p_teacher uuid, p_dow smallint, p_hour smallint, p_weekly boolean)
returns boolean language sql stable as $$
  select exists (select 1 from teacher_slot s
                 where s.teacher_id = p_teacher and s.dow = p_dow and s.hour = p_hour)
     and (select count(*) from booking b
          where b.teacher_id = p_teacher and b.dow = p_dow and b.hour = p_hour)
         < case when p_weekly then 1 else 2 end
$$;

-- 선택한 모든 칸이 비어 있는 배정 후보 강사 (랭킹순)
create or replace function fn_candidates(p_instrument text, p_weekly boolean, p_codes int[])
returns table (teacher_id uuid, name text, points int, students int, rank_no int)
language sql stable as $$
  select r.id, r.name, r.points, r.students, r.rank_no
  from v_teacher_ranking r
  where r.approved
    and r.students < r.capacity
    and exists (select 1 from teacher_instrument ti
                where ti.teacher_id = r.id and ti.instrument = p_instrument)
    and not exists (select 1 from unnest(coalesce(p_codes, '{}'::int[])) c
                    where not fn_slot_free(r.id, (c / 100)::smallint, (c % 100)::smallint, p_weekly))
  order by r.points desc, r.students asc, r.id
$$;

-- 신청 화면용: 지금 고를 수 있는 칸과 가능 강사 수
create or replace function fn_available_slots(p_instrument text, p_weekly boolean, p_selected int[] default '{}')
returns table (code int, dow int, hour int, teachers int)
language sql stable as $$
  select (s.dow * 100 + s.hour)::int, s.dow::int, s.hour::int, count(distinct s.teacher_id)::int
  from teacher_slot s
  join fn_candidates(p_instrument, p_weekly, p_selected) c on c.teacher_id = s.teacher_id
  where not ((s.dow * 100 + s.hour) = any (coalesce(p_selected, '{}'::int[])))
    and fn_slot_free(s.teacher_id, s.dow, s.hour, p_weekly)
  group by s.dow, s.hour
  order by s.dow, s.hour
$$;

-- 예약 행 만들기 (내부용)
create or replace function _book_slots(p_teacher uuid, p_app uuid, p_codes int[], p_weekly boolean)
returns void language plpgsql as $$
declare c int; v_week char(1);
begin
  foreach c in array p_codes loop
    if p_weekly then
      insert into booking (teacher_id, dow, hour, week, application_id)
      values (p_teacher, c / 100, c % 100, 'A', p_app),
             (p_teacher, c / 100, c % 100, 'B', p_app);
    else
      select w into v_week
      from (values ('A'), ('B')) x(w)
      where not exists (select 1 from booking b
                        where b.teacher_id = p_teacher and b.dow = c / 100
                          and b.hour = c % 100 and b.week = x.w)
      order by w limit 1;
      if v_week is null then raise exception 'SLOT_TAKEN'; end if;
      insert into booking (teacher_id, dow, hour, week, application_id)
      values (p_teacher, c / 100, c % 100, v_week, p_app);
    end if;
  end loop;
end $$;

-- 수강 신청 + 자동 배정 + 예약 (한 트랜잭션)
-- p 예시: {"class_id":"adult","instrument":"피아노","level":"처음 배워요","pay_type":"plan","plan_id":"p4",
--          "slots":[119],"trial":true,"student_name":"…","guardian_name":"","phone":"010-…","complex":"…",
--          "dong":"","note":"","consent":true,"guardian_consent":false}
create or replace function fn_submit_application(p_member text, p jsonb)
returns jsonb language plpgsql as $$
declare
  v_mode   record;
  v_q      record;
  v_codes  int[];
  v_t      record;
  v_app    uuid;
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
  v_codes := array(select distinct (jsonb_array_elements_text(coalesce(p->'slots', '[]'::jsonb)))::int);
  if coalesce(array_length(v_codes, 1), 0) <> v_mode.n_slots then raise exception 'SLOT_COUNT_MISMATCH'; end if;

  select * into v_q from fn_quote(p->>'class_id', p->>'pay_type', p->>'plan_id', p->>'coupon_id');
  if v_q.amount is null then raise exception 'INVALID_PRODUCT'; end if;

  -- 같은 악기 신청끼리 순서대로 처리 (동시 신청 시 강사 선택 경합 방지)
  perform pg_advisory_xact_lock(hashtext('book:' || (p->>'instrument')));

  select * into v_t from fn_candidates(p->>'instrument', v_mode.weekly, v_codes) limit 1;
  if v_t.teacher_id is null then raise exception 'SLOT_TAKEN'; end if;

  insert into application (member_id, status, class_id, instrument, level, pay_type, plan_id, coupon_id,
                           monthly_lessons, amount, weekly, teacher_id, trial,
                           student_name, guardian_name, phone, complex, dong, note,
                           consent_at, guardian_consent_at)
  values (p_member,
          case when coalesce((p->>'trial')::boolean, true) then 'trial' else 'matched' end,
          p->>'class_id', p->>'instrument', coalesce(p->>'level', ''), p->>'pay_type',
          case when p->>'pay_type' = 'plan' then p->>'plan_id' end,
          case when p->>'pay_type' = 'coupon' then p->>'coupon_id' end,
          v_q.lessons, v_q.amount, v_mode.weekly, v_t.teacher_id, coalesce((p->>'trial')::boolean, true),
          trim(p->>'student_name'), coalesce(trim(p->>'guardian_name'), ''), trim(p->>'phone'),
          trim(p->>'complex'), coalesce(trim(p->>'dong'), ''), coalesce(p->>'note', ''),
          now(), case when coalesce((p->>'guardian_consent')::boolean, false) then now() end)
  returning id into v_app;

  perform _book_slots(v_t.teacher_id, v_app, v_codes, v_mode.weekly);

  return jsonb_build_object('application_id', v_app, 'teacher_id', v_t.teacher_id, 'teacher_name', v_t.name,
                            'teacher_rank', v_t.rank_no, 'amount', v_q.amount, 'weekly', v_mode.weekly,
                            'status', case when coalesce((p->>'trial')::boolean, true) then 'trial' else 'matched' end);
exception
  when unique_violation then raise exception 'SLOT_TAKEN';
end $$;

-- 신청 취소 + 시간 반환 (p_member가 NULL이면 관리자 취소)
create or replace function fn_cancel_application(p_app uuid, p_member text default null)
returns void language plpgsql as $$
begin
  if not exists (select 1 from application a
                 where a.id = p_app and (p_member is null or a.member_id = p_member)) then
    raise exception 'NOT_FOUND';
  end if;
  delete from booking where application_id = p_app;
  update application set status = 'canceled' where id = p_app;
end $$;

-- 관리자: 상태 변경 (취소는 fn_cancel_application 사용)
create or replace function fn_set_status(p_app uuid, p_status text, p_memo text default null)
returns void language plpgsql as $$
begin
  if p_status not in ('trial','matched','active') then raise exception 'INVALID_STATUS'; end if;
  update application set status = p_status, admin_memo = coalesce(p_memo, admin_memo)
  where id = p_app and status <> 'canceled';
  if not found then raise exception 'NOT_FOUND'; end if;
end $$;

-- 관리자: 같은 시간에 비어 있는 다른 강사로 이동
create or replace function fn_move_teacher(p_app uuid, p_new_teacher uuid)
returns jsonb language plpgsql as $$
declare v_a application; v_codes int[]; v_ok boolean;
begin
  select * into v_a from application where id = p_app and status <> 'canceled' for update;
  if v_a.id is null then raise exception 'NOT_FOUND'; end if;
  v_codes := array(select distinct (b.dow * 100 + b.hour)::int from booking b where b.application_id = p_app);
  perform pg_advisory_xact_lock(hashtext('book:' || v_a.instrument));
  delete from booking where application_id = p_app;          -- 실패하면 트랜잭션 전체가 되돌려짐
  select exists (select 1 from fn_candidates(v_a.instrument, v_a.weekly, v_codes) c
                 where c.teacher_id = p_new_teacher) into v_ok;
  if not v_ok then raise exception 'TEACHER_NOT_AVAILABLE'; end if;
  perform _book_slots(p_new_teacher, p_app, v_codes, v_a.weekly);
  update application set teacher_id = p_new_teacher where id = p_app;
  return jsonb_build_object('teacher_id', p_new_teacher, 'teacher_name', (select name from teacher where id = p_new_teacher));
exception
  when unique_violation then raise exception 'SLOT_TAKEN';
end $$;

-- 관리자: 신청별 이동 가능 강사 목록
create or replace function fn_move_options(p_app uuid)
returns table (teacher_id uuid, name text, students int)
language plpgsql stable as $$
declare v_a application; v_codes int[];
begin
  select * into v_a from application where id = p_app;
  v_codes := array(select distinct (b.dow * 100 + b.hour)::int from booking b where b.application_id = p_app);
  -- 자기 예약을 제외하고 판단해야 하므로, 현재 강사는 목록에서 뺀다
  return query
    select c.teacher_id, c.name, c.students
    from fn_candidates(v_a.instrument, v_a.weekly, v_codes) c
    where c.teacher_id is distinct from v_a.teacher_id;
end $$;

-- 강사 프로필·시간표 저장
--   p_member: 강사 본인(Wix 회원 ID). 관리자가 계정 없는 강사를 만들 때는 NULL + p_teacher_id(NULL이면 신규)
--   p: {"name":"…","intro":"…","instruments":["피아노"],"slots":[118,119,319]}
--   예약이 걸린 칸은 닫을 수 없음(자동으로 유지)
create or replace function fn_save_teacher(p_member text, p_teacher_id uuid, p jsonb, p_is_admin boolean default false)
returns jsonb language plpgsql as $$
declare v_id uuid; v_codes int[]; v_kept int[];
begin
  if coalesce(trim(p->>'name'), '') = '' then raise exception 'NAME_REQUIRED'; end if;
  if p_member is not null then
    insert into teacher (member_id, name, intro)
    values (p_member, trim(p->>'name'), coalesce(p->>'intro', ''))
    on conflict (member_id) do update set name = excluded.name, intro = excluded.intro
    returning id into v_id;
  elsif p_is_admin then
    if p_teacher_id is null then
      insert into teacher (name, intro, approved) values (trim(p->>'name'), coalesce(p->>'intro', ''), true)
      returning id into v_id;
    else
      update teacher set name = trim(p->>'name'), intro = coalesce(p->>'intro', '')
      where id = p_teacher_id returning id into v_id;
      if v_id is null then raise exception 'NOT_FOUND'; end if;
    end if;
  else
    raise exception 'FORBIDDEN';
  end if;

  delete from teacher_instrument where teacher_id = v_id;
  insert into teacher_instrument (teacher_id, instrument)
  select v_id, i from jsonb_array_elements_text(coalesce(p->'instruments', '[]'::jsonb)) i
  where i in (select name from instrument)
  on conflict do nothing;

  v_codes := array(select distinct (jsonb_array_elements_text(coalesce(p->'slots', '[]'::jsonb)))::int);
  delete from teacher_slot s
  where s.teacher_id = v_id
    and not ((s.dow * 100 + s.hour) = any (v_codes))
    and not exists (select 1 from booking b where b.teacher_id = s.teacher_id and b.dow = s.dow and b.hour = s.hour);
  insert into teacher_slot (teacher_id, dow, hour)
  select v_id, c / 100, c % 100 from unnest(v_codes) c
  where c / 100 between 0 and 6 and c % 100 between 6 and 23
  on conflict do nothing;

  v_kept := array(select distinct (b.dow * 100 + b.hour)::int from booking b
                  where b.teacher_id = v_id and not ((b.dow * 100 + b.hour) = any (v_codes)));
  return jsonb_build_object('teacher_id', v_id, 'kept_booked_slots', to_jsonb(v_kept));
end $$;

-- 관리자: 승인·평점·정원
create or replace function fn_update_teacher_meta(p_teacher uuid, p_approved boolean, p_rating numeric, p_capacity int)
returns void language plpgsql as $$
begin
  update teacher set approved = coalesce(p_approved, approved),
                     rating   = coalesce(p_rating, rating),
                     capacity = coalesce(p_capacity, capacity)
  where id = p_teacher;
  if not found then raise exception 'NOT_FOUND'; end if;
end $$;
