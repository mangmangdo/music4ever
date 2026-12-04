-- =====================================================================
-- 스모크 테스트 — 실제 데이터를 남기지 않음 (마지막에 ROLLBACK)
-- psql -v ON_ERROR_STOP=1 -f sql/99_smoke_test.sql
-- =====================================================================
begin;

-- 강사 2명: 김(평점 4.8)·이(평점 4.2), 둘 다 피아노, 화 19시·목 19시 가능
select fn_save_teacher('m-kim', null, '{"name":"김강사","instruments":["피아노"],"slots":[119,319]}');
select fn_save_teacher('m-lee', null, '{"name":"이강사","instruments":["피아노","바이올린"],"slots":[119,120]}');
update teacher set approved = true;
update teacher set rating = 4.8 where member_id = 'm-kim';
update teacher set rating = 4.2 where member_id = 'm-lee';

do $$
declare r jsonb; n int;
begin
  -- 1) 화 19시 매주 레슨 → 랭킹 1위 김강사 배정
  r := fn_submit_application('s1', '{"class_id":"adult","instrument":"피아노","pay_type":"plan","plan_id":"p4","slots":[119],
        "student_name":"수강생1","phone":"010-1111-2222","complex":"테스트단지","consent":true}');
  assert r->>'teacher_name' = '김강사', '1위 강사에게 배정되어야 함';
  assert (r->>'amount')::int = 228000, '성인 주1회 = 60,000×4×0.95';

  -- 2) 같은 화 19시 매주 레슨 → 김강사는 찼으므로 이강사 배정 (겹침 없음)
  r := fn_submit_application('s2', '{"class_id":"adult","instrument":"피아노","pay_type":"plan","plan_id":"p4","slots":[119],
        "student_name":"수강생2","phone":"010-1111-3333","complex":"테스트단지","consent":true}');
  assert r->>'teacher_name' = '이강사', '빈 강사에게 배정되어야 함';

  -- 3) 세 번째 화 19시 → 가능한 강사 없음
  begin
    perform fn_submit_application('s3', '{"class_id":"adult","instrument":"피아노","pay_type":"plan","plan_id":"p4","slots":[119],
        "student_name":"수강생3","phone":"010-1111-4444","complex":"테스트단지","consent":true}');
    raise exception 'should not reach';
  exception when others then
    assert sqlerrm = 'SLOT_TAKEN', '마감된 칸은 SLOT_TAKEN: ' || sqlerrm;
  end;

  -- 4) 격주반 2명은 같은 칸(김강사 목 19시)에 A주/B주로 함께 배정
  perform fn_submit_application('s4', '{"class_id":"kid","instrument":"피아노","pay_type":"plan","plan_id":"p2","slots":[319],
        "student_name":"아동1","guardian_name":"보호자1","phone":"010-2222-1111","complex":"테스트단지","consent":true,"guardian_consent":true}');
  perform fn_submit_application('s5', '{"class_id":"kid","instrument":"피아노","pay_type":"plan","plan_id":"p2","slots":[319],
        "student_name":"아동2","guardian_name":"보호자2","phone":"010-2222-3333","complex":"테스트단지","consent":true,"guardian_consent":true}');
  select count(*) into n from booking where dow = 3 and hour = 19;
  assert n = 2, '격주 A/B 두 건';

  -- 5) 동의 누락은 거부
  begin
    perform fn_submit_application('s6', '{"class_id":"kid","instrument":"피아노","pay_type":"plan","plan_id":"p2","slots":[120],
        "student_name":"아동3","guardian_name":"보호자3","phone":"010-2222-4444","complex":"테스트단지","consent":true}');
    raise exception 'should not reach';
  exception when others then
    assert sqlerrm = 'GUARDIAN_CONSENT_REQUIRED', sqlerrm;
  end;

  -- 6) 취소하면 칸이 다시 열림
  perform fn_cancel_application((select id from application where member_id = 's1'), 's1');
  select count(*) into n from fn_available_slots('피아노', true, '{}') where code = 119;
  assert n = 1, '취소 후 화 19시 다시 예약 가능';

  -- 7) 강사가 예약된 칸을 닫으려 해도 유지됨
  r := fn_save_teacher('m-lee', null, '{"name":"이강사","instruments":["피아노","바이올린"],"slots":[120]}');
  assert (r->'kept_booked_slots') @> '[119]'::jsonb, '예약 칸은 유지';

  -- 8) 운영 지표 계산
  perform * from v_ops_kpi;
  raise notice '스모크 테스트 통과';
end $$;

select id, name, approved, rating, students, points, rank_no from v_teacher_ranking order by rank_no;
select teacher_name, code, week, student_name from v_schedule where application_id is not null order by teacher_name, code, week;
select active_students, pipeline_students, pipeline_revenue, bep_students, weekly_lessons, utilization from v_ops_kpi;

rollback;
