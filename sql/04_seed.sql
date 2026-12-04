-- =====================================================================
-- 초기 설정값 — 손익분기 엑셀 모델(레슨비표·가정 시트)과 동일
-- 강사·신청 데이터는 넣지 않음 (실제 등록으로 채움)
-- =====================================================================

insert into lesson_class (id, name, target, minutes, unit_price, sort) values
  ('kid',   '아동 취미반',   '초등 · 입문~초급',   30, 40000, 1),
  ('teen',  '청소년 취미반', '중고등 · 초급~중급', 40, 50000, 2),
  ('adult', '성인 취미반',   '성인 · 입문~초급',   50, 60000, 3),
  ('adv',   '성인 심화반',   '성인 · 중급 이상',   60, 80000, 4)
on conflict (id) do update set name = excluded.name, target = excluded.target,
  minutes = excluded.minutes, unit_price = excluded.unit_price, sort = excluded.sort;

insert into lesson_plan (id, name, monthly_count, discount, tempo, sort) values
  ('p2', '격주반',   2, 0.00, 'Andante',  1),
  ('p4', '주 1회반', 4, 0.05, 'Moderato', 2),
  ('p8', '주 2회반', 8, 0.10, 'Allegro',  3)
on conflict (id) do update set name = excluded.name, monthly_count = excluded.monthly_count,
  discount = excluded.discount, tempo = excluded.tempo, sort = excluded.sort;

insert into lesson_coupon (id, name, lesson_count, discount, valid_days, sort) values
  ('c4',  '4회권',   4, 0.00,  45, 1),
  ('c8',  '8회권',   8, 0.05,  75, 2),
  ('c12', '12회권', 12, 0.10, 105, 3)
on conflict (id) do update set name = excluded.name, lesson_count = excluded.lesson_count,
  discount = excluded.discount, valid_days = excluded.valid_days, sort = excluded.sort;

-- 월 고정비 445만원(매니저 1명 기준). 노코드 자동화 + 파트타임 운영 시 2,300,000으로 변경
insert into finance_config (id, fixed_cost, tutor_rate, pg_rate, aptner_share, default_capacity)
values (true, 4450000, 0.66, 0.03, 0.20, 12)
on conflict (id) do update set fixed_cost = excluded.fixed_cost, tutor_rate = excluded.tutor_rate,
  pg_rate = excluded.pg_rate, aptner_share = excluded.aptner_share, default_capacity = excluded.default_capacity,
  updated_at = now();

insert into instrument (name, sort) values
  ('피아노', 1), ('바이올린', 2), ('비올라', 3), ('첼로', 4), ('플루트', 5), ('클라리넷', 6), ('클래식 기타', 7)
on conflict (name) do nothing;
