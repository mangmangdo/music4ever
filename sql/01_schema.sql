-- =====================================================================
-- 모닝 클래식 레슨 — 데이터베이스 스키마 (PostgreSQL 15+ / Supabase)
-- 실행 순서: 01_schema → 02_functions → 03_views → 04_seed → 05_security
-- 슬롯 코드: dow*100 + hour  (dow 0=월 … 6=일, 예: 119 = 화요일 19시)
-- 핵심 원칙: 같은 강사·요일·시간·주차(A/B)에는 예약이 1건만 존재 (booking PK)
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- 운영 설정 ----------
create table if not exists lesson_class (
  id          text primary key,                     -- kid / teen / adult / adv
  name        text not null,
  target      text not null default '',
  minutes     smallint not null check (minutes between 10 and 180),
  unit_price  integer  not null check (unit_price >= 0),   -- 회당 단가(원)
  sort        smallint not null default 0,
  active      boolean  not null default true
);

create table if not exists lesson_plan (                   -- 월정액 플랜
  id            text primary key,                   -- p2 / p4 / p8
  name          text not null,
  monthly_count smallint not null check (monthly_count between 1 and 20),
  discount      numeric(5,4) not null default 0 check (discount >= 0 and discount < 0.9),
  tempo         text not null default '',
  sort          smallint not null default 0,
  active        boolean  not null default true
);

create table if not exists lesson_coupon (                 -- 쿠폰(회차권)
  id           text primary key,
  name         text not null,
  lesson_count smallint not null check (lesson_count between 1 and 50),
  discount     numeric(5,4) not null default 0 check (discount >= 0 and discount < 0.9),
  valid_days   smallint not null check (valid_days between 7 and 730),
  sort         smallint not null default 0,
  active       boolean  not null default true
);

create table if not exists finance_config (                -- 손익 가정 (1행만 존재)
  id               boolean primary key default true check (id),
  fixed_cost       integer      not null check (fixed_cost >= 0),        -- 월 고정비
  tutor_rate       numeric(5,4) not null check (tutor_rate between 0 and 0.95),
  pg_rate          numeric(5,4) not null check (pg_rate between 0 and 0.2),
  aptner_share     numeric(5,4) not null check (aptner_share between 0 and 0.8),
  default_capacity smallint     not null default 12 check (default_capacity between 1 and 100),
  updated_at       timestamptz  not null default now()
);

create table if not exists instrument (
  name text primary key,
  sort smallint not null default 0
);

-- ---------- 강사 ----------
create table if not exists teacher (
  id          uuid primary key default gen_random_uuid(),
  member_id   text unique,                           -- Wix 회원 ID (계정 없는 강사는 NULL)
  name        text not null check (length(trim(name)) > 0),
  intro       text not null default '',
  approved    boolean not null default false,        -- 디렉터 승인 후 배정 대상
  rating      numeric(2,1) not null default 4.0 check (rating between 1 and 5),
  capacity    smallint check (capacity between 1 and 100),   -- NULL이면 finance_config.default_capacity
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists teacher_instrument (
  teacher_id uuid not null references teacher(id) on delete cascade,
  instrument text not null references instrument(name) on update cascade,
  primary key (teacher_id, instrument)
);

-- 강사가 "레슨 가능"으로 연 시간 (기존 개인 일정은 열지 않음)
create table if not exists teacher_slot (
  teacher_id uuid     not null references teacher(id) on delete cascade,
  dow        smallint not null check (dow between 0 and 6),
  hour       smallint not null check (hour between 6 and 23),
  primary key (teacher_id, dow, hour)
);

-- ---------- 수강 신청 ----------
create table if not exists application (
  id                  uuid primary key default gen_random_uuid(),
  member_id           text not null,                 -- 신청한 Wix 회원 ID
  status              text not null check (status in ('trial','matched','active','canceled')),
  class_id            text not null references lesson_class(id),
  instrument          text not null references instrument(name) on update cascade,
  level               text not null default '',
  pay_type            text not null check (pay_type in ('plan','coupon')),
  plan_id             text references lesson_plan(id),
  coupon_id           text references lesson_coupon(id),
  monthly_lessons     smallint not null,
  amount              integer  not null check (amount >= 0),   -- 신청 시점 확정 금액(원)
  weekly              boolean  not null,             -- false = 격주
  teacher_id          uuid references teacher(id),
  trial               boolean  not null default true,
  student_name        text not null,
  guardian_name       text not null default '',
  phone               text not null,
  complex             text not null,
  dong                text not null default '',
  note                text not null default '',
  admin_memo          text not null default '',
  consent_at          timestamptz not null,
  guardian_consent_at timestamptz,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  check ((pay_type = 'plan' and plan_id is not null) or (pay_type = 'coupon' and coupon_id is not null))
);
create index if not exists application_member_idx  on application(member_id);
create index if not exists application_status_idx  on application(status);
create index if not exists application_teacher_idx on application(teacher_id);

-- ---------- 예약 (이중 예약 방지의 핵심) ----------
-- 매주 레슨 = A·B 두 행, 격주 레슨 = A 또는 B 한 행
create table if not exists booking (
  teacher_id     uuid     not null,
  dow            smallint not null,
  hour           smallint not null,
  week           char(1)  not null check (week in ('A','B')),
  application_id uuid     not null references application(id) on delete cascade,
  created_at     timestamptz not null default now(),
  primary key (teacher_id, dow, hour, week),
  foreign key (teacher_id, dow, hour) references teacher_slot(teacher_id, dow, hour) on delete restrict
);
create index if not exists booking_app_idx on booking(application_id);

-- ---------- updated_at 자동 갱신 ----------
create or replace function trg_touch() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;

drop trigger if exists touch_teacher on teacher;
create trigger touch_teacher before update on teacher for each row execute function trg_touch();
drop trigger if exists touch_application on application;
create trigger touch_application before update on application for each row execute function trg_touch();
