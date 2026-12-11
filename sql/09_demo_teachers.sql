-- 동물원 클래식 — 데모 강사 6명 (가상 인물, 시연용)
-- Supabase SQL Editor 새 창에 이 파일만 붙여넣고 Run. 여러 번 실행해도 안전합니다.
-- 실제 강사 모집 후에는 맨 아래 「데모 강사 삭제」 부분만 실행해서 지우세요.

begin;

with t(id, name, intro, rating, instruments, slots, zoom) as (values
  ('d0000000-0000-4000-8000-000000000001'::uuid, '김서연 (데모)',
   '서울대 음대 피아노과 졸업·동 대학원 석사 | 레슨 8년 | 아동·입시', 4.9,
   array['피아노'], array[017,018,019,020,217,218,219,220,410,411,510,511], 'https://zoom.us/j/9000000001'),
  ('d0000000-0000-4000-8000-000000000002'::uuid, '이준호 (데모)',
   '연세대 음대 피아노과·독일 쾰른 음대 석사 | 성인 취미 레슨 6년', 4.7,
   array['피아노'], array[119,120,121,319,320,321,509,510,511,609,610], 'https://zoom.us/j/9000000002'),
  ('d0000000-0000-4000-8000-000000000003'::uuid, '박지민 (데모)',
   '한양대 음대 피아노과 졸업 | 음악학원 강사 5년 | 초등 전문', 4.5,
   array['피아노'], array[015,016,017,115,116,117,215,216,217,315,316,317,415,416], 'https://zoom.us/j/9000000003'),
  ('d0000000-0000-4000-8000-000000000004'::uuid, '최유나 (데모)',
   '한국예술종합학교 기악과(바이올린) | 시립교향악단 객원 | 레슨 7년', 4.8,
   array['바이올린','비올라'], array[018,019,020,218,219,220,418,419,510,511,512], 'https://zoom.us/j/9000000004'),
  ('d0000000-0000-4000-8000-000000000005'::uuid, '정다은 (데모)',
   '이화여대 음대 첼로 전공·미국 맨해튼 음대 석사 | 레슨 4년', 4.6,
   array['첼로'], array[010,011,110,111,119,120,319,320,610,611], 'https://zoom.us/j/9000000005'),
  ('d0000000-0000-4000-8000-000000000006'::uuid, '한도윤 (데모)',
   '경희대 음대 플루트 전공 | 오케스트라 단원 3년 | 레슨 5년', 4.4,
   array['플루트','클라리넷'], array[118,119,120,318,319,320,509,510,511], 'https://zoom.us/j/9000000006')
), up as (
  insert into teacher (id, name, intro, approved, rating, zoom_url)
  select id, name, intro, true, rating, zoom from t
  on conflict (id) do update set name = excluded.name, intro = excluded.intro,
    approved = true, rating = excluded.rating, zoom_url = excluded.zoom_url
  returning id
), ins_i as (
  insert into teacher_instrument (teacher_id, instrument)
  select t.id, unnest(t.instruments) from t
  on conflict do nothing
)
insert into teacher_slot (teacher_id, dow, hour)
select t.id, s / 100, s % 100 from t, unnest(t.slots) s
on conflict do nothing;

commit;

-- 확인: 랭킹 순서대로 6명이 보이면 성공
select rank_no, name, points from v_teacher_ranking
where id::text like 'd0000000-%' order by rank_no;

/* ── 데모 강사 삭제 (실제 운영 전에 이 부분만 선택해서 실행) ──
delete from application where teacher_id::text like 'd0000000-%';
delete from teacher     where id::text like 'd0000000-%';
*/
