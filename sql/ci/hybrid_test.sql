-- CI 전용: 하이브리드(대면 회차·권역·이동 버퍼·강사 선택) 테스트. 01~06, 08, 10 적용 후 실행. 끝에서 ROLLBACK.
\set ON_ERROR_STOP 1
begin;
insert into auth.users values
  ('00000000-0000-0000-0000-0000000000a1', 'director@test.kr'),
  ('00000000-0000-0000-0000-0000000000c1', 'parent@test.kr');
insert into app_admin (user_id, email) values ('00000000-0000-0000-0000-0000000000a1', 'director@test.kr');

-- 디렉터: 권역·장소 추가, 강사 2명 등록
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
do $$
declare e text; w text; t1 uuid; t2 uuid; pl jsonb;
begin
  perform api_admin_save_places('{"regions":[{"name":"테스트 북부"}],"venues":[{"region_name":"테스트 북부","name":"북부 연습실","address":"서울시 어딘가"}]}');
  pl := api_admin_places();
  assert exists (select 1 from jsonb_array_elements(pl->'venues') v where v->>'name' = '북부 연습실'), '장소 추가';
  select x->>'id' into e from jsonb_array_elements(pl->'regions') x where x->>'name' = '서울 동부 (예시)';
  select x->>'id' into w from jsonb_array_elements(pl->'regions') x where x->>'name' = '서울 서부 (예시)';
  t1 := (api_admin_save_teacher(null, jsonb_build_object('name','동부강사','instruments','["피아노"]'::jsonb,'slots','[119,120,121]'::jsonb,'regions', jsonb_build_array(e)))->>'teacher_id')::uuid;
  t2 := (api_admin_save_teacher(null, jsonb_build_object('name','서부강사','instruments','["피아노"]'::jsonb,'slots','[119,120,121]'::jsonb,'regions', jsonb_build_array(w)))->>'teacher_id')::uuid;
  perform api_admin_update_teacher(t1, true, 5.0, 10);   -- 랭킹 1위
  perform api_admin_update_teacher(t2, true, 4.0, 10);
  assert (api_admin_teacher_detail(t1)->'regions'->>0) = e, '강사 권역 저장';
  perform set_config('test.t1', t1::text, true); perform set_config('test.t2', t2::text, true);
  perform set_config('test.ve', (select x->>'id' from jsonb_array_elements(pl->'venues') x where x->>'region_id' = e limit 1), true);
  perform set_config('test.vw', (select x->>'id' from jsonb_array_elements(pl->'venues') x where x->>'region_id' = w limit 1), true);
  perform set_config('test.e', e, true); perform set_config('test.w', w, true);
end $$;
reset role;

-- 학부모
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c1', true);
do $$
declare
  t1 uuid := current_setting('test.t1')::uuid; t2 uuid := current_setting('test.t2')::uuid;
  ve uuid := current_setting('test.ve')::uuid;  vw uuid := current_setting('test.vw')::uuid;
  base jsonb := '{"class_id":"adult","instrument":"피아노","pay_type":"plan","plan_id":"p4","student_name":"학생","phone":"010-1111-2222","complex":"단지","consent":true}';
  r jsonb; o jsonb; c jsonb;
begin
  c := api_catalog();
  assert jsonb_array_length(c->'regions') >= 4 and (c->>'offline_surcharge')::int = 10000, '카탈로그 권역·추가금';

  -- 온라인만: 두 강사 모두 선택 가능, 각 3칸
  o := api_teacher_options('피아노','plan','p4', null);
  assert jsonb_array_length(o) = 2 and (o->0->>'name') = '동부강사' and (o->0->>'free_slots')::int = 3, '강사 목록(온라인)';
  -- 동부 장소 대면: 동부강사만
  o := api_teacher_options('피아노','plan','p4', ve);
  assert jsonb_array_length(o) = 1 and (o->0->>'name') = '동부강사', '권역 매칭';

  -- 검증 오류
  begin perform api_submit_application(base || '{"slots":[119],"offline_per_month":1}'); raise exception 'X';
  exception when others then assert sqlerrm = 'VENUE_REQUIRED', sqlerrm; end;
  begin perform api_submit_application(base || '{"slots":[119],"offline_per_month":2,"plan_id":"p2"}' || jsonb_build_object('venue_id', ve)); raise exception 'X';
  exception when others then assert sqlerrm = 'INVALID_OFFLINE', sqlerrm; end;
  begin perform api_submit_application(base || '{"slots":[119],"offline_per_month":1,"pay_type":"coupon","coupon_id":"c4"}' || jsonb_build_object('venue_id', ve)); raise exception 'X';
  exception when others then assert sqlerrm = 'INVALID_OFFLINE', sqlerrm; end;
  -- 서부 장소인데 동부강사 지정 → 불가
  begin perform api_submit_application(base || '{"slots":[119],"offline_per_month":1}' || jsonb_build_object('venue_id', vw, 'teacher_id', t1)); raise exception 'X';
  exception when others then assert sqlerrm = 'TEACHER_NOT_AVAILABLE', sqlerrm; end;

  -- 동부 장소 월 1회 대면, 119 → 동부강사, 금액 = 60,000×4×0.95 + 10,000
  r := api_submit_application(base || '{"slots":[119],"offline_per_month":1}' || jsonb_build_object('venue_id', ve));
  assert (r->>'teacher_id')::uuid = t1 and (r->>'amount')::int = 238000, '대면 신청: ' || r::text;
  assert (r->'venue'->>'name') like '%예시%', '장소 반환';
