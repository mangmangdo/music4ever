-- =====================================================================
-- 디렉터(관리자) 지정 — 웹사이트에서 이메일로 한 번 로그인한 뒤 실행
-- 아래 이메일을 디렉터 이메일로 바꾸세요.
-- =====================================================================
insert into app_admin (user_id, email)
select id, email from auth.users where email = 'director@example.com'
on conflict (user_id) do nothing;

-- 확인: 1행이 나오면 성공
select * from app_admin;
