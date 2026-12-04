-- CI 전용: 웹 API 권한 테스트 (auth_stub.sql, 01~06 적용 후 실행). 끝에서 ROLLBACK.
\set ON_ERROR_STOP 1
begin;
insert into auth.users values
  ('00000000-0000-0000-0000-00000000000a', 'director@test.kr'),
  ('00000000-0000-0000-0000-00000000000b', 'teacher@test.kr'),
  ('00000000-0000-0000-0000-00000000000c', 'parent@test.kr');
insert into app_admin (user_id, email) values ('00000000-0000-0000-0000-00000000000a', 'director@test.kr');

-- 1) 로그인 전(anon): 상품 조회 가능, 테이블·내부 함수·신청 불가
set local role anon;
select set_config('request.jwt.claim.sub', '', true);
do $$
declare ok boolean;
begin
  assert jsonb_array_length(api_catalog()->'classes') = 4, 'anon catalog';
  begin perform * from teacher; raise exception 'X'; exception when insufficient_privilege then null; end;
  begin perform fn_cancel_application(gen_random_uuid(), null); raise exception 'X'; exception when insufficient_privilege then null; end;
  begin perform api_submit_application('{}'); raise exception 'X'; exception when insufficient_privilege then null; end;
  begin perform api_admin_kpi(); raise exception 'X'; exception when insufficient_privilege then null; end;
end $$;
reset role;

-- 2) 강사 본인 등록 (승인 전에는 배정 대상 아님)
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', true);
do $$
begin
  perform api_save_my_teacher('{"name":"박강사","intro":"음대 졸업","instruments":["피아노"],"slots":[119,120]}');
  assert (api_my_teacher()->>'approved')::boolean = false, '승인 전';
  assert jsonb_array_length(api_available_slots('피아노','plan','p4','{}')->'slots') = 0, '미승인 강사는 노출 안 됨';
  begin perform api_admin_kpi(); raise exception 'X'; exception when others then assert sqlerrm = 'FORBIDDEN', sqlerrm; end;
  assert (api_me()->>'is_teacher')::boolean, 'is_teacher';
end $$;
reset role;

-- 3) 디렉터가 승인
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', true);
do $$
declare t uuid;
begin
  assert (api_me()->>'is_admin')::boolean, 'admin';
  select (x->>'id')::uuid into t from jsonb_array_elements(api_admin_teachers()) x limit 1;
  perform api_admin_update_teacher(t, true, 4.5, 10);
end $$;
reset role;

-- 4) 학부모 신청 → 자동 배정, 내 신청 조회, 다른 사람 신청 취소 불가
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000c', true);
do $$
declare r jsonb; s jsonb;
begin
  s := api_available_slots('피아노','plan','p4','{}');
  assert jsonb_array_length(s->'slots') = 2, '승인 후 2칸 노출';
  assert (api_available_slots('피아노','plan','p4','{119}')->'best'->>'name') = '박강사', '배정 예정 강사';
  begin
    perform api_submit_application('{"class_id":"teen","instrument":"피아노","pay_type":"plan","plan_id":"p4","slots":[119],
      "student_name":"학생","guardian_name":"부모","phone":"010 1234 5678","complex":"단지","consent":true}');
  end;
  r := api_my_applications();
  assert jsonb_array_length(r) = 1 and r->0->>'teacher_name' = '박강사', '내 신청';
  begin
    perform api_submit_application('{"class_id":"adult","instrument":"피아노","pay_type":"plan","plan_id":"p4","slots":[120],
      "student_name":"학생2","phone":"12345","complex":"단지","consent":true}');
    raise exception 'X';
  exception when others then assert sqlerrm = 'INVALID_PHONE', sqlerrm; end;
  begin perform api_admin_applications('all'); raise exception 'X'; exception when others then assert sqlerrm = 'FORBIDDEN', sqlerrm; end;
end $$;
reset role;

-- 5) 다른 회원(강사 계정)이 남의 신청 취소 시도 → 거부
select set_config('test.app', (select id::text from application limit 1), true);
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', true);
do $$
declare a uuid := current_setting('test.app')::uuid;
begin
  begin perform api_cancel_my_application(a); raise exception 'X'; exception when others then assert sqlerrm = 'NOT_FOUND', sqlerrm; end;
  assert jsonb_array_length(api_my_teacher()->'booked') = 2, '강사 화면에 A/B 예약 표시';
end $$;
reset role;

-- 6) 디렉터: 지표·상태 변경·가격 저장
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', true);
do $$
declare a uuid;
begin
  select (x->>'id')::uuid into a from jsonb_array_elements(api_admin_applications('all')) x limit 1;
  perform api_admin_set_status(a, 'active', '체험 완료');
  assert (api_admin_kpi()->'kpi'->>'active_students')::int = 1, 'KPI active';
  perform api_admin_save_finance('{"fixed_cost":2300000}');
  assert (api_admin_kpi()->'finance'->>'fixed_cost')::int = 2300000, 'finance';
  perform api_admin_save_pricing('{"classes":[{"id":"adult","unit_price":65000}]}');
  assert (select (c->>'unit_price')::int from jsonb_array_elements(api_catalog()->'classes') c where c->>'id' = 'adult') = 65000, 'pricing';
  perform api_admin_save_teacher(null, '{"name":"계정없는강사","instruments":["첼로"],"slots":[310]}');
  assert jsonb_array_length(api_available_slots('첼로','plan','p4','{}')->'slots') = 1, '관리자 등록 강사 자동 승인';
  perform api_admin_cancel(a);
  assert jsonb_array_length(api_available_slots('피아노','plan','p4','{}')->'slots') = 2, '취소 후 반환';
  raise notice 'API 권한 테스트 통과';
end $$;
reset role;
rollback;
