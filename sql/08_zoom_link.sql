-- =====================================================================
-- Zoom 링크 기능 — 강사별 Zoom 링크 저장 + 수강생 「레슨 입장」 버튼
-- 01~07 실행 후 이 파일만 단독으로 실행하세요. 여러 번 실행해도 안전합니다.
-- =====================================================================

alter table teacher add column if not exists zoom_url text;

-- Zoom 링크 형식 확인 (https://…zoom.us/… 또는 …zoom.com/…)
create or replace function _clean_zoom_url(p text) returns text
language plpgsql immutable set search_path = public as $$
declare v text := nullif(trim(coalesce(p, '')), '');
begin
  if v is null then return null; end if;
  if v !~* '^https://([a-z0-9-]+\.)*zoom\.(us|com)/\S+$' then raise exception 'INVALID_ZOOM_URL'; end if;
  return v;
end $$;

-- 강사 상세에 Zoom 링크 포함
create or replace function _teacher_detail(p_teacher uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', r.id, 'name', r.name, 'intro', r.intro, 'approved', r.approved, 'rank_no', r.rank_no,
    'rating', r.rating, 'students', r.students, 'capacity', r.capacity, 'instruments', to_jsonb(r.instruments),
    'zoom_url', t.zoom_url,
    'open',   (select coalesce(jsonb_agg(s.dow * 100 + s.hour), '[]') from teacher_slot s where s.teacher_id = r.id),
    'booked', (select coalesce(jsonb_agg(jsonb_build_object('code', b.dow * 100 + b.hour, 'week', b.week)), '[]')
               from booking b where b.teacher_id = r.id))
  from v_teacher_ranking r join teacher t on t.id = r.id
  where r.id = p_teacher
$$;

-- 강사 본인 저장: 기존 저장 + Zoom 링크
create or replace function api_save_my_teacher(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; z text := _clean_zoom_url(p->>'zoom_url');
begin
  r := fn_save_teacher(_require_login(), null, p, false);
  update teacher set zoom_url = z where id = (r->>'teacher_id')::uuid;
  return r;
end $$;

-- 디렉터 대리 저장: 기존 저장 + Zoom 링크
create or replace function api_admin_save_teacher(p_teacher uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; z text := _clean_zoom_url(p->>'zoom_url');
begin
  perform _require_admin();
  r := fn_save_teacher(null, p_teacher, p, true);
  update teacher set zoom_url = z where id = (r->>'teacher_id')::uuid;
  return r;
end $$;

-- 내 신청: 담당 강사의 Zoom 링크와 레슨 시간 코드 포함 (취소된 신청은 링크 숨김)
create or replace function api_my_applications() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', a.id, 'status', a.status, 'created_at', a.created_at, 'class_name', a.class_name,
           'minutes', a.minutes, 'instrument', a.instrument, 'level', a.level, 'pay_name', a.pay_name,
           'amount', a.amount, 'weekly', a.weekly, 'teacher_name', a.teacher_name, 'slot_label', a.slot_label,
           'student_name', a.student_name, 'trial', a.trial, 'slot_codes', to_jsonb(a.slot_codes),
           'zoom_url', case when a.status <> 'canceled' then t.zoom_url end) order by a.created_at desc), '[]')
  from v_application_admin a
  left join teacher t on t.id = a.teacher_id
  where a.member_id = _require_login()
$$;

-- 권한: 내부 함수는 막고 api_*는 기존대로
do $$
begin
  execute 'revoke all on function _clean_zoom_url(text) from public';
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function _clean_zoom_url(text), _teacher_detail(uuid) from anon, authenticated';
    execute 'grant execute on function api_save_my_teacher(jsonb), api_admin_save_teacher(uuid, jsonb), api_my_applications() to authenticated';
  end if;
end $$;
