/* 동물원 클래식 — GitHub Pages + Supabase
   모든 데이터 처리는 Supabase의 api_* 함수가 담당합니다(sql/06_web_api.sql). */
(() => {
"use strict";
const CFG = window.APP_CONFIG || {};
const URL_ = String(CFG.SUPABASE_URL || "").replace(/\/+$/, "");
const KEY = String(CFG.SUPABASE_KEY || "");
const CONFIGURED = /^https:\/\/.+/.test(URL_) && !URL_.includes("YOUR-PROJECT") && KEY && !KEY.includes("YOUR_KEY");

const DAYS = ["월", "화", "수", "목", "금", "토", "일"];
const HOURS = [9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21];
const LEVELS = ["처음 배워요", "1년 미만", "1~3년", "3년 이상"];
const STATUS = { trial: { l: "체험레슨 예정", t: "warn" }, matched: { l: "강사 배정 완료", t: "ac" }, active: { l: "수강 중", t: "ok" }, canceled: { l: "취소됨", t: "mu" } };
const MSG = {
  SLOT_TAKEN: "방금 다른 신청이 그 시간을 예약했습니다. 다른 시간을 골라 주세요.",
  SLOT_COUNT_MISMATCH: "선택한 플랜에 맞게 레슨 시간을 골라 주세요.",
  CONSENT_REQUIRED: "개인정보 수집·이용에 동의해야 신청할 수 있습니다.",
  GUARDIAN_CONSENT_REQUIRED: "만 14세 미만은 법정대리인 동의가 필요합니다.",
  GUARDIAN_NAME_REQUIRED: "아동·청소년반은 보호자 이름이 필요합니다.",
  REQUIRED_FIELD_MISSING: "수강생 이름, 연락처, 단지명을 모두 입력해 주세요.",
  INVALID_PRODUCT: "반 또는 결제 방식을 다시 선택해 주세요.",
  INVALID_PHONE: "연락처를 010-1234-5678 형식으로 입력해 주세요.",
  LOGIN_REQUIRED: "로그인이 필요합니다.",
  NOT_FOUND: "해당 내용을 찾지 못했습니다.",
  TEACHER_NOT_AVAILABLE: "그 강사는 같은 시간에 비어 있지 않습니다.",
  NAME_REQUIRED: "이름을 입력해 주세요.",
  INVALID_STATUS: "바꿀 수 없는 상태입니다.",
  FORBIDDEN: "관리자만 할 수 있습니다.",
  VENUE_REQUIRED: "대면 레슨 장소를 골라 주세요.",
  INVALID_OFFLINE: "대면 레슨은 월정액에서만 고를 수 있고, 격주반은 월 1회까지입니다.",
  REGION_REQUIRED: "장소의 권역을 골라 주세요.",
  INVALID_ZOOM_URL: "Zoom 링크는 https://로 시작하는 zoom.us 주소여야 합니다. Zoom 앱의 ‘초대 링크 복사’로 붙여넣어 주세요.",
};

/* ---------------- 유틸 ---------------- */
const $ = (s) => document.querySelector(s);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const won = (n) => Math.round(Number(n) || 0).toLocaleString("ko-KR") + "원";
const man = (n) => Math.round((Number(n) || 0) / 10000).toLocaleString("ko-KR") + "만원";
const pct = (n) => Math.round((Number(n) || 0) * 1000) / 10 + "%";
const slotLabel = (c) => `${DAYS[Math.floor(c / 100)]} ${c % 100}:00`;
const fmtD = (iso) => { const d = new Date(iso); return isNaN(d) ? "" : `${d.getMonth() + 1}/${d.getDate()} ${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`; };
let toastT;
function toast(m) { const t = $("#toast"); t.textContent = m; t.hidden = false; clearTimeout(toastT); toastT = setTimeout(() => (t.hidden = true), 3200); }
const store = {
  get(k) { try { return JSON.parse(localStorage.getItem(k)); } catch { return null; } },
  set(k, v) { try { v == null ? localStorage.removeItem(k) : localStorage.setItem(k, JSON.stringify(v)); } catch {} },
};
const msgOf = (e) => MSG[e && e.code] || (e && e.code && /^[A-Z_]+$/.test(e.code) ? e.code : "처리하지 못했습니다. 잠시 후 다시 시도해 주세요.");

/* ---------------- 로그인 (Supabase Auth, 이메일 링크) ---------------- */
let session = store.get("mcl.session");
function jwtPayload(t) { try { return JSON.parse(decodeURIComponent(escape(atob(t.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"))))); } catch { return {}; } }
function setSession(s) {
  if (s && s.access_token) {
    const p = jwtPayload(s.access_token);
    session = { access_token: s.access_token, refresh_token: s.refresh_token, expires_at: Number(s.expires_at) || p.exp, email: p.email || (s.user && s.user.email) || "" };
  } else session = null;
  store.set("mcl.session", session);
}
function authHeaders(withUser = true) {
  const h = { apikey: KEY, "Content-Type": "application/json" };
  if (withUser && session && session.access_token) h.Authorization = `Bearer ${session.access_token}`;
  else if (!KEY.startsWith("sb_")) h.Authorization = `Bearer ${KEY}`;   // 예전 anon 키(JWT)일 때만
  return h;
}
async function refreshIfNeeded() {
  if (!session || !session.refresh_token) return;
  if (session.expires_at && session.expires_at - Date.now() / 1000 > 60) return;
  const r = await fetch(`${URL_}/auth/v1/token?grant_type=refresh_token`, { method: "POST", headers: authHeaders(false), body: JSON.stringify({ refresh_token: session.refresh_token }) });
  if (r.ok) setSession(await r.json()); else setSession(null);
}
function captureRedirect() {
  const h = location.hash.slice(1);
  if (!h.includes("access_token=") && !h.includes("error=")) return false;
  const q = new URLSearchParams(h);
  if (q.get("access_token")) { setSession({ access_token: q.get("access_token"), refresh_token: q.get("refresh_token"), expires_at: q.get("expires_at") }); toast("로그인되었습니다"); }
  else toast("로그인 링크가 만료되었거나 이미 사용되었습니다. 다시 요청해 주세요.");
  const back = store.get("mcl.after") || "apply";
  store.set("mcl.after", null);
  history.replaceState(null, "", location.pathname + location.search + "#" + back);
  return true;
}
async function sendLink(email) {
  const redirect = location.origin + location.pathname;
  const r = await fetch(`${URL_}/auth/v1/otp?redirect_to=${encodeURIComponent(redirect)}`, { method: "POST", headers: authHeaders(false), body: JSON.stringify({ email, create_user: true }) });
  if (!r.ok) { const b = await r.json().catch(() => ({})); throw { code: "AUTH", detail: b.msg || b.error_description || b.message || r.status }; }
}
async function verifyCode(email, token) {
  const r = await fetch(`${URL_}/auth/v1/verify`, { method: "POST", headers: authHeaders(false), body: JSON.stringify({ type: "email", email, token }) });
  const b = await r.json().catch(() => ({}));
  if (!r.ok || !b.access_token) throw { code: "AUTH", detail: b.msg || b.error_description || "코드가 맞지 않습니다" };
  setSession(b);
}
async function logout() {
  try { await fetch(`${URL_}/auth/v1/logout`, { method: "POST", headers: authHeaders(true) }); } catch {}
  setSession(null); me = { logged_in: false, is_admin: false, is_teacher: false }; location.hash = "apply"; render();
}

/* ---------------- API ---------------- */
async function rpc(fn, args = {}) {
  await refreshIfNeeded();
  const r = await fetch(`${URL_}/rest/v1/rpc/${fn}`, { method: "POST", headers: authHeaders(true), body: JSON.stringify(args) });
  const text = await r.text();
  let body = null; try { body = text ? JSON.parse(text) : null; } catch { body = text; }
  if (!r.ok) {
    if (r.status === 401 && session) { setSession(null); throw { code: "LOGIN_REQUIRED" }; }
    throw { code: (body && body.message) || `HTTP_${r.status}` };
  }
  return body;
}

/* ---------------- 상태 ---------------- */
let me = { logged_in: false, is_admin: false, is_teacher: false };
let catalog = null;
let slotInfo = { weekly: true, n_slots: 1, slots: [], best: null };
let lastDone = null, myApps = null, adminApps = null, filter = "all", q = "";
let schedT = "", teachersCache = [];
const form = Object.assign({ classId: "adult", instrument: "", level: LEVELS[0], payType: "plan", planId: "p4", couponId: "c4", slots: [],
  studentName: "", guardianName: "", phone: "", complex: "", dong: "", note: "", trial: true, consent: false, gConsent: false,
  offline: 0, regionId: "", venueId: "", teacherId: "" }, store.get("mcl.draft") || {});
const tEdit = { id: null, admin: false, name: "", intro: "", zoom_url: "", instruments: [], regions: [], open: [], booked: [] };
let teacherOpts = null;
const biweekly = () => form.payType === "plan" && plan(form.planId).monthly_count <= 2;
const venueOf = (id) => (catalog?.venues || []).find((v) => v.id === id);
const regionOf = (id) => (catalog?.regions || []).find((r) => r.id === id);
const venueArg = () => (form.offline > 0 && form.venueId ? form.venueId : null);
const needVenue = () => form.offline > 0 && !venueOf(form.venueId);
const modeLabel = (n, vname) => (n > 0 ? `온라인 + 월 ${n}회 대면${vname ? " · " + vname : ""}` : "온라인 (Zoom)");
function fixMode() {
  if (form.payType !== "plan") form.offline = 0;
  if (biweekly() && form.offline > 1) form.offline = 1;
  if (form.offline > 0) { const v = venueOf(form.venueId); if (!v) form.venueId = ""; if (v) form.regionId = v.region_id; if (!regionOf(form.regionId)) form.regionId = catalog?.regions?.[0]?.id || ""; }
}
const minor = (id) => id === "kid" || id === "teen";
const cls = (id) => catalog.classes.find((c) => c.id === id) || catalog.classes[0];
const plan = (id) => catalog.plans.find((p) => p.id === id) || catalog.plans[0];
const cpn = (id) => catalog.coupons.find((c) => c.id === id) || catalog.coupons[0];
function quote() {
  const c = cls(form.classId);
  if (form.payType === "plan") {
    const p = plan(form.planId), sur = form.offline * (Number(catalog.offline_surcharge) || 0), a = c.unit_price * p.monthly_count * (1 - p.discount) + sur;
    return { a, per: a / p.monthly_count, title: `${p.name} · 월 ${p.monthly_count}회${form.offline ? ` (대면 ${form.offline}회 포함)` : ""}`, disc: +p.discount, lbl: "월 결제액", sur };
  }
  const k = cpn(form.couponId), a = c.unit_price * k.lesson_count * (1 - k.discount);
  return { a, per: a / k.lesson_count, title: `${k.name} · 유효 ${k.valid_days}일`, disc: +k.discount, lbl: "쿠폰 결제액" };
}

/* ---------------- 라우팅 ---------------- */
const V = { apply: "수강 신청", my: "내 레슨", teacher: "강사 시간표", login: "로그인", ops: "운영 현황", schedule: "전체 시간표", manage: "신청 관리", ranking: "강사 랭킹", pricing: "레슨비·손익" };
const ADM = ["ops", "schedule", "manage", "ranking", "pricing"];
const cur = () => { const h = location.hash.slice(1); if (!V[h]) return "apply"; if (ADM.includes(h) && !me.is_admin) return "apply"; return h; };
function chrome() {
  const v = cur(), a = (k) => `<a href="#${k}" ${v === k ? 'aria-current="page"' : ""} ${ADM.includes(k) ? 'class="adm"' : ""}>${V[k]}</a>`;
  $("#tabs").innerHTML = ["apply", "my", "teacher"].map(a).join("") + (me.is_admin ? "<i></i>" + ADM.map(a).join("") : "");
  $("#acct").innerHTML = session ? `<span>${esc(session.email)}</span><button class="btn g sm" id="out" type="button">로그아웃</button>` : `<a class="btn g sm" href="#login">로그인</a>`;
  const o = $("#out"); if (o) o.onclick = logout;
}
function render() {
  chrome();
  if (!CONFIGURED) { $("#app").innerHTML = `<div class="banner bad"><b>설정이 필요합니다.</b> config.js 파일에 Supabase 주소와 공개 키(sb_publishable_…)를 넣어 주세요. README의 3단계를 참고하세요.</div>`; return; }
  const v = cur();
  ({ apply: () => (lastDone ? vDone() : vApply()), my: vMy, teacher: vTeacher, login: vLogin, ops: vOps, schedule: vSched, manage: vManage, ranking: vRank, pricing: vPricing })[v]();
}
addEventListener("hashchange", () => { if (location.hash.includes("access_token=")) return; lastDone = null; render(); scrollTo(0, 0); });
const needLogin = (back, why) => { store.set("mcl.after", back); $("#app").innerHTML = `<section class="hero"><small>로그인 필요</small><h1>${esc(why)}</h1><p>이메일로 받은 링크를 누르면 바로 로그인됩니다. 비밀번호는 없습니다.</p></section>${loginBox()}`; bindLogin(); };

/* ---------------- 로그인 화면 ---------------- */
function loginBox() {
  return `<form class="panel narrow" id="lf" novalidate>
    <label class="field" id="x-email"><span>이메일</span><input type="email" id="email" autocomplete="email" placeholder="name@example.com" value="${esc(store.get("mcl.email") || "")}"><span class="err" id="e-email"></span></label>
    <button class="btn p" type="submit" id="sendBtn">로그인 링크 받기</button>
    <div id="codeBox" hidden class="stack">
      <p class="note">메일함에서 링크를 누르세요. 메일에 6자리 코드가 있으면 아래에 입력해도 됩니다.</p>
      <label class="field"><span>인증 코드 (선택)</span><input type="text" id="code" inputmode="numeric" autocomplete="one-time-code" maxlength="8" placeholder="123456"></label>
      <button class="btn g" type="button" id="codeBtn">코드로 로그인</button>
    </div>
  </form>`;
}
function bindLogin() {
  $("#lf").onsubmit = async (e) => {
    e.preventDefault();
    const em = $("#email").value.trim();
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(em)) { $("#e-email").textContent = "이메일 주소를 확인해 주세요."; return; }
    $("#e-email").textContent = ""; store.set("mcl.email", em);
    if (!store.get("mcl.after")) store.set("mcl.after", "apply");
    const b = $("#sendBtn"); b.disabled = true; b.textContent = "보내는 중…";
    try { await sendLink(em); b.textContent = "링크를 보냈습니다 · 다시 보내기"; $("#codeBox").hidden = false; toast(`${em}로 로그인 링크를 보냈습니다`); }
    catch (err) { b.textContent = "로그인 링크 받기"; $("#e-email").textContent = `보내지 못했습니다: ${err.detail || ""}`; }
    b.disabled = false;
  };
  $("#codeBtn").onclick = async () => {
    try { await verifyCode($("#email").value.trim(), $("#code").value.trim()); await loadMe(); const back = store.get("mcl.after") || "apply"; store.set("mcl.after", null); toast("로그인되었습니다"); location.hash = back; render(); }
    catch (err) { toast(err.detail || "코드가 맞지 않습니다"); }
  };
}
function vLogin() {
  if (session) { location.hash = "apply"; return; }
  $("#app").innerHTML = `<section class="hero"><small>로그인</small><h1>이메일로 로그인</h1><p>수강 신청, 내 레슨 확인, 강사 시간표 등록에 필요합니다. 처음이면 자동으로 가입됩니다.</p></section>${loginBox()}`;
  bindLogin();
}

/* ---------------- 시간표 그리드 ---------------- */
function grid(cellFn, id) {
  let h = `<div class="gwrap"><div class="grid" id="${id}"><div class="hd"></div>${DAYS.map((d) => `<div class="hd">${d}</div>`).join("")}`;
  for (const hr of HOURS) { h += `<div class="hr num">${hr}:00</div>`; for (let d = 0; d < 7; d++) h += cellFn(d * 100 + hr); }
  return h + "</div></div>";
}

/* ---------------- 수강 신청 ---------------- */
function vApply() {
  if (!catalog) { $("#app").innerHTML = `<p class="note">불러오는 중…</p>`; return; }
  if (!catalog.instruments.includes(form.instrument)) form.instrument = catalog.instruments[0];
  const c = cls(form.classId);
  $("#app").innerHTML = `
  <section class="hero"><small>아파트너 입주민 전용</small><h1>집에서 Zoom으로 배우고, 한 달에 한두 번은 선생님을 직접 만나요</h1>
   <p>등록된 강사들의 실제 빈 시간만 보입니다. 강사를 직접 고르거나, 시간만 고르면 그 시간에 비어 있는 강사 중 랭킹이 가장 높은 강사가 자동 배정됩니다. 다른 수강생과 겹치지 않게 즉시 예약됩니다.</p></section>
  <form class="apply" id="f" novalidate>
  <div class="steps">
   <section class="step"><div class="sh"><span class="n">1</span><h2>반 선택</h2><small>회당 단가</small></div>
    <div class="opts">${catalog.classes.map((k) => `<label class="opt"><input type="radio" name="classId" value="${esc(k.id)}" ${form.classId === k.id ? "checked" : ""}><b>${esc(k.name)}</b><span>${esc(k.target)}</span><em class="num">${k.minutes}분 · ${won(k.unit_price)}</em></label>`).join("")}</div></section>
   <section class="step"><div class="sh"><span class="n">2</span><h2>악기와 수준</h2></div><div class="stack">
    <div class="chips">${catalog.instruments.map((i) => `<label class="chip"><input type="radio" name="instrument" value="${esc(i)}" ${form.instrument === i ? "checked" : ""}>${esc(i)}</label>`).join("")}</div>
    <label class="field"><span>현재 수준</span><select id="level">${LEVELS.map((l) => `<option ${form.level === l ? "selected" : ""}>${l}</option>`).join("")}</select></label></div></section>
   <section class="step"><div class="sh"><span class="n">3</span><h2>결제 방식</h2><small id="payFor">${esc(c.name)} 기준</small></div>
    <div class="seg"><label><input type="radio" name="payType" value="plan" ${form.payType === "plan" ? "checked" : ""}>월정액</label><label><input type="radio" name="payType" value="coupon" ${form.payType === "coupon" ? "checked" : ""}>쿠폰(회차권)</label></div>
    <div id="payOpts"></div></section>
   <section class="step"><div class="sh"><span class="n">4</span><h2>수업 방식</h2><small id="modeHint"></small></div>
    <div id="modeBox"></div></section>
   <section class="step"><div class="sh"><span class="n">5</span><h2>강사 선택</h2><small>직접 고르거나 자동 배정</small></div>
    <div id="teacherBox"><p class="note">강사 목록을 불러오는 중…</p></div></section>
   <section class="step"><div class="sh"><span class="n">6</span><h2>레슨 시간 선택</h2><small id="slotHint"></small></div>
    <div id="slotGrid"><p class="note">빈 시간을 불러오는 중…</p></div>
    <div class="legend"><span><i style="background:color-mix(in srgb,var(--ac) 16%,transparent)"></i>예약 가능 (숫자 = 가능 강사 수)</span><span><i style="background:var(--ac)"></i>선택함</span></div></section>
   <section class="step"><div class="sh"><span class="n">7</span><h2>신청자 정보</h2></div><div class="stack">
    <div class="g2"><label class="field" id="x-studentName"><span>수강생 이름</span><input type="text" id="studentName" autocomplete="off" placeholder="예: 김하준" value="${esc(form.studentName)}"><span class="err" id="e-studentName"></span></label>
     <label class="field" id="x-guardianName" ${minor(form.classId) ? "" : "hidden"}><span>보호자 이름</span><input type="text" id="guardianName" autocomplete="off" placeholder="예: 김민정" value="${esc(form.guardianName)}"><span class="err" id="e-guardianName"></span></label></div>
    <div class="g2"><label class="field" id="x-phone"><span>연락처</span><input type="tel" id="phone" inputmode="tel" autocomplete="tel" placeholder="010-0000-0000" value="${esc(form.phone)}"><span class="err" id="e-phone"></span></label>
     <label class="field" id="x-complex"><span>단지명</span><input type="text" id="complex" placeholder="예: ○○아파트" value="${esc(form.complex)}"><span class="err" id="e-complex"></span></label>
     <label class="field"><span>동</span><input type="text" id="dong" placeholder="예: 103동" value="${esc(form.dong)}"></label></div>
    <label class="field"><span>강사에게 전할 말 (선택)</span><textarea id="note" placeholder="예: 체르니 30 진도 중이에요.">${esc(form.note)}</textarea></label>
    <label class="check"><input type="checkbox" id="trial" ${form.trial ? "checked" : ""}><span><b>무료 체험레슨 1회</b>를 먼저 받을게요 (배정된 시간에 진행)</span></label>
    <div class="consent"><b>개인정보 수집·이용 안내</b><br>수집 항목: 수강생·보호자 이름, 연락처, 단지·동, 레슨 시간, 로그인 이메일 / 목적: 강사 배정 및 레슨 안내 / 보관: 수강 종료 후 1년 (운영 방침에 맞게 확정 필요)</div>
    <label class="check" id="x-consent"><input type="checkbox" id="consent" ${form.consent ? "checked" : ""}><span>개인정보 수집·이용에 동의합니다. (필수)</span></label><span class="err" id="e-consent"></span>
    <label class="check" id="x-gConsent" ${form.classId === "kid" ? "" : "hidden"}><input type="checkbox" id="gConsent" ${form.gConsent ? "checked" : ""}><span>만 14세 미만 수강생의 법정대리인으로서 동의합니다. (필수)</span></label><span class="err" id="e-gConsent"></span>
   </div></section>
  </div>
  <aside class="sum" aria-label="신청 요약"><h3>신청 요약</h3><dl id="sumRows"></dl><div id="assign"></div>
   <div class="total"><div class="s" id="sumL"></div><div class="a num" id="sumA"></div><div class="s num" id="sumS"></div></div>
   <button class="btn p" type="submit" id="go">${session ? "신청하고 시간 확정하기" : "로그인하고 신청하기"}</button>
   <p class="note">결제는 체험레슨 후 안내드립니다. 지금은 비용이 청구되지 않습니다.</p></aside>
  </form>`;
  fixMode(); payOpts(); modeOpts(); summary(); bindApply(); loadTeachers();
}
function modeOpts() {
  const sur = Number(catalog.offline_surcharge) || 0, R = catalog.regions || [];
  $("#modeHint").textContent = sur ? `대면 1회당 +${won(sur)}` : "";
  if (form.payType !== "plan") { $("#modeBox").innerHTML = `<p class="note">쿠폰(회차권)은 온라인 레슨만 가능합니다. 대면 레슨을 원하면 월정액을 골라 주세요.</p>`; return; }
  const o = (n, b, t) => `<label class="opt"><input type="radio" name="offline" value="${n}" ${form.offline === n ? "checked" : ""} ${n === 2 && biweekly() ? "disabled" : ""}><b>${b}</b><span>${t}</span>${n && sur ? `<em class="num">+${won(sur * n)}/월</em>` : ""}</label>`;
  let h = `<div class="opts">${o(0, "온라인만", "매 레슨 Zoom")}${o(1, "월 1회 대면", "매월 첫째 주 레슨은 직접 만나서")}${o(2, "월 2회 대면", biweekly() ? "격주반은 월 1회까지" : "첫째·셋째 주 레슨은 직접 만나서")}</div>`;
  if (form.offline > 0) {
    if (!R.length) h += `<p class="note" style="margin-top:12px">아직 등록된 대면 장소가 없습니다. 운영팀에 문의해 주세요.</p>`;
    else {
      const V = (catalog.venues || []).filter((v) => v.region_id === form.regionId);
      h += `<div class="stack" style="margin-top:14px"><div class="field"><span>권역</span><div class="chips">${R.map((r) => `<label class="chip"><input type="radio" name="regionId" value="${esc(r.id)}" ${form.regionId === r.id ? "checked" : ""}>${esc(r.name)}</label>`).join("")}</div></div>
       <div class="field" id="x-venue"><span>대면 레슨 장소</span>${V.length ? `<div class="opts">${V.map((v) => `<label class="opt"><input type="radio" name="venueId" value="${esc(v.id)}" ${form.venueId === v.id ? "checked" : ""}><b>${esc(v.name)}</b><span>${esc(v.address)}</span></label>`).join("")}</div>` : `<p class="note">이 권역에는 아직 장소가 없습니다.</p>`}</div></div>`;
    }
  }
  $("#modeBox").innerHTML = h;
}
let tReq = 0, legacy = false;
const missingFn = (e) => /Could not find the function|function .* does not exist|HTTP_404/.test(String(e && e.code));
async function loadTeachers() {
  const my = ++tReq, box = $("#teacherBox");
  if (needVenue()) { teacherOpts = []; box.innerHTML = `<p class="note">대면 레슨 장소를 고르면 그 권역을 맡는 강사가 표시됩니다.</p>`; form.slots = []; return loadSlots(); }
  try {
    const r = await rpc("api_teacher_options", { p_instrument: form.instrument, p_pay_type: form.payType, p_plan_id: form.payType === "plan" ? form.planId : null, p_venue: venueArg() });
    if (my !== tReq || !$("#teacherBox")) return;
    teacherOpts = r;
    if (form.teacherId && !r.some((t) => t.id === form.teacherId)) { form.teacherId = ""; form.slots = []; }
    drawTeachers();
  } catch (e) {
    teacherOpts = [];
    if ($("#teacherBox")) $("#teacherBox").innerHTML = missingFn(e) ? `<p class="note">강사 직접 선택과 대면 레슨은 서버 업데이트(sql/10_hybrid.sql) 후 열립니다. 지금은 자동 배정으로 신청됩니다.</p>`
      : `<div class="gempty"><b>강사 목록을 불러오지 못했습니다</b><span>${esc(msgOf(e))}</span></div>`;
    if (missingFn(e)) { legacy = true; form.offline = 0; form.teacherId = ""; if ($("#modeBox")) $("#modeBox").innerHTML = `<p class="note">지금은 온라인 레슨만 신청할 수 있습니다.</p>`; summary(); }
  }
  loadSlots();
}
function drawTeachers() {
  const T = teacherOpts || [];
  const card = (id, b, sub, extra = "") => `<label class="opt"><input type="radio" name="teacherId" value="${esc(id)}" ${form.teacherId === id ? "checked" : ""}><b>${b}</b><span>${sub}</span>${extra}</label>`;
  $("#teacherBox").innerHTML = `<div class="opts">${card("", "자동 배정 (추천)", "고른 시간에 비어 있는 강사 중 랭킹 1위")}${T.map((t) => card(t.id, `${esc(t.name)} <span class="note">랭킹 ${t.rank}위 · ★${Number(t.rating).toFixed(1)}</span>`, esc(t.intro || (t.instruments || []).join(", ")), `<em class="num">빈 시간 ${t.free_slots}칸</em>`)).join("")}</div>
   ${T.length ? "" : `<p class="note" style="margin-top:8px">${esc(form.instrument)} 강사 중 ${form.offline ? "이 권역에서 " : ""}지금 빈 시간이 있는 강사가 없습니다.</p>`}`;
}
function payOpts() {
  const c = cls(form.classId);
  $("#payOpts").innerHTML = `<div class="opts">` + (form.payType === "plan"
    ? catalog.plans.map((p) => `<label class="opt"><input type="radio" name="planId" value="${esc(p.id)}" ${form.planId === p.id ? "checked" : ""}><span class="tempo">${esc(p.tempo || "")}</span><b>${esc(p.name)}</b><span>월 ${p.monthly_count}회${+p.discount ? ` · ${pct(p.discount)} 할인` : ""}</span><em class="num">월 ${won(c.unit_price * p.monthly_count * (1 - p.discount))}</em></label>`).join("")
    : catalog.coupons.map((k) => `<label class="opt"><input type="radio" name="couponId" value="${esc(k.id)}" ${form.couponId === k.id ? "checked" : ""}><b>${esc(k.name)}</b><span>유효 ${k.valid_days}일${+k.discount ? ` · ${pct(k.discount)} 할인` : ""}</span><em class="num">${won(c.unit_price * k.lesson_count * (1 - k.discount))}</em></label>`).join("")) + `</div>`;
}
let slotReq = 0;
async function loadSlots() {
  const my = ++slotReq;
  try {
    if (needVenue()) { if ($("#slotGrid")) { $("#slotGrid").innerHTML = `<div class="gempty"><b>대면 레슨 장소를 먼저 골라 주세요</b><span>장소에 따라 갈 수 있는 강사와 시간이 달라집니다.</span></div>`; slotInfo = { ...slotInfo, slots: [], best: null }; summary(); } return; }
    const base = { p_instrument: form.instrument, p_pay_type: form.payType, p_plan_id: form.payType === "plan" ? form.planId : null, p_selected: form.slots };
    let r;
    try { r = legacy ? await rpc("api_available_slots", base) : await rpc("api_available_slots_v2", { ...base, p_venue: venueArg(), p_teacher: form.teacherId || null }); }
    catch (e) { if (!legacy && missingFn(e)) { legacy = true; r = await rpc("api_available_slots", base); } else throw e; }
    if (my !== slotReq || !$("#slotGrid")) return;
    slotInfo = r;
    if (form.slots.length > r.n_slots || (form.slots.length === r.n_slots && !r.best)) { form.slots = []; return loadSlots(); }
    drawSlots();
  } catch (e) { if ($("#slotGrid")) $("#slotGrid").innerHTML = `<div class="gempty"><b>빈 시간을 불러오지 못했습니다</b><span>${esc(msgOf(e))}</span></div>`; }
}
function drawSlots() {
  const s = slotInfo, box = $("#slotGrid"), avail = new Map(s.slots.map((x) => [x.code, x.teachers]));
  $("#slotHint").textContent = `${s.weekly ? "매주" : "격주"} ${s.n_slots}칸 · ${form.slots.length}/${s.n_slots}`;
  if (!form.slots.length && !avail.size) { box.innerHTML = `<div class="gempty"><b>${form.teacherId ? "선택한 강사의" : esc(form.instrument) + " 강사의"} 빈 시간이 아직 없습니다</b><span>${form.teacherId ? "자동 배정을 고르거나 다른 강사를 골라 보세요." : "다른 악기나 장소를 고르거나, 강사 시간표가 등록된 뒤 다시 확인해 주세요."}</span></div>`; summary(); return; }
  box.innerHTML = grid((k) => {
    if (form.slots.includes(k)) return `<button type="button" class="cell sel" data-k="${k}" aria-pressed="true" aria-label="${slotLabel(k)} 선택됨 (다시 누르면 해제)">선택</button>`;
    const n = avail.get(k);
    return n ? `<button type="button" class="cell av ${n > 2 ? "hot" : ""}" data-k="${k}" aria-label="${slotLabel(k)} 강사 ${n}명 가능">${n}</button>` : `<div class="cell"></div>`;
  }, "sg");
  box.querySelectorAll("button.cell").forEach((b) => (b.onclick = () => { const k = +b.dataset.k; form.slots = form.slots.includes(k) ? form.slots.filter((x) => x !== k) : [...form.slots, k]; saveDraft(); loadSlots(); }));
  summary();
}
function summary() {
  if (!$("#sumRows")) return;
  const c = cls(form.classId), qq = quote(), s = slotInfo;
  const tSel = (teacherOpts || []).find((t) => t.id === form.teacherId), vSel = venueOf(form.venueId);
  $("#sumRows").innerHTML = [["반", `${c.name} · ${c.minutes}분`], ["악기", `${form.instrument} · ${form.level}`], ["결제", qq.title],
    ["수업 방식", modeLabel(form.offline, vSel?.name)], ["강사", tSel ? `${tSel.name} (직접 선택)` : "자동 배정"],
    ["레슨 시간", form.slots.length ? form.slots.map(slotLabel).join(", ") + (s.weekly ? " (매주)" : " (격주)") : "미선택"]].map(([a, b]) => `<div><dt>${a}</dt><dd>${esc(b)}</dd></div>`).join("");
  const full = form.slots.length === s.n_slots && s.best;
  $("#assign").innerHTML = full ? `<div class="assign"><span class="note">${tSel ? "선택한 강사" : "자동 배정 예정 강사"}</span><b>${esc(s.best.name)}</b><span class="note">랭킹 ${esc(s.best.rank)}위</span></div>` : "";
  $("#sumL").textContent = qq.lbl; $("#sumA").textContent = won(qq.a);
  $("#sumS").textContent = `회당 ${won(qq.per)}${qq.disc ? ` · ${pct(qq.disc)} 할인` : ""}${qq.sur ? ` · 대면 추가 ${won(qq.sur)}` : ""}`;
  $("#go").disabled = !full || needVenue();
}
function saveDraft() { const { consent, gConsent, ...rest } = form; store.set("mcl.draft", rest); }
function bindApply() {
  const f = $("#f");
  f.addEventListener("change", (e) => {
    const t = e.target;
    if (t.name === "classId") { form.classId = t.value; $("#x-guardianName").hidden = !minor(form.classId); $("#x-gConsent").hidden = form.classId !== "kid"; $("#payFor").textContent = cls(form.classId).name + " 기준"; payOpts(); }
    else if (t.name === "instrument") { form.instrument = t.value; form.slots = []; loadTeachers(); }
    else if (t.id === "level") form.level = t.value;
    else if (t.name === "payType") { form.payType = t.value; form.slots = []; fixMode(); payOpts(); modeOpts(); loadTeachers(); }
    else if (t.name === "planId") { form.planId = t.value; form.slots = []; fixMode(); modeOpts(); loadTeachers(); }
    else if (t.name === "offline") { form.offline = +t.value; form.slots = []; fixMode(); modeOpts(); loadTeachers(); }
    else if (t.name === "regionId") { form.regionId = t.value; form.venueId = ""; const V = (catalog.venues || []).filter((v) => v.region_id === t.value); if (V.length === 1) form.venueId = V[0].id; form.slots = []; modeOpts(); loadTeachers(); }
    else if (t.name === "venueId") { form.venueId = t.value; form.slots = []; loadTeachers(); }
    else if (t.name === "teacherId") { form.teacherId = t.value; form.slots = []; loadSlots(); }
    else if (t.name === "couponId") form.couponId = t.value;
    else if (["trial", "consent", "gConsent"].includes(t.id)) form[t.id] = t.checked;
    saveDraft(); summary();
  });
  f.addEventListener("input", (e) => { const t = e.target; if (["studentName", "guardianName", "phone", "complex", "dong", "note"].includes(t.id)) { form[t.id] = t.value; setE(t.id, ""); saveDraft(); } });
  f.addEventListener("submit", submit);
}
function setE(k, m) { const e = $("#e-" + k); if (e) e.textContent = m; const x = $("#x-" + k); if (x) x.classList.toggle("bad", !!m); }
async function submit(e) {
  e.preventDefault();
  const er = {};
  if (!form.studentName.trim()) er.studentName = "수강생 이름을 입력해 주세요.";
  if (minor(form.classId) && !form.guardianName.trim()) er.guardianName = "아동·청소년반은 보호자 이름이 필요합니다.";
  if (!/^0\d{1,2}-?\d{3,4}-?\d{4}$/.test(form.phone.replace(/\s/g, ""))) er.phone = "010-1234-5678 형식으로 입력해 주세요.";
  if (!form.complex.trim()) er.complex = "단지명을 입력해 주세요.";
  if (!form.consent) er.consent = "개인정보 수집·이용에 동의해야 신청할 수 있습니다.";
  if (needVenue()) { toast(MSG.VENUE_REQUIRED); $("#modeBox")?.scrollIntoView({ block: "center", behavior: "smooth" }); return; }
  if (form.classId === "kid" && !form.gConsent) er.gConsent = "만 14세 미만은 법정대리인 동의가 필요합니다.";
  ["studentName", "guardianName", "phone", "complex", "consent", "gConsent"].forEach((k) => setE(k, er[k] || ""));
  const first = Object.keys(er)[0];
  if (first) { $("#x-" + first)?.scrollIntoView({ block: "center", behavior: "smooth" }); return; }
  if (!session) { saveDraft(); needLogin("apply", "신청하려면 로그인이 필요합니다"); return; }
  const btn = $("#go"); btn.disabled = true; btn.textContent = "시간 확정 중…";
  try {
    const r = await rpc("api_submit_application", { p: {
      class_id: form.classId, instrument: form.instrument, level: form.level, pay_type: form.payType,
      plan_id: form.payType === "plan" ? form.planId : null, coupon_id: form.payType === "coupon" ? form.couponId : null,
      slots: form.slots, trial: form.trial, student_name: form.studentName.trim(), guardian_name: form.guardianName.trim(),
      phone: form.phone.trim(), complex: form.complex.trim(), dong: form.dong.trim(), note: form.note, consent: form.consent, guardian_consent: form.gConsent,
      offline_per_month: form.offline, venue_id: venueArg(), teacher_id: form.teacherId || null } });
    lastDone = { ...r, studentName: form.studentName.trim(), instrument: form.instrument, className: cls(form.classId).name, slots: form.slots.slice(), title: quote().title };
    Object.assign(form, { slots: [], studentName: "", guardianName: "", note: "", consent: false, gConsent: false }); saveDraft(); myApps = null;
    render(); scrollTo(0, 0);
  } catch (err) {
    btn.disabled = false; btn.textContent = "신청하고 시간 확정하기";
    toast(msgOf(err));
    if (err.code === "SLOT_TAKEN" || err.code === "TEACHER_NOT_AVAILABLE") { form.slots = []; loadTeachers(); }
    if (err.code === "LOGIN_REQUIRED") needLogin("apply", "로그인이 만료되었습니다");
  }
}
function vDone() {
  const a = lastDone, st = STATUS[a.status] || STATUS.matched;
  $("#app").innerHTML = `<section class="panel" style="max-width:640px"><span class="pill t-${st.t}" style="align-self:flex-start">${st.l}</span>
  <h2>${esc(a.studentName)} 님, ${esc(a.teacher_name)} 강사로 배정되었습니다</h2>
  <p>${esc(a.instrument)} · ${esc(a.className)} · ${a.slots.map(slotLabel).join(", ")} ${a.weekly ? "매주" : "격주"}</p>
  <p class="num"><b>${esc(a.title)} — ${won(a.amount)}</b></p>
  ${a.offline_per_month ? `<p>대면 레슨: 매월 ${a.offline_per_month === 2 ? "첫째·셋째" : "첫째"} 주 레슨은 <b>${esc(a.venue?.name || "")}</b>에서 직접 만납니다. <span class="note">${esc(a.venue?.address || "")}</span></p>` : ""}
  <p class="note">${a.status === "trial" ? "첫 레슨은 무료 체험레슨으로 진행됩니다. " : ""}온라인 레슨은 시작 10분 전부터 ‘내 레슨’에서 「레슨 입장」 버튼으로 Zoom에 들어갈 수 있습니다.</p>
  <div style="display:flex;gap:10px;flex-wrap:wrap"><a class="btn p" href="#my">내 레슨 보기</a><button class="btn g" id="again" type="button">다른 수강생 신청</button></div></section>`;
  $("#again").onclick = () => { lastDone = null; render(); };
}

/* ---------------- 내 레슨 ---------------- */
/* 다음 레슨 시각 계산 (요일·시간 코드 → 이번 주/다음 주 실제 시각, 브라우저 현지 시간) */
function nextLesson(codes, minutes) {
  const now = new Date(), dur = (Number(minutes) || 50) * 60000, pre = 10 * 60000;
  let best = null;
  for (const c of codes || []) {
    const jsDow = (Math.floor(c / 100) + 1) % 7, hr = c % 100;
    const s = new Date(now); s.setHours(hr, 0, 0, 0); s.setDate(s.getDate() + ((jsDow - now.getDay() + 7) % 7));
    if (s.getTime() + dur + pre < now.getTime()) s.setDate(s.getDate() + 7);
    if (!best || s < best) best = s;
  }
  if (!best) return null;
  const t = best.getTime();
  return { start: best, open: now.getTime() >= t - pre && now.getTime() <= t + dur + pre };
}
const fmtNext = (d) => `${d.getMonth() + 1}/${d.getDate()}(${["일", "월", "화", "수", "목", "금", "토"][d.getDay()]}) ${d.getHours()}:00`;
/* 대면 회차: 월 1회 = 그 달 첫째 주(1~7일) 레슨, 월 2회 = 첫째·셋째 주(15~21일) 레슨 */
const isOffline = (d, n) => { const x = d.getDate(); return (n >= 1 && x <= 7) || (n >= 2 && x >= 15 && x <= 21); };
function enterBox(a) {
  if (a.status === "canceled") return "";
  const n = nextLesson(a.slot_codes, a.minutes);
  if (!n) return "";
  if (a.offline_per_month && isOffline(n.start, a.offline_per_month)) {
    const map = `https://map.naver.com/p/search/${encodeURIComponent(a.venue_address && !/입력해 주세요/.test(a.venue_address) ? a.venue_address : a.venue_name || "")}`;
    return `<div class="assign" style="display:flex;gap:10px;align-items:center;flex-wrap:wrap"><span><span class="note">다음 레슨 ${esc(fmtNext(n.start))} · 대면 레슨</span><b>${esc(a.venue_name || "")}</b><span class="note">${esc(a.venue_address || "")}</span></span><a class="btn g sm" href="${esc(map)}" target="_blank" rel="noopener">길찾기</a></div>`;
  }
  const when = `다음 레슨 ${fmtNext(n.start)}${a.weekly ? "" : " · 격주 수업은 강사가 안내한 주에 입장"}`;
  if (!a.zoom_url) return `<p class="note">${esc(when)} · 강사가 Zoom 링크를 등록하면 입장 버튼이 열립니다.</p>`;
  if (n.open) return `<div style="display:flex;gap:10px;align-items:center;flex-wrap:wrap"><a class="btn p" href="${esc(a.zoom_url)}" target="_blank" rel="noopener">레슨 입장 (Zoom)</a><span class="note">${esc(when)} · 지금 입장할 수 있습니다</span></div>`;
  return `<div style="display:flex;gap:10px;align-items:center;flex-wrap:wrap"><button class="btn g" type="button" disabled>레슨 입장</button><span class="note">${esc(when)} · 시작 10분 전부터 열립니다</span></div>`;
}
let myTimer = null;
function drawMy() {
  if (!$("#myList") || !myApps) return;
  $("#myList").innerHTML = myApps.length ? `<div class="list">${myApps.map((a) => { const st = STATUS[a.status] || STATUS.matched; return `<article class="card"><div class="ch"><h3>${esc(a.student_name)}</h3><span class="pill t-${st.t}">${st.l}</span><span class="m num">${fmtD(a.created_at)} 신청</span></div>
    <dl class="facts">${[["반", `${a.class_name} · ${a.minutes}분`], ["악기", `${a.instrument} · ${a.level}`], ["결제", `${a.pay_name} · ${won(a.amount)}`], ["레슨 시간", `${a.slot_label || "해제됨"} (${a.weekly ? "매주" : "격주"})`], ["수업 방식", modeLabel(a.offline_per_month, a.venue_name)], ["담당 강사", (a.teacher_name || "미배정") + (a.chosen_teacher ? " (직접 선택)" : "")]].map(([k, v]) => `<div><dt>${k}</dt><dd class="num">${esc(v)}</dd></div>`).join("")}</dl>
    ${enterBox(a)}
    ${a.status !== "canceled" ? `<div><button class="btn x sm" type="button" data-cancel="${esc(a.id)}">신청 취소</button></div>` : ""}</article>`; }).join("")}</div>`
    : `<div class="empty"><b>아직 신청 내역이 없습니다</b><span>레슨 시간을 고르고 신청하면 이곳에서 배정 강사와 진행 상황을 볼 수 있습니다.</span><a class="btn p" href="#apply">수강 신청하기</a></div>`;
  document.querySelectorAll("[data-cancel]").forEach((b) => (b.onclick = async () => {
    if (b.dataset.arm !== "1") { b.dataset.arm = "1"; b.textContent = "한 번 더 누르면 취소됩니다"; return; }
    b.disabled = true;
    try { await rpc("api_cancel_my_application", { p_app: b.dataset.cancel }); toast("신청을 취소하고 시간을 반환했습니다"); vMy(); } catch (e) { b.disabled = false; toast(msgOf(e)); }
  }));
}
async function vMy() {
  if (!session) return needLogin("my", "내 레슨을 보려면 로그인이 필요합니다");
  $("#app").innerHTML = `<section class="hero"><small>진행 상황</small><h1>내 레슨</h1><p>온라인 레슨은 시작 10분 전부터 「레슨 입장」 버튼이 열리고, 대면 레슨 날에는 장소와 길찾기가 표시됩니다. 취소하면 예약한 시간이 바로 다른 수강생에게 열립니다.</p></section><div id="myList"><p class="note">불러오는 중…</p></div>`;
  try { myApps = await rpc("api_my_applications"); } catch (e) { $("#myList").innerHTML = `<div class="banner bad">${esc(msgOf(e))}</div>`; return; }
  if (cur() !== "my") return;
  drawMy();
  clearInterval(myTimer);
  myTimer = setInterval(() => { if (cur() === "my") drawMy(); else clearInterval(myTimer); }, 60000);
}
/* ---------------- 강사 시간표 ---------------- */
function loadTEdit(d, admin) { Object.assign(tEdit, { id: d ? d.id : null, admin, name: d?.name || "", intro: d?.intro || "", zoom_url: d?.zoom_url || "", instruments: [...(d?.instruments || [])], regions: [...(d?.regions || [])], open: [...(d?.open || [])], booked: [...(d?.booked || [])] }); }
const bookedWeeks = (k) => tEdit.booked.filter((b) => b.code === k).map((b) => b.week);
async function vTeacher() {
  if (!session) return needLogin("teacher", "강사 시간표를 등록하려면 로그인이 필요합니다");
  $("#app").innerHTML = `<p class="note">불러오는 중…</p>`;
  let d; try { d = await rpc("api_my_teacher"); } catch (e) { $("#app").innerHTML = `<div class="banner bad">${esc(msgOf(e))}</div>`; return; }
  if (cur() !== "teacher") return;
  loadTEdit(d, false);
  $("#app").innerHTML = `<section class="hero"><small>강사용</small><h1>내 레슨 가능 시간</h1>
   <p>기존 개인 일정·다른 레슨을 뺀 <b>레슨 가능한 시간</b>만 칸을 눌러(드래그 가능) 초록색으로 칠해 주세요. 수강생은 이 시간 안에서만, 서로 겹치지 않게 자동 배정됩니다.</p>
   ${d ? `<p><span class="pill ${d.approved ? "t-ok" : "t-warn"}">${d.approved ? `승인됨 · 랭킹 ${d.rank_no}위 · 담당 ${d.students}/${d.capacity}명` : "디렉터 승인 대기"}</span></p>` : `<p class="note">처음 등록하면 디렉터 승인 후 배정이 시작됩니다.</p>`}</section>${editorHTML()}`;
  bindEditor(async (p) => rpc("api_save_my_teacher", { p }), () => vTeacher());
}
function editorHTML() {
  const inst = catalog ? catalog.instruments : [];
  return `<div class="two"><div class="panel">
   <label class="field" id="x-tname"><span>이름</span><input type="text" id="tname" value="${esc(tEdit.name)}" placeholder="강사 이름"><span class="err" id="e-tname"></span></label>
   <div class="field" id="x-tinst"><span>가르치는 악기</span><div class="chips">${inst.map((i) => `<label class="chip"><input type="checkbox" name="ti" value="${esc(i)}" ${tEdit.instruments.includes(i) ? "checked" : ""}>${esc(i)}</label>`).join("")}</div><span class="err" id="e-tinst"></span></div>
   <div class="field"><span>대면 레슨 가능 권역</span>${(catalog?.regions || []).length ? `<div class="chips">${catalog.regions.map((r) => `<label class="chip"><input type="checkbox" name="tr" value="${esc(r.id)}" ${tEdit.regions.includes(r.id) ? "checked" : ""}>${esc(r.name)}</label>`).join("")}</div>` : `<p class="note">등록된 권역이 없습니다.</p>`}<span class="note">고른 권역의 대면 장소에서 월 1~2회 직접 레슨합니다. 고르지 않으면 온라인 수강생만 배정됩니다.</span></div>
   <label class="field"><span>소개 (학력·경력)</span><input type="text" id="tintro" value="${esc(tEdit.intro)}" placeholder="예: ○○음대 피아노과 졸업, 레슨 5년"></label>
   <label class="field" id="x-tzoom"><span>내 Zoom 레슨 링크</span><input type="url" id="tzoom" inputmode="url" value="${esc(tEdit.zoom_url)}" placeholder="https://us06web.zoom.us/j/1234567890?pwd=…"><span class="note">Zoom 앱 → 회의 → 개인 회의 ID(PMI) → ‘초대 링크 복사’. 수강생의 「레슨 입장」 버튼에 이 링크가 연결됩니다.</span><span class="err" id="e-tzoom"></span></label>
   <p class="note">주간 가능 시간 <b class="num" id="tcount">${tEdit.open.length}</b>칸 · 예약된 칸은 닫을 수 없습니다.</p>
   <div style="display:flex;gap:8px;flex-wrap:wrap"><button class="btn p" type="button" id="tsave">시간표 저장</button><button class="btn g sm" type="button" id="tclear">비예약 칸 모두 지우기</button></div>
  </div><div><div id="tg"></div>
  <div class="legend"><span><i style="background:color-mix(in srgb,var(--ok) 22%,transparent)"></i>레슨 가능</span><span><i style="background:var(--ink)"></i>매주 예약</span><span><i style="background:linear-gradient(135deg,var(--ink) 50%,color-mix(in srgb,var(--ok) 22%,transparent) 50%)"></i>격주 한쪽 예약</span></div></div></div>`;
}
function paintGrid() {
  $("#tg").innerHTML = grid((k) => {
    const w = bookedWeeks(k);
    if (w.length >= 2) return `<div class="cell bk" title="${slotLabel(k)} 매주 예약">예약</div>`;
    if (w.length === 1) return `<div class="cell half" title="${slotLabel(k)} 격주 예약">${w[0]}주</div>`;
    const on = tEdit.open.includes(k);
    return `<button type="button" class="cell paint ${on ? "open" : ""}" data-k="${k}" aria-pressed="${on}" aria-label="${slotLabel(k)}">${on ? "가능" : ""}</button>`;
  }, "pg");
  const g = $("#pg"); let mode = null;
  const set = (b, on) => { const k = +b.dataset.k; tEdit.open = on ? [...new Set([...tEdit.open, k])] : tEdit.open.filter((x) => x !== k); b.classList.toggle("open", on); b.setAttribute("aria-pressed", on); b.textContent = on ? "가능" : ""; $("#tcount").textContent = tEdit.open.length; };
  g.addEventListener("pointerdown", (e) => { const b = e.target.closest("button.paint"); if (!b) return; e.preventDefault(); mode = !tEdit.open.includes(+b.dataset.k); set(b, mode); addEventListener("pointerup", () => (mode = null), { once: true }); });
  g.addEventListener("pointermove", (e) => { if (mode === null) return; const b = document.elementFromPoint(e.clientX, e.clientY)?.closest("button.paint"); if (b && g.contains(b)) set(b, mode); });
  g.addEventListener("keydown", (e) => { const b = e.target.closest("button.paint"); if (b && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); set(b, !tEdit.open.includes(+b.dataset.k)); } });
}
function bindEditor(save, after) {
  paintGrid();
  $("#tname").oninput = (e) => { tEdit.name = e.target.value; setE("tname", ""); };
  $("#tintro").oninput = (e) => (tEdit.intro = e.target.value);
  $("#tzoom").oninput = (e) => { tEdit.zoom_url = e.target.value; setE("tzoom", ""); };
  document.querySelectorAll("input[name=ti]").forEach((i) => (i.onchange = () => { tEdit.instruments = [...document.querySelectorAll("input[name=ti]:checked")].map((x) => x.value); setE("tinst", ""); }));
  document.querySelectorAll("input[name=tr]").forEach((i) => (i.onchange = () => { tEdit.regions = [...document.querySelectorAll("input[name=tr]:checked")].map((x) => x.value); }));
  $("#tclear").onclick = () => { tEdit.open = tEdit.open.filter((k) => bookedWeeks(k).length); paintGrid(); $("#tcount").textContent = tEdit.open.length; };
  $("#tsave").onclick = async () => {
    let bad = 0;
    if (!tEdit.name.trim()) { setE("tname", "이름을 입력해 주세요."); bad = 1; }
    if (!tEdit.instruments.length) { setE("tinst", "악기를 하나 이상 골라 주세요."); bad = 1; }
    const z = tEdit.zoom_url.trim();
    if (z && !/^https:\/\/([a-z0-9-]+\.)*zoom\.(us|com)\/\S+$/i.test(z)) { setE("tzoom", MSG.INVALID_ZOOM_URL); bad = 1; }
    if (bad) return;
    const b = $("#tsave"); b.disabled = true;
    try {
      const r = await save({ name: tEdit.name.trim(), intro: tEdit.intro.trim(), zoom_url: z, instruments: tEdit.instruments, regions: tEdit.regions, slots: tEdit.open });
      const kept = (r && r.kept_booked_slots) || [];
      toast(kept.length ? `저장했습니다. 예약된 ${kept.map(slotLabel).join(", ")}은 유지됩니다.` : "시간표를 저장했습니다");
      after(r);
    } catch (e) { b.disabled = false; toast(msgOf(e)); }
  };
}

/* ---------------- 관리: 운영 현황 ---------------- */
async function vOps() {
  $("#app").innerHTML = `<p class="note">불러오는 중…</p>`;
  let d, T;
  try { [d, T] = await Promise.all([rpc("api_admin_kpi"), rpc("api_admin_teachers")]); } catch (e) { $("#app").innerHTML = `<div class="banner bad">${esc(msgOf(e))}</div>`; return; }
  if (cur() !== "ops") return;
  const k = d.kpi, f = d.finance, prog = k.bep_students ? Math.min(1, k.active_students / k.bep_students) : 0;
  const A = T.filter((t) => t.approved);
  $("#app").innerHTML = `<section class="hero"><small>디렉터 전용</small><h1>${k.active_students >= k.bep_students && k.bep_students ? "손익분기를 넘었습니다" : `손익분기까지 수강생 ${Math.max(0, k.bep_students - k.active_students)}명 남음`}</h1>
  <p>수강 중 학생의 실제 결제액과 ‘레슨비·손익’ 탭의 가정으로 계산합니다. 엑셀 손익 모델과 같은 산식입니다.</p></section>
  <div class="kpis">
   <div class="kpi lead"><span>월 영업이익 (수강 중 기준)</span><b class="num">${man(k.operating_profit)}</b><small>기여이익 ${man(k.contribution)} − 고정비 ${man(f.fixed_cost)}</small></div>
   <div class="kpi"><span>수강 중</span><b class="num">${k.active_students}명</b><small>월 결제 ${man(k.active_revenue)}</small></div>
   <div class="kpi"><span>체험·배정 대기</span><b class="num">${k.pipeline_students}명</b><small>전환 시 월 ${man(k.pipeline_revenue)}</small></div>
   <div class="kpi"><span>주간 레슨 수</span><b class="num">${k.weekly_lessons}회</b><small>격주는 0.5회로 계산</small></div>
   <div class="kpi"><span>강사 가동률</span><b class="num">${pct(k.utilization)}</b><small>승인 강사 ${A.length}명의 열린 시간 대비</small></div>
  </div>
  <section class="bep"><h2>손익분기 진행률</h2>
   <div class="bar" role="img" aria-label="손익분기 ${Math.round(prog * 100)}% 달성"><i style="width:${prog * 100}%"></i></div>
   <div class="barlbl num"><span>수강 중 ${k.active_students}명</span><span>손익분기 ${k.bep_students}명 (1인당 월 기여이익 ${won(k.contribution_per_student)})</span></div>
   <p class="note">손익분기 = 월 고정비 ÷ (평균 결제액 × (1 − 강사 지급률 − 결제수수료) × (1 − 아파트너 배분)). 신청이 없을 때 평균 결제액은 엑셀 기본값 215,063원.</p></section>
  <div class="sec"><h2>강사별 가동 현황</h2><a class="btn g sm" href="#ranking">랭킹·관리</a></div>
  ${A.length ? `<div class="scroll"><table class="stack-t"><thead><tr><th>강사</th><th class="r">열린 칸(주)</th><th class="r">주간 레슨</th><th class="r">가동률</th><th class="r">담당</th></tr></thead><tbody>
   ${A.map((t) => `<tr><td>${esc(t.name)}</td><td class="r num">${t.open_slots}</td><td class="r num">${t.booked_halfslots / 2}</td><td class="r num">${pct(t.open_slots ? t.booked_halfslots / (t.open_slots * 2) : 0)}</td><td class="r num">${t.students}/${t.capacity}</td></tr>`).join("")}</tbody></table></div>`
   : `<div class="empty"><b>승인된 강사가 없습니다</b><span>강사에게 ‘강사 시간표’ 탭에서 등록하도록 안내하거나, ‘강사 랭킹’에서 직접 추가하세요.</span></div>`}`;
}

/* ---------------- 관리: 전체 시간표 ---------------- */
async function vSched() {
  $("#app").innerHTML = `<p class="note">불러오는 중…</p>`;
  try { teachersCache = await rpc("api_admin_teachers"); } catch (e) { $("#app").innerHTML = `<div class="banner bad">${esc(msgOf(e))}</div>`; return; }
  const T = [...teachersCache].sort((a, b) => a.name.localeCompare(b.name, "ko"));
  if (!T.find((t) => t.id === schedT)) schedT = T[0]?.id || "";
  let rows = [];
  if (schedT) { try { rows = await rpc("api_admin_schedule", { p_teacher: schedT }); } catch {} }
  if (cur() !== "schedule") return;
  const open = new Set(rows.map((r) => r.code)), bk = {};
  rows.filter((r) => r.week).forEach((r) => { (bk[r.code] = bk[r.code] || []).push(r); });
  $("#app").innerHTML = `<section class="hero"><small>디렉터 전용</small><h1>전체 시간표</h1><p>강사별 주간 시간표입니다. 칸에 수강생 이름과 격주 구분(A/B주)이 표시됩니다.</p></section>
  ${T.length ? `<div class="toolbar"><label class="field grow"><span>강사</span><select id="st">${T.map((t) => `<option value="${esc(t.id)}" ${t.id === schedT ? "selected" : ""}>${esc(t.name)} · ${esc((t.instruments || []).join(", "))}${t.approved ? "" : " (승인 대기)"}</option>`).join("")}</select></label></div>
  ${grid((k) => {
    const b = bk[k] || [];
    if (b.length === 2 && b[0].application_id === b[1].application_id) return `<div class="cell bk">${esc(b[0].student_name)}</div>`;
    if (b.length) return `<div class="cell half">${b.map((x) => `${x.week} ${esc(x.student_name)}`).join("<br>")}</div>`;
    return open.has(k) ? `<div class="cell open"></div>` : `<div class="cell"></div>`;
  }, "ssg")}
  <div class="legend"><span><i style="background:color-mix(in srgb,var(--ok) 22%,transparent)"></i>비어 있음</span><span><i style="background:var(--ink)"></i>매주 레슨</span><span><i style="background:linear-gradient(135deg,var(--ink) 50%,color-mix(in srgb,var(--ok) 22%,transparent) 50%)"></i>격주 레슨</span></div>`
  : `<div class="empty"><b>등록된 강사가 없습니다</b></div>`}`;
  const st = $("#st"); if (st) st.onchange = () => { schedT = st.value; vSched(); };
}

/* ---------------- 관리: 신청 ---------------- */
async function vManage(reload = true) {
  if (reload || !adminApps) {
    $("#app").innerHTML = `<p class="note">불러오는 중…</p>`;
    try { adminApps = await rpc("api_admin_applications", { p_status: "all" }); } catch (e) { $("#app").innerHTML = `<div class="banner bad">${esc(msgOf(e))}</div>`; return; }
    if (cur() !== "manage") return;
  }
  const A = adminApps, c = (s) => A.filter((a) => a.status === s).length;
  const sh = A.filter((a) => (filter === "all" || a.status === filter) && (!q || [a.student_name, a.complex, a.instrument, a.phone, a.teacher_name].join(" ").includes(q)));
  $("#app").innerHTML = `<section class="hero"><small>디렉터 전용</small><h1>신청 관리</h1><p>신청은 접수 즉시 강사·시간이 자동 확정됩니다. 여기서는 상태를 넘기고, 필요하면 같은 시간에 비어 있는 다른 강사로 옮깁니다. 대면 레슨 신청은 같은 권역 강사로만 옮길 수 있습니다.</p></section>
  <div class="toolbar">${[["all", `전체 ${A.length}`], ...Object.entries(STATUS).map(([k, v]) => [k, `${v.l} ${c(k)}`])].map(([k, l]) => `<button class="fc" type="button" data-f="${k}" aria-pressed="${filter === k}">${l}</button>`).join("")}
   <input class="grow" type="text" id="q" placeholder="이름·단지·악기·강사 검색" value="${esc(q)}" aria-label="검색"><button class="btn g sm" id="csv" type="button" ${A.length ? "" : "disabled"}>CSV 다운로드</button></div>
  ${!A.length ? `<div class="empty"><b>아직 들어온 신청이 없습니다</b><span>입주민이 ‘수강 신청’에서 시간을 고르면 이곳에 표시됩니다.</span></div>`
   : !sh.length ? `<div class="empty"><b>조건에 맞는 신청이 없습니다</b></div>`
   : `<div class="list">${sh.map((a) => { const st = STATUS[a.status] || STATUS.matched; return `<article class="card" data-id="${esc(a.id)}"><div class="ch"><h3>${esc(a.student_name)}${a.guardian_name ? ` <span class="note">보호자 ${esc(a.guardian_name)}</span>` : ""}</h3><span class="pill t-${st.t}">${st.l}</span><span class="m num">${fmtD(a.created_at)}</span></div>
    <dl class="facts">${[["반·악기", `${a.class_name} · ${a.instrument} · ${a.level}`], ["결제", `${a.pay_name} · ${won(a.amount)}`], ["레슨 시간", `${a.slot_label || "해제됨"} (${a.weekly ? "매주" : "격주"})`], ["수업 방식", modeLabel(a.offline_per_month, a.venue_name)], ["담당 강사", (a.teacher_name || "미배정") + (a.chosen_teacher ? " (수강생 선택)" : "")], ["연락처", a.phone], ["단지·동", `${a.complex} ${a.dong || ""}`]].map(([k, v]) => `<div><dt>${k}</dt><dd class="num">${esc(v)}</dd></div>`).join("")}</dl>
    ${a.note ? `<p class="note">수강생 메모: ${esc(a.note)}</p>` : ""}
    ${a.status === "canceled" ? "" : `<div class="ctrl">
     <label class="field"><span>상태</span><select data-k="status">${["trial", "matched", "active"].map((s) => `<option value="${s}" ${a.status === s ? "selected" : ""}>${STATUS[s].l}</option>`).join("")}</select></label>
     <label class="field" style="flex-basis:260px"><span>운영 메모</span><input type="text" data-k="memo" value="${esc(a.admin_memo || "")}" placeholder="예: 체험 후 주 2회 희망"></label>
     <button class="btn g sm" type="button" data-save>상태·메모 저장</button>
     <button class="btn g sm" type="button" data-move>다른 강사로 이동</button>
     <button class="btn x sm" type="button" data-cancel>취소·시간 해제</button>
     <label class="field" data-movebox hidden><span>같은 시간 가능 강사</span><select data-k="move"></select></label></div>`}</article>`; }).join("")}</div>`}`;
  document.querySelectorAll(".fc").forEach((b) => (b.onclick = () => { filter = b.dataset.f; vManage(false); }));
  const qi = $("#q"); qi.oninput = () => { q = qi.value.trim(); const p = qi.selectionStart; vManage(false); const n = $("#q"); n.focus(); n.setSelectionRange(p, p); };
  const cv = $("#csv"); if (cv) cv.onclick = csv;
  document.querySelectorAll(".card[data-id]").forEach((cd) => {
    const id = cd.dataset.id;
    cd.querySelector("[data-save]")?.addEventListener("click", async () => {
      try { await rpc("api_admin_set_status", { p_app: id, p_status: cd.querySelector("[data-k=status]").value, p_memo: cd.querySelector("[data-k=memo]").value }); toast("저장했습니다"); vManage(); } catch (e) { toast(msgOf(e)); }
    });
    cd.querySelector("[data-move]")?.addEventListener("click", async () => {
      try {
        const o = await rpc("api_admin_move_options", { p_app: id });
        if (!o.length) return toast("같은 시간(대면이면 같은 권역)에 비어 있는 다른 강사가 없습니다");
        const box = cd.querySelector("[data-movebox]"), sel = box.querySelector("select");
        sel.innerHTML = `<option value="">강사 선택</option>` + o.map((t) => `<option value="${esc(t.teacher_id)}">${esc(t.name)} (담당 ${t.students}명)</option>`).join("");
        box.hidden = false;
        sel.onchange = async () => { if (!sel.value) return; try { const r = await rpc("api_admin_move", { p_app: id, p_teacher: sel.value }); toast(`${r.teacher_name} 강사로 옮겼습니다`); vManage(); } catch (e) { toast(msgOf(e)); } };
      } catch (e) { toast(msgOf(e)); }
    });
    const cx = cd.querySelector("[data-cancel]");
    if (cx) cx.onclick = async () => {
      if (cx.dataset.arm !== "1") { cx.dataset.arm = "1"; cx.textContent = "한 번 더 누르면 해제"; return; }
      try { await rpc("api_admin_cancel", { p_app: id }); toast("취소하고 시간을 해제했습니다"); vManage(); } catch (e) { toast(msgOf(e)); }
    };
  });
}
function csv() {
  const C = [["신청일", (a) => a.created_at], ["상태", (a) => (STATUS[a.status] || {}).l], ["수강생", (a) => a.student_name], ["보호자", (a) => a.guardian_name], ["연락처", (a) => a.phone], ["단지", (a) => a.complex], ["동", (a) => a.dong],
    ["반", (a) => a.class_name], ["악기", (a) => a.instrument], ["결제", (a) => a.pay_name], ["금액", (a) => a.amount], ["레슨시간", (a) => a.slot_label], ["주기", (a) => (a.weekly ? "매주" : "격주")], ["월 대면", (a) => a.offline_per_month || 0], ["대면 장소", (a) => a.venue_name || ""], ["강사", (a) => a.teacher_name], ["강사 선택", (a) => (a.chosen_teacher ? "수강생 선택" : "자동")], ["운영메모", (a) => a.admin_memo]];
  const cell = (v) => { let s = String(v ?? ""); if (/^[=+\-@]/.test(s)) s = "'" + s; return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
  const rows = [C.map((c) => c[0]).join(",")].concat(adminApps.map((a) => C.map((c) => cell(c[1](a))).join(",")));
  const blob = new Blob(["﻿" + rows.join("\n")], { type: "text/csv;charset=utf-8" });
  const a = document.createElement("a"); a.href = URL.createObjectURL(blob); a.download = `레슨신청_${new Date().toLocaleDateString("sv")}.csv`; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

/* ---------------- 관리: 강사 랭킹 ---------------- */
async function vRank(editId) {
  if (editId !== undefined) {
    let d = null;
    if (editId) { try { d = await rpc("api_admin_teacher_detail", { p_teacher: editId }); } catch (e) { return toast(msgOf(e)); } }
    loadTEdit(d, true);
    $("#app").innerHTML = `<section class="hero"><small>디렉터 전용</small><h1>${d ? `${esc(d.name)} 시간표 수정` : "강사 직접 추가"}</h1><p>계정이 없는 강사도 디렉터가 대신 시간표를 입력할 수 있습니다. 직접 추가한 강사는 자동 승인됩니다.</p><p><button class="btn g sm" id="back" type="button">← 랭킹으로</button></p></section>${editorHTML()}`;
    $("#back").onclick = () => vRank();
    bindEditor(async (p) => rpc("api_admin_save_teacher", { p_teacher: editId || null, p }), () => vRank());
    return;
  }
  $("#app").innerHTML = `<p class="note">불러오는 중…</p>`;
  let T; try { T = await rpc("api_admin_teachers"); } catch (e) { $("#app").innerHTML = `<div class="banner bad">${esc(msgOf(e))}</div>`; return; }
  if (cur() !== "ranking") return;
  const R = T.filter((t) => t.approved), P = T.filter((t) => !t.approved);
  $("#app").innerHTML = `<section class="hero"><small>디렉터 전용</small><h1>강사 랭킹</h1><p>포인트 = 평점 × 20 + 담당 수강생 × 5. 신청이 들어오면 그 시간에 비어 있고 정원이 남은 강사 중 포인트가 높은 순서로 자동 배정됩니다.</p>
  <p><button class="btn p sm" id="addT" type="button">강사 직접 추가</button></p></section>
  ${R.length ? `<div class="scroll"><table class="stack-t"><thead><tr><th>순위</th><th>강사</th><th>악기</th><th class="r">평점(1–5)</th><th class="r">정원</th><th class="r">담당</th><th class="r">포인트</th><th></th></tr></thead><tbody>
   ${R.map((t) => `<tr data-t="${esc(t.id)}"><td data-l="순위"><span class="rank">${t.rank_no}</span></td><td data-l="강사"><b>${esc(t.name)}</b><br><span class="note">${esc(t.intro || "")}</span></td><td data-l="악기">${esc((t.instruments || []).join(", "))}</td>
    <td class="r" data-l="평점"><input type="number" min="1" max="5" step="0.1" value="${t.rating}" data-k="rating" aria-label="평점" style="width:84px"></td>
    <td class="r" data-l="정원"><input type="number" min="1" max="100" step="1" value="${t.capacity}" data-k="capacity" aria-label="정원" style="width:76px"></td>
    <td class="r num" data-l="담당">${t.students}</td><td class="r num" data-l="포인트"><b>${t.points}</b></td>
    <td data-l=""><div style="display:flex;gap:6px;flex-wrap:wrap"><button class="btn g sm" data-edit type="button">시간표</button><button class="btn x sm" data-off type="button">승인 해제</button></div></td></tr>`).join("")}</tbody></table></div>`
   : `<div class="empty"><b>승인된 강사가 없습니다</b><span>아래 승인 대기 강사를 승인하거나 직접 추가하세요.</span></div>`}
  <div class="sec"><h2>승인 대기 ${P.length}명</h2><span class="note">강사가 ‘강사 시간표’ 탭에서 저장하면 여기에 나타납니다</span></div>
  ${P.length ? `<div class="list">${P.map((t) => `<article class="card" data-t="${esc(t.id)}"><div class="ch"><h3>${esc(t.name)}</h3><span class="pill t-warn">승인 대기</span><span class="m">주 ${t.open_slots}칸 가능</span></div>
   <p class="note">${esc((t.instruments || []).join(", "))}${t.intro ? " · " + esc(t.intro) : ""}</p><div style="display:flex;gap:8px"><button class="btn p sm" data-on type="button">승인</button><button class="btn g sm" data-edit type="button">시간표 보기</button></div></article>`).join("")}</div>` : `<p class="note">대기 중인 강사가 없습니다.</p>`}`;
  $("#addT").onclick = () => vRank(null);
  document.querySelectorAll("[data-t]").forEach((r) => {
    const id = r.dataset.t, up = async (m, msg) => { try { await rpc("api_admin_update_teacher", { p_teacher: id, p_approved: m.approved ?? null, p_rating: m.rating ?? null, p_capacity: m.capacity ?? null }); toast(msg); vRank(); } catch (e) { toast(msgOf(e)); } };
    r.querySelectorAll("input[data-k]").forEach((i) => (i.onchange = () => up({ [i.dataset.k]: Math.max(1, Number(i.value) || 1) }, "저장했습니다")));
    r.querySelector("[data-edit]")?.addEventListener("click", () => vRank(id));
    r.querySelector("[data-off]")?.addEventListener("click", () => up({ approved: false }, "승인을 해제했습니다. 기존 예약은 유지됩니다"));
    r.querySelector("[data-on]")?.addEventListener("click", () => up({ approved: true }, "승인했습니다"));
  });
}

/* ---------------- 관리: 레슨비·손익 ---------------- */
async function vPricing() {
  $("#app").innerHTML = `<p class="note">불러오는 중…</p>`;
  let k; try { [catalog, k] = await Promise.all([rpc("api_catalog"), rpc("api_admin_kpi")]); } catch (e) { $("#app").innerHTML = `<div class="banner bad">${esc(msgOf(e))}</div>`; return; }
  if (cur() !== "pricing") return;
  const P = JSON.parse(JSON.stringify(catalog)), F = { ...k.finance };
  const inp = (g, i, key, v, t, ex = "") => `<input type="${t}" data-g="${g}" data-i="${i}" data-k="${key}" value="${esc(v)}" ${ex} aria-label="${key}">`;
  $("#app").innerHTML = `<section class="hero"><small>디렉터 전용</small><h1>레슨비·손익 설정</h1><p>저장하면 신청 화면 가격과 운영 현황의 손익 계산이 즉시 바뀝니다. 이미 접수된 신청 금액은 바뀌지 않습니다.</p></section>
  <div class="sec"><h2>반별 단가</h2></div><div class="scroll"><table><thead><tr><th>반</th><th>대상</th><th class="r">시간(분)</th><th class="r">회당 단가(원)</th></tr></thead><tbody>
  ${P.classes.map((c, i) => `<tr><td>${inp("classes", i, "name", c.name, "text")}</td><td>${inp("classes", i, "target", c.target, "text")}</td><td class="r">${inp("classes", i, "minutes", c.minutes, "number", 'min="10" step="5" style="width:90px"')}</td><td class="r">${inp("classes", i, "unit_price", c.unit_price, "number", 'min="0" step="1000" style="width:130px"')}</td></tr>`).join("")}</tbody></table></div>
  <div class="sec"><h2>월 레슨 횟수 플랜</h2><span class="note">월 2회 = 격주 1칸 · 월 4회 = 매주 1칸 · 월 8회 = 매주 2칸</span></div><div class="scroll"><table><thead><tr><th>플랜</th><th>표기</th><th class="r">월 횟수</th><th class="r">할인율(%)</th></tr></thead><tbody>
  ${P.plans.map((p, i) => `<tr><td>${inp("plans", i, "name", p.name, "text")}</td><td>${inp("plans", i, "tempo", p.tempo || "", "text")}</td><td class="r">${inp("plans", i, "monthly_count", p.monthly_count, "number", 'min="2" max="20" step="2" style="width:80px"')}</td><td class="r">${inp("plans", i, "discount", Math.round(p.discount * 1000) / 10, "number", 'data-pct min="0" max="50" step="0.5" style="width:80px"')}</td></tr>`).join("")}</tbody></table></div>
  <div class="sec"><h2>쿠폰(회차권)</h2><span class="note">쿠폰 수강생도 매주 1칸을 고정 배정합니다</span></div><div class="scroll"><table><thead><tr><th>쿠폰</th><th class="r">횟수</th><th class="r">할인율(%)</th><th class="r">유효기간(일)</th></tr></thead><tbody>
  ${P.coupons.map((c, i) => `<tr><td>${inp("coupons", i, "name", c.name, "text")}</td><td class="r">${inp("coupons", i, "lesson_count", c.lesson_count, "number", 'min="1" step="1" style="width:80px"')}</td><td class="r">${inp("coupons", i, "discount", Math.round(c.discount * 1000) / 10, "number", 'data-pct min="0" max="50" step="0.5" style="width:80px"')}</td><td class="r">${inp("coupons", i, "valid_days", c.valid_days, "number", 'min="7" step="1" style="width:90px"')}</td></tr>`).join("")}</tbody></table></div>
  <div class="sec"><h2>손익 가정</h2><span class="note">엑셀 ‘가정’ 시트와 같은 항목</span></div>
  <div class="g2" style="max-width:860px">
   <label class="field"><span>월 고정비 (원)</span><input type="number" id="f-fixed_cost" min="0" step="10000" value="${F.fixed_cost}"></label>
   <label class="field"><span>강사 지급률 (%)</span><input type="number" id="f-tutor_rate" min="0" max="95" step="0.5" value="${Math.round(F.tutor_rate * 1000) / 10}"></label>
   <label class="field"><span>결제수수료 (%)</span><input type="number" id="f-pg_rate" min="0" max="20" step="0.1" value="${Math.round(F.pg_rate * 1000) / 10}"></label>
   <label class="field"><span>아파트너 배분 (%)</span><input type="number" id="f-aptner_share" min="0" max="80" step="1" value="${Math.round(F.aptner_share * 1000) / 10}"></label>
   <label class="field"><span>강사 기본 정원 (명)</span><input type="number" id="f-default_capacity" min="1" max="100" step="1" value="${F.default_capacity}"></label>
   <label class="field"><span>대면 회차 추가금 (원/회)</span><input type="number" id="f-offline_surcharge" min="0" max="200000" step="1000" value="${F.offline_surcharge ?? 10000}"></label></div>
  <p class="note" style="margin-top:10px">고정비 프리셋: <button class="btn g sm" type="button" data-fx="4000000">대표 인건비 300만 + 마케팅 100만</button> <button class="btn g sm" type="button" data-fx="4450000">매니저 1명 (445만)</button></p>
  <div style="display:flex;gap:10px;margin-top:20px;flex-wrap:wrap"><button class="btn p" id="ps" type="button">설정 저장</button><button class="btn g" id="pr" type="button">되돌리기</button></div>
  <div class="sec"><h2>권역·대면 장소</h2><span class="note">수강생은 권역과 장소를 고르고, 그 권역을 맡는 강사만 배정됩니다. 지우는 대신 ‘사용’을 끄세요.</span></div>
  <div id="places"><p class="note">불러오는 중…</p></div>`;
  loadPlaces();
  document.querySelectorAll("input[data-g]").forEach((i) => (i.oninput = () => {
    const o = P[i.dataset.g][+i.dataset.i], key = i.dataset.k;
    if (i.type === "number") { let v = parseFloat(i.value); if (!isFinite(v) || v < 0) v = 0; o[key] = i.hasAttribute("data-pct") ? Math.min(v, 89) / 100 : v; } else o[key] = i.value;
  }));
  document.querySelectorAll("[data-fx]").forEach((b) => (b.onclick = () => { $("#f-fixed_cost").value = b.dataset.fx; toast("저장해야 반영됩니다"); }));
  $("#pr").onclick = vPricing;
  $("#ps").onclick = async () => {
    const num = (id) => parseFloat($("#f-" + id).value);
    try {
      await rpc("api_admin_save_pricing", { p: { classes: P.classes, plans: P.plans, coupons: P.coupons } });
      await rpc("api_admin_save_finance", { p: { fixed_cost: Math.round(num("fixed_cost")), tutor_rate: num("tutor_rate") / 100, pg_rate: num("pg_rate") / 100, aptner_share: num("aptner_share") / 100, default_capacity: Math.round(num("default_capacity")), offline_surcharge: Math.round(num("offline_surcharge")) } });
      catalog = await rpc("api_catalog"); toast("설정을 저장했습니다");
    } catch (e) { toast(msgOf(e) + " (입력값 범위를 확인해 주세요)"); }
  };
}

/* ---------------- 관리: 권역·장소 ---------------- */
let PL = null;
async function loadPlaces() {
  try { PL = await rpc("api_admin_places"); } catch (e) { if ($("#places")) $("#places").innerHTML = `<div class="banner bad">${esc(msgOf(e))}</div>`; return; }
  drawPlaces();
}
function drawPlaces() {
  const box = $("#places"); if (!box) return;
  const rOpt = (sel) => PL.regions.map((r, i) => `<option value="${i}" ${sel === i ? "selected" : ""}>${esc(r.name || "(새 권역)")}</option>`).join("");
  const rIdx = (v) => { const i = PL.regions.findIndex((r) => r.id && r.id === v.region_id); return i >= 0 ? i : PL.regions.findIndex((r) => r.name === v.region_name); };
  box.innerHTML = `<div class="two"><div><div class="scroll"><table><thead><tr><th>권역</th><th class="r">강사</th><th class="r">사용</th></tr></thead><tbody>
    ${PL.regions.map((r, i) => `<tr><td><input type="text" data-r="${i}" data-k="name" value="${esc(r.name)}" placeholder="예: 송파·강동" aria-label="권역 이름"></td><td class="r num">${r.teachers ?? 0}명</td><td class="r"><input type="checkbox" data-r="${i}" data-k="active" ${r.active !== false ? "checked" : ""} aria-label="사용"></td></tr>`).join("")}</tbody></table></div>
    <button class="btn g sm" type="button" id="addR" style="margin-top:8px">+ 권역 추가</button></div>
   <div><div class="scroll"><table><thead><tr><th>장소</th><th>주소</th><th>권역</th><th class="r">사용</th></tr></thead><tbody>
    ${PL.venues.map((v, i) => `<tr><td><input type="text" data-v="${i}" data-k="name" value="${esc(v.name)}" placeholder="예: ○○아파트 음악실" aria-label="장소 이름"></td><td><input type="text" data-v="${i}" data-k="address" value="${esc(v.address)}" placeholder="도로명 주소" aria-label="주소"></td><td><select data-v="${i}" data-k="region" aria-label="권역">${rOpt(rIdx(v))}</select></td><td class="r"><input type="checkbox" data-v="${i}" data-k="active" ${v.active !== false ? "checked" : ""} aria-label="사용"></td></tr>`).join("")}</tbody></table></div>
    <button class="btn g sm" type="button" id="addV" style="margin-top:8px" ${PL.regions.length ? "" : "disabled"}>+ 장소 추가</button></div></div>
  <div style="margin-top:14px"><button class="btn p" type="button" id="plSave">권역·장소 저장</button></div>`;
  box.querySelectorAll("[data-r]").forEach((i) => (i.oninput = i.onchange = () => { const r = PL.regions[+i.dataset.r]; if (i.dataset.k === "active") r.active = i.checked; else r.name = i.value; }));
  box.querySelectorAll("[data-v]").forEach((i) => (i.oninput = i.onchange = () => { const v = PL.venues[+i.dataset.v], k = i.dataset.k;
    if (k === "active") v.active = i.checked; else if (k === "region") { const r = PL.regions[+i.value]; v.region_id = r.id || ""; v.region_name = r.name; } else v[k] = i.value; }));
  $("#addR").onclick = () => { PL.regions.push({ id: null, name: "", active: true, teachers: 0 }); drawPlaces(); };
  $("#addV").onclick = () => { const r = PL.regions[0]; PL.venues.push({ id: null, region_id: r.id || "", region_name: r.name, name: "", address: "", active: true }); drawPlaces(); };
  $("#plSave").onclick = async () => {
    if (PL.regions.some((r) => !String(r.name || "").trim()) || PL.venues.some((v) => !String(v.name || "").trim())) return toast("권역과 장소 이름을 모두 입력해 주세요");
    try {
      await rpc("api_admin_save_places", { p: { regions: PL.regions.map((r) => ({ id: r.id, name: r.name.trim(), active: r.active !== false })),
        venues: PL.venues.map((v) => ({ id: v.id, region_id: v.region_id || null, region_name: v.region_name || null, name: v.name.trim(), address: v.address || "", active: v.active !== false })) } });
      catalog = await rpc("api_catalog"); toast("권역·장소를 저장했습니다"); loadPlaces();
    } catch (e) { toast(msgOf(e)); }
  };
}

/* ---------------- 시작 ---------------- */
async function loadMe() { if (!session) { me = { logged_in: false, is_admin: false, is_teacher: false }; return; } try { me = await rpc("api_me"); } catch { me = { logged_in: !!session, is_admin: false, is_teacher: false }; } }
(async function start() {
  $("#siteName").textContent = CFG.SITE_NAME || "동물원 클래식";
  document.title = CFG.SITE_NAME || document.title;
  $("#foot").textContent = CFG.CONTACT || "";
  captureRedirect();
  if (!CONFIGURED) return render();
  try { [catalog] = await Promise.all([rpc("api_catalog"), loadMe()]); }
  catch (e) { chrome(); $("#app").innerHTML = `<div class="banner bad"><b>서버에 연결하지 못했습니다.</b> config.js의 주소·공개 키와 sql/06_web_api.sql 실행 여부를 확인해 주세요. (${esc(msgOf(e))})</div>`; return; }
  render();
})();
})();