end $$;
reset role;

-- 디렉터: 동부강사를 서부에도 배정 → 서부 장소 120시 대면은 이동 버퍼(119시 동부 대면) 때문에 동부강사 불가
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
do $$
begin
  perform api_admin_save_teacher(current_setting('test.t1')::uuid,
    jsonb_build_object('name','동부강사','instruments','["피아노"]'::jsonb,'slots','[119,120,121]'::jsonb,
                       'regions', jsonb_build_array(current_setting('test.e'), current_setting('test.w'))));
end $$;
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c1', true);
do $$
declare
  t1 uuid := current_setting('test.t1')::uuid; t2 uuid := current_setting('test.t2')::uuid;
  ve uuid := current_setting('test.ve')::uuid;  vw uuid := current_setting('test.vw')::uuid;
  base jsonb := '{"class_id":"adult","instrument":"피아노","pay_type":"plan","plan_id":"p4","student_name":"학생2","phone":"010-1111-2222","complex":"단지","consent":true}';
  r jsonb; s jsonb;
begin
  -- 동부강사 지정 시 서부 장소 대면 가능 칸: 120은 버퍼로 막히고 121만
  s := api_available_slots_v2('피아노','plan','p4','{}', vw, t1);
  assert (select array_agg((x->>'code')::int order by 1) from jsonb_array_elements(s->'slots') x) = array[121], '버퍼 칸: ' || s::text;
  begin perform api_submit_application(base || '{"slots":[120],"offline_per_month":1}' || jsonb_build_object('venue_id', vw, 'teacher_id', t1)); raise exception 'X';
  exception when others then assert sqlerrm = 'TEACHER_NOT_AVAILABLE', sqlerrm; end;
  -- 자동 배정이면 서부강사
  r := api_submit_application(base || '{"slots":[120],"offline_per_month":1}' || jsonb_build_object('venue_id', vw));
  assert (r->>'teacher_id')::uuid = t2, '자동 배정 → 서부강사';
  -- 같은 동부 장소의 120 대면은 버퍼 문제 없음 / 온라인은 장소 무관
  r := api_submit_application(base || '{"slots":[120]}' || jsonb_build_object('teacher_id', t1));
  assert (r->>'teacher_id')::uuid = t1 and (r->>'chosen_teacher')::boolean and (r->>'amount')::int = 228000, '온라인 지정: ' || r::text;

  r := api_my_applications();
  assert jsonb_array_length(r) = 3, '내 신청 3건';
  assert exists (select 1 from jsonb_array_elements(r) x where (x->>'offline_per_month')::int = 1 and x->>'venue_name' is not null), '내 신청 장소';
end $$;
reset role;

-- 디렉터: 신청 목록에 장소, 이동 후보는 같은 권역 강사만
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
do $$
declare a jsonb; app uuid;
begin
  a := api_admin_applications('all');
  assert exists (select 1 from jsonb_array_elements(a) x where x->>'venue_name' is not null and (x->>'offline_per_month')::int = 1), '관리 목록 장소';
  select (x->>'id')::uuid into app from jsonb_array_elements(a) x
   where x->>'teacher_name' = '동부강사' and (x->>'offline_per_month')::int = 1;
  assert jsonb_array_length(api_admin_move_options(app)) = 0, '동부 대면 신청은 서부강사로 못 옮김';
  perform api_admin_save_finance('{"offline_surcharge":15000}');
  assert (api_catalog()->>'offline_surcharge')::int = 15000, '추가금 저장';
end $$;
reset role;

-- 비로그인: 강사 목록·칸 조회 가능, 관리 API 불가
set local role anon;
select set_config('request.jwt.claim.sub', '', true);
do $$
begin
  assert jsonb_array_length(api_teacher_options('피아노','plan','p4', null)) >= 1, 'anon 강사 목록';
  begin perform api_admin_places(); raise exception 'X'; exception when insufficient_privilege then null; end;
  begin perform * from venue; raise exception 'X'; exception when insufficient_privilege then null; end;
  begin perform fn_buffer_ok(gen_random_uuid(), 119, null); raise exception 'X'; exception when insufficient_privilege then null; end;
end $$;
reset role;

select '하이브리드 테스트 통과' as result;
rollback;
