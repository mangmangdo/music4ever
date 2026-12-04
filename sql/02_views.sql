-- =====================================================================
-- 조회용 뷰 — 랭킹·시간표·운영 지표 (엑셀 손익 모델과 같은 산식)
-- =====================================================================

-- 강사별 담당 수강생 수 (취소되지 않은 신청 기준, 예약 보유 건)
create or replace view v_teacher_load as
select t.id as teacher_id,
       count(distinct b.application_id)::int as students,
       count(b.*)::int                       as booked_halfslots   -- A/B 주 단위 칸 수
from teacher t
left join booking b on b.teacher_id = t.id
group by t.id;

-- 강사 랭킹: 포인트 = 평점×20 + 담당 수강생×5
create or replace view v_teacher_ranking as
select t.id,
       t.name,
       t.member_id,
       t.intro,
       t.approved,
       t.rating,
       coalesce(t.capacity, f.default_capacity)::int                      as capacity,
       l.students,
       l.booked_halfslots,
       (select count(*)::int from teacher_slot s where s.teacher_id = t.id) as open_slots,
       round(t.rating * 20 + l.students * 5)::int                          as points,
       array(select ti.instrument from teacher_instrument ti
             where ti.teacher_id = t.id order by ti.instrument)            as instruments,
       case when t.approved then
         rank() over (partition by t.approved order by t.rating * 20 + l.students * 5 desc)
       end::int                                                            as rank_no
from teacher t
join v_teacher_load l on l.teacher_id = t.id
cross join finance_config f;

-- 신청 상세 (관리자 화면용)
create or replace view v_application_admin as
select a.*,
       c.name  as class_name,
       c.minutes,
       coalesce(p.name, k.name) as pay_name,
       t.name  as teacher_name,
       coalesce((
         select string_agg(
                  (array['월','화','수','목','금','토','일'])[x.dow + 1] || ' ' || x.hour || ':00'
                  || case when x.weeks = 1 then ' (' || x.wk || '주)' else '' end,
                  ', ' order by x.dow, x.hour)
         from (select b.dow, b.hour, count(*) as weeks, min(b.week) as wk
               from booking b where b.application_id = a.id
               group by b.dow, b.hour) x
       ), '') as slot_label,
       array(select distinct (b.dow * 100 + b.hour)::int from booking b where b.application_id = a.id) as slot_codes
from application a
join lesson_class c on c.id = a.class_id
left join lesson_plan p   on p.id = a.plan_id
left join lesson_coupon k on k.id = a.coupon_id
left join teacher t       on t.id = a.teacher_id;

-- 주간 시간표 (강사 × 요일 × 시간 × 주차)
create or replace view v_schedule as
select s.teacher_id,
       t.name as teacher_name,
       s.dow, s.hour,
       (s.dow * 100 + s.hour)::int as code,
       b.week,
       b.application_id,
       a.student_name,
       a.instrument
from teacher_slot s
join teacher t on t.id = s.teacher_id
left join booking b     on b.teacher_id = s.teacher_id and b.dow = s.dow and b.hour = s.hour
left join application a on a.id = b.application_id;

-- 운영 지표 + 손익분기 (1행)
create or replace view v_ops_kpi as
with f as (select * from finance_config),
     live as (select * from application where status <> 'canceled'),
     act  as (select * from application where status = 'active'),
     unit as (
       select coalesce((select avg(amount) from live), 215063)::numeric as avg_amount  -- 데이터 없을 때 엑셀 기본값
     ),
     cap as (
       select coalesce(sum(r.open_slots), 0) * 2 as open_halfslots,
              coalesce(sum(r.booked_halfslots), 0) as booked_halfslots
       from v_teacher_ranking r where r.approved
     )
select
  (select count(*) from act)::int                                         as active_students,
  (select count(*) from live where status in ('trial','matched'))::int     as pipeline_students,
  (select coalesce(sum(amount), 0) from act)::bigint                       as active_revenue,
  (select coalesce(sum(amount), 0) from live where status in ('trial','matched'))::bigint as pipeline_revenue,
  round((select coalesce(sum(amount), 0) from act) * (1 - f.tutor_rate - f.pg_rate) * (1 - f.aptner_share))::bigint as contribution,
  round((select coalesce(sum(amount), 0) from act) * (1 - f.tutor_rate - f.pg_rate) * (1 - f.aptner_share) - f.fixed_cost)::bigint as operating_profit,
  f.fixed_cost,
  round(unit.avg_amount)::int                                              as avg_amount,
  round(unit.avg_amount * (1 - f.tutor_rate - f.pg_rate) * (1 - f.aptner_share))::int as contribution_per_student,
  ceil(f.fixed_cost / nullif(unit.avg_amount * (1 - f.tutor_rate - f.pg_rate) * (1 - f.aptner_share), 0))::int as bep_students,
  round(cap.booked_halfslots / 2.0, 1)                                     as weekly_lessons,
  case when cap.open_halfslots > 0 then round(cap.booked_halfslots::numeric / cap.open_halfslots, 4) else 0 end as utilization
from f, unit, cap;
