-- المرحلة 8ج: النتائج النهائية وفق «اللائحة العامة للتقويم والاختبارات» (القرار الوزاري رقم 1 لسنة 2019)
-- الحكم يُحسب من الكشوف المعتمدة فقط، ثم: حساب ← مراجعة ← قرار المجلس المدرسي (م97) ← إعلان؛ والدور الثاني (م86) بالمسار نفسه
-- كل الجداول مغلقة أمام القراءة والكتابة المباشرة؛ الوصول عبر الدوال أدناه فقط

alter table public.gb_comps add column if not exists final boolean not null default false;   -- بند اختبار نهاية الفصل

create table if not exists public.rs_rules (
  year_id uuid not null references public.gb_years(id),
  grade text not null check (btrim(grade) <> ''),
  stage text not null check (stage in ('self','g3','basic','g9','sec1','sec2','g12','other')),
  resit_max int not null check (resit_max between 0 and 20),       -- أكثر عدد مواد يدخل الدور الثاني (م86)
  resit_days int not null check (resit_days between 0 and 120),    -- أيام بين إقرار النتيجة والدور الثاني (م86)
  need_final boolean not null,                                     -- حضور اختبار الفصل الأخير شرط للنجاح (م16/2/7، م19)
  l_exc numeric not null, l_vgood numeric not null, l_good numeric not null,   -- حدود التقديرات (م76)
  custom text,                                                     -- سبب مخالفة أرقام اللائحة إن عُدّلت
  by_user uuid, at timestamptz not null default now(),
  primary key (year_id, grade),
  check (l_exc <= 100 and l_exc > l_vgood and l_vgood > l_good and l_good > 0)
);
create table if not exists public.rs_cases (
  id uuid primary key default gen_random_uuid(),
  year_id uuid not null, grade text not null,
  student_id uuid not null references public.students(id),
  kind text not null check (kind in ('subject','all','year1','year3','exempt','quit','attend','board_up','board_stay','board_help')),
  subject_id uuid references public.gb_subjects(id), term_id uuid references public.gb_terms(id),
  art int, note text not null default '',
  by_user uuid, at timestamptz not null default now(),
  void_at timestamptz, void_by uuid, void_reason text,
  foreign key (year_id, grade) references public.rs_rules(year_id, grade)
);
create index if not exists rs_cases_grade on public.rs_cases(year_id, grade);
create index if not exists rs_cases_student on public.rs_cases(student_id);
create index if not exists rs_cases_subject on public.rs_cases(subject_id);
create index if not exists rs_cases_term on public.rs_cases(term_id);
-- نتائج الصفين السابقين من 100: السابع والثامن لشهادة التاسع (م16/3)، والأول والثاني الثانوي للتراكمي (م20)
create table if not exists public.rs_prior (
  subject_id uuid not null references public.gb_subjects(id),
  student_id uuid not null references public.students(id),
  lvl int not null check (lvl in (1,2)),
  mark numeric not null check (mark >= 0 and mark <= 100 and mark = trunc(mark)),
  source text not null default 'manual' check (source in ('manual','excel','auto')),
  by_user uuid, at timestamptz not null default now(),
  primary key (subject_id, student_id, lvl)
);
create index if not exists rs_prior_student on public.rs_prior(student_id);
create table if not exists public.rs_runs (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),
  year_id uuid not null, grade text not null, round int not null check (round in (1,2)),
  status text not null default 'calc' check (status in ('calc','reviewed','approved','published')),
  sig text not null, rule jsonb not null,
  calc_by uuid, calc_at timestamptz not null default now(),
  review_by uuid, review_at timestamptz,
  council_no text, council_date date, council text[],              -- قرار المجلس المدرسي (م97)
  approve_by uuid, approve_at timestamptz,
  publish_by uuid, publish_at timestamptz,
  reopened int not null default 0, note text,
  unique (year_id, grade, round),
  foreign key (year_id, grade) references public.rs_rules(year_id, grade)
);
create index if not exists rs_runs_org on public.rs_runs(org_id);
create table if not exists public.rs_rows (
  run_id uuid not null references public.rs_runs(id),
  student_id uuid not null references public.students(id),
  section text not null default '', track text not null default '',
  res text not null, total numeric, mx numeric, av numeric, label text, fails int not null default 0,
  d jsonb not null,
  primary key (run_id, student_id)
);
create index if not exists rs_rows_student on public.rs_rows(student_id);
create table if not exists public.rs_resit (
  subject_id uuid not null references public.gb_subjects(id),
  student_id uuid not null references public.students(id),
  mark numeric check (mark is null or mark >= 0),
  flag text check (flag in ('absent','barred')),
  by_user uuid, at timestamptz not null default now(),
  primary key (subject_id, student_id),
  check ((mark is null) <> (flag is null))
);
create index if not exists rs_resit_student on public.rs_resit(student_id);
create table if not exists public.rs_log (
  id bigint generated always as identity primary key,
  org_id uuid not null, year_id uuid not null, grade text not null, round int, student_id uuid,
  event text not null, old text, new text, reason text,
  by_user uuid, at timestamptz not null default now()
);
create index if not exists rs_log_grade on public.rs_log(year_id, grade, id desc);

do $$ declare t text; begin
  foreach t in array array['rs_rules','rs_cases','rs_prior','rs_runs','rs_rows','rs_resit','rs_log'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
  end loop;
  revoke all on sequence public.rs_log_id_seq from public, anon, authenticated;
end $$;

create or replace function public.rs_log_lock() returns trigger language plpgsql set search_path = public as $$
begin raise exception 'سجل النتائج غير قابل للتعديل أو الحذف. الحل: سجّل إجراءً جديداً'; end $$;
drop trigger if exists rs_lock on public.rs_log;
create trigger rs_lock before update or delete on public.rs_log for each row execute function public.rs_log_lock();
drop trigger if exists rs_lock_t on public.rs_log;
create trigger rs_lock_t before truncate on public.rs_log for each statement execute function public.rs_log_lock();

-- بعد مراجعة النتيجة تُقفل كشوف الصف ومواده وتوزيعه حتى تُعاد النتيجة إلى الحساب
create or replace function public.rs_guard() returns trigger language plpgsql security definer set search_path = public as $$
declare y uuid; g text; begin
  if tg_table_name = 'gb_sheets' then
    if new.status = old.status or old.status <> 'approved' then return new; end if;
    select s.year_id, s.grade into y, g from public.gb_comps c join public.gb_subjects s on s.id = c.subject_id where c.id = new.comp_id;
  elsif tg_table_name = 'gb_comps' then
    select s.year_id, s.grade into y, g from public.gb_subjects s where s.id = case when tg_op = 'DELETE' then old.subject_id else new.subject_id end;
  else
    y := case when tg_op = 'DELETE' then old.year_id else new.year_id end; g := case when tg_op = 'DELETE' then old.grade else new.grade end;
  end if;
  if exists (select 1 from public.rs_runs r where r.year_id = y and r.grade = g and r.status <> 'calc') then
    raise exception 'نتيجة «%» رُوجعت أو اعتُمدت، فلا تتغير درجات الصف ولا مواده. الحل: تُعاد النتيجة إلى الحساب من «النتائج» بسبب مكتوب أولاً', g; end if;
  return case when tg_op = 'DELETE' then old else new end; end $$;
drop trigger if exists rs_guard on public.gb_sheets;
create trigger rs_guard before update on public.gb_sheets for each row execute function public.rs_guard();
drop trigger if exists rs_guard on public.gb_comps;
create trigger rs_guard before insert or update or delete on public.gb_comps for each row execute function public.rs_guard();
drop trigger if exists rs_guard on public.gb_subjects;
create trigger rs_guard before insert or update or delete on public.gb_subjects for each row execute function public.rs_guard();

-- ===== أدوات =====
-- رقم الصف (1-12) من اسمه؛ فارغ إن لم يُعرف
create or replace function public.rs_no(p text) returns int language plpgsql immutable set search_path = public as $$
declare g text := ' ' || regexp_replace(translate(lower(coalesce(p,'')), 'أإآةى٠١٢٣٤٥٦٧٨٩', 'ااءهي0123456789'), '[^a-z0-9ء-ي]+', ' ', 'g') || ' '; hi boolean; k int; begin
  g := replace(g, 'ء', 'ا'); hi := g ~ ' (ال)?ثانوي(ه)? '; g := regexp_replace(g, ' (ال)?ثانوي(ه)?(?= )', '', 'g');
  k := case when g ~ ' (ال)?حادي(ه)? عشر(ه)? ' then 11 when g ~ ' (ال)?ثاني(ه)? عشر(ه)? ' then 12 when g ~ ' (ال)?عاشر(ه)? ' then 10
    when g ~ ' (ال)?(اول|اولي) ' then 1 when g ~ ' (ال)?ثاني(ه)? ' then 2 when g ~ ' (ال)?ثالث(ه)? ' then 3 when g ~ ' (ال)?رابع(ه)? ' then 4 when g ~ ' (ال)?خامس(ه)? ' then 5
    when g ~ ' (ال)?سادس(ه)? ' then 6 when g ~ ' (ال)?سابع(ه)? ' then 7 when g ~ ' (ال)?ثامن(ه)? ' then 8 when g ~ ' (ال)?تاسع(ه)? ' then 9
    else (regexp_match(g, ' (1[0-2]|[1-9]) '))[1]::int end;
  return case when hi and k <= 3 then k + 9 when hi and k < 10 then null else k end; end $$;
create or replace function public.rs_stage(p text) returns text language sql immutable set search_path = public as $$
  select case public.rs_no(p) when 1 then 'self' when 2 then 'self' when 3 then 'g3' when 9 then 'g9' when 10 then 'sec1' when 11 then 'sec2' when 12 then 'g12' else case when public.rs_no(p) between 4 and 8 then 'basic' end end $$;
create or replace function public.rs_norm(p text) returns text language sql immutable set search_path = public as $$
  select regexp_replace(regexp_replace(btrim(translate(coalesce(p,''), 'أإآةىـ', 'اااهي')), '(^| )ال', '\1', 'g'), '\s+', ' ', 'g') $$;

create or replace function public.rs_view(p_org uuid) returns void language plpgsql stable security definer set search_path = public as $$
begin if p_org is null or not public.gb_lead(p_org) then raise exception 'النتائج لإدارة الجهة ومسؤولي الامتحانات والاعتماد. الحل: اطلب من مدير المنصة إضافة الدور لك'; end if; end $$;

-- قفل واحد لكل صف في العام: كل تغيير يخص نتيجته يمر به
create or replace function public.rs_open(p_year uuid, p_grade text, p_round int) returns public.rs_rules language plpgsql security definer set search_path = public as $$
declare y public.gb_years := public.gb_year_open(p_year); r public.rs_rules; st text; begin
  perform public.gb_need_mgr(y.org_id);
  select * into r from public.rs_rules where year_id = p_year and grade = p_grade for update;
  if r.year_id is null then raise exception 'لم تُحدَّد قواعد هذا الصف بعد. الحل: احفظ قواعد الصف من «الجاهزية» أولاً'; end if;
  select max(status) filter (where status <> 'calc') into st from public.rs_runs where year_id = p_year and grade = p_grade and (round >= p_round);
  if st is not null then raise exception 'النتيجة رُوجعت أو اعتُمدت، فلا تقبل تعديلاً. الحل: أعدها إلى الحساب بسبب مكتوب أولاً'; end if;
  return r; end $$;

-- ===== القواعد =====
create or replace function public.rs_rule_save(p_year uuid, p_grade text, p jsonb) returns void language plpgsql security definer set search_path = public as $$
declare y public.gb_years := public.gb_year_open(p_year); o public.rs_rules; s text := p->>'stage'; rm int; rd int; nf boolean; a numeric; b numeric; c numeric; drm int; dnf boolean; df boolean; why text := nullif(btrim(coalesce(p->>'custom','')),''); begin
  perform public.gb_need_mgr(y.org_id);
  if not exists (select 1 from public.gb_enroll where year_id = p_year and grade = p_grade) then raise exception 'لا طلاب مقيدين في هذا الصف. الحل: قيّدهم من «الإعداد»'; end if;
  if s is null or s not in ('self','g3','basic','g9','sec1','sec2','g12','other') then raise exception 'اختر مرحلة الصف. الحل: اخترها من القائمة'; end if;
  drm := case when s in ('basic','g9') then 2 when s in ('sec1','sec2') then 3 else 0 end; dnf := s in ('basic','g9','sec1','sec2');
  rm := coalesce(nullif(p->>'resit_max','')::int, drm); rd := coalesce(nullif(p->>'resit_days','')::int, 14); nf := coalesce((p->>'need_final')::boolean, dnf);
  a := coalesce(nullif(p->>'l_exc','')::numeric, 90); b := coalesce(nullif(p->>'l_vgood','')::numeric, 80); c := coalesce(nullif(p->>'l_good','')::numeric, 65);
  if s in ('self','g3','g12') then rm := 0; nf := false; end if;
  if rm not between 0 and 20 or rd not between 0 and 120 then raise exception 'عدد مواد الدور الثاني أو أيامه غير صالح. الحل: اكتب عدداً صحيحاً معقولاً'; end if;
  if not (a <= 100 and a > b and b > c and c > 0) then raise exception 'حدود التقديرات غير مرتبة. الحل: ممتاز أكبر من جيد جداً، وجيد جداً أكبر من جيد'; end if;
  df := s <> 'other' and (rm, rd, nf, a, b, c) is distinct from (drm, 14, dnf, 90::numeric, 80::numeric, 65::numeric);
  if df and length(coalesce(why,'')) < 5 then raise exception 'الأرقام تخالف اللائحة العامة. الحل: اكتب سند التعديل، أو أعدها إلى أرقام اللائحة'; end if;
  if length(why) > 300 then raise exception 'السند أطول من المسموح. الحل: اختصره'; end if;
  insert into public.rs_rules(year_id, grade, stage, resit_max, resit_days, need_final, l_exc, l_vgood, l_good) values (p_year, p_grade, s, rm, rd, nf, a, b, c) on conflict do nothing;
  o := public.rs_open(p_year, p_grade, 1);
  update public.rs_rules set stage = s, resit_max = rm, resit_days = rd, need_final = nf, l_exc = a, l_vgood = b, l_good = c, custom = case when df then why end, by_user = auth.uid(), at = now() where year_id = p_year and grade = p_grade;
  insert into public.rs_log(org_id, year_id, grade, event, old, new, reason, by_user) values (y.org_id, p_year, p_grade, 'rule', case when o.by_user is not null then format('%s / %s / %s / %s / %s-%s-%s', o.stage, o.resit_max, o.resit_days, o.need_final, o.l_exc, o.l_vgood, o.l_good) end,
    format('%s / %s / %s / %s / %s-%s-%s', s, rm, rd, nf, a, b, c), case when df then why end, auth.uid()); end $$;

-- توزيع اللائحة: أعمال 20 + اختبار 30 لكل فصل (م16/2/5)، والصغرى 50 من 100 (م74، م75). لا يمس مادة لها توزيع
create or replace function public.rs_template(p_year uuid, p_grade text, p_items jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare y public.gb_years; r public.rs_rules := public.rs_open(p_year, p_grade, 1); it jsonb; nm text; tr text; ct boolean; i uuid; t uuid[]; n int := 0; sk text[] := '{}'; k int := 0; begin
  select * into y from public.gb_years where id = p_year;
  if r.stage = 'other' then raise exception 'توزيع اللائحة للتعليم العام فقط. الحل: اكتب توزيع هذا الصف من «الإعداد»'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) not between 1 and 40 then raise exception 'اختر مادة واحدة على الأقل'; end if;
  select array_agg(id order by no) into t from public.gb_terms where year_id = p_year;
  if cardinality(t) <> 2 then raise exception 'اللائحة توزع الدرجات على فصلين، وفي هذا العام %. الحل: أنشئ عاماً بفصلين، أو اكتب التوزيع من «الإعداد»', cardinality(t); end if;
  if exists (select 1 from public.gb_terms where year_id = p_year and status = 'closed') then raise exception 'في العام فصل مغلق. الحل: يعيد فتحه المدير الأكاديمي أولاً'; end if;
  for it in select value from jsonb_array_elements(p_items) loop
    nm := regexp_replace(btrim(coalesce(it->>'name','')), '\s+', ' ', 'g'); tr := btrim(coalesce(it->>'track','')); ct := coalesce((it->>'counted')::boolean, true); k := k + 1;
    if nm = '' or length(nm) > 80 or length(tr) > 40 then raise exception 'اسم إحدى المواد غير صالح. الحل: صحّحه'; end if;
    select id into i from public.gb_subjects where year_id = p_year and grade = p_grade and track = tr and name = nm for update;
    if i is null then insert into public.gb_subjects(year_id, org_id, grade, track, name, pass_min, counted, ord) values (p_year, y.org_id, p_grade, tr, nm, case when ct then 50 end, ct, k) returning id into i; end if;
    if exists (select 1 from public.gb_comps where subject_id = i) then sk := sk || nm; continue; end if;
    if r.stage = 'g12' then
      insert into public.gb_comps(subject_id, term_id, name, max, ord, final) values (i, t[1], 'اختبار الفصل الأول', 100, 1, true);
    elsif not ct then
      insert into public.gb_comps(subject_id, term_id, name, max, ord) values (i, t[1], 'حصيلة التقويم', 50, 1), (i, t[2], 'حصيلة التقويم', 50, 1);
    else
      insert into public.gb_comps(subject_id, term_id, name, max, ord, final) values (i, t[1], 'المحصلة الأولى', 20, 1, false), (i, t[1], 'اختبار نهاية الفصل الأول', 30, 2, true),
        (i, t[2], 'المحصلة الثانية', 20, 1, false), (i, t[2], 'اختبار نهاية الفصل الثاني', 30, 2, true);
    end if;
    update public.gb_subjects set pass_min = coalesce(pass_min, 50) where id = i and counted;
    n := n + 1;
  end loop;
  insert into public.rs_log(org_id, year_id, grade, event, new, by_user) values (y.org_id, p_year, p_grade, 'template', n::text, auth.uid());
  return jsonb_build_object('done', n, 'skipped', to_jsonb(sk)); end $$;

-- شعب قسم اللغات (إنجليزي): تُفصل كشوفها عن القسم العربي، ولا أثر لها في الحكم
alter table public.rs_rules add column if not exists langs text[] not null default '{}';
create or replace function public.rs_langs(p_year uuid, p_grade text, p_sections text[]) returns void language plpgsql security definer set search_path = public as $$
declare r public.rs_rules := public.rs_open(p_year, p_grade, 1); l text[] := array(select distinct x from unnest(coalesce(p_sections,'{}')) x where x is not null order by 1); begin
  if exists (select 1 from unnest(l) x where not exists (select 1 from public.gb_enroll e where e.year_id = p_year and e.grade = p_grade and e.section = x)) then raise exception 'إحدى الشعب ليست في هذا الصف. الحل: حدّث الصفحة'; end if;
  update public.rs_rules set langs = l where year_id = p_year and grade = p_grade;
  insert into public.rs_log(org_id, year_id, grade, event, old, new, by_user) select org_id, p_year, p_grade, 'langs', array_to_string(r.langs, '، '), array_to_string(l, '، '), auth.uid() from public.gb_years where id = p_year; end $$;

-- أي البنود هو اختبار نهاية الفصل
create or replace function public.rs_finals(p_year uuid, p_grade text, p_comps uuid[]) returns int language plpgsql security definer set search_path = public as $$
declare r public.rs_rules := public.rs_open(p_year, p_grade, 1); n int; begin
  if exists (select 1 from unnest(coalesce(p_comps,'{}')) x where not exists (select 1 from public.gb_comps c join public.gb_subjects s on s.id = c.subject_id where c.id = x and s.year_id = p_year and s.grade = p_grade)) then raise exception 'أحد البنود ليس من مواد هذا الصف. الحل: حدّث الصفحة'; end if;
  update public.gb_comps c set final = (c.id = any(coalesce(p_comps,'{}'))) from public.gb_subjects s where s.id = c.subject_id and s.year_id = p_year and s.grade = p_grade and c.final is distinct from (c.id = any(coalesce(p_comps,'{}')));
  get diagnostics n = row_count;
  insert into public.rs_log(org_id, year_id, grade, event, new, by_user) select org_id, p_year, p_grade, 'finals', n::text, auth.uid() from public.gb_years where id = p_year;
  return n; end $$;

-- ===== الحالات الخاصة: الحرمان (م93)، والإعفاء (م30، م31)، والانقطاع، وقرار لجنة الصفوف الأولى (م16/1) =====
create or replace function public.rs_case_add(p_year uuid, p_grade text, p jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare r public.rs_rules := public.rs_open(p_year, p_grade, 1); k text := p->>'kind'; st uuid := nullif(p->>'student','')::uuid; sb uuid := nullif(p->>'subject','')::uuid; tm uuid := nullif(p->>'term','')::uuid; a int := nullif(p->>'art','')::int; nt text := btrim(coalesce(p->>'note','')); e public.gb_enroll; i uuid; begin
  select * into e from public.gb_enroll where year_id = p_year and student_id = st and grade = p_grade and active;
  if e.student_id is null then raise exception 'الطالب ليس مقيداً في هذا الصف. الحل: اختره من القائمة'; end if;
  if k is null or k not in ('subject','all','year1','year3','exempt','quit','attend','board_up','board_stay','board_help') then raise exception 'اختر نوع الحالة. الحل: اخترها من القائمة'; end if;
  if k like 'board%' and r.stage not in ('self','g3') then raise exception 'قرار لجنة الترفيع للصفوف الثلاثة الأولى فقط (م16/1). الحل: اختر حالة أخرى'; end if;
  if k = 'attend' and r.stage <> 'g12' then raise exception 'شرط الحضور لطلاب الصف الثالث الثانوي (م21). الحل: اختر حالة أخرى'; end if;
  if k in ('subject','exempt') then
    if not exists (select 1 from public.gb_subjects s where s.id = sb and s.year_id = p_year and s.grade = p_grade and (s.track = '' or s.track = e.track)) then raise exception 'المادة ليست من مواد هذا الطالب. الحل: اخترها من القائمة'; end if;
  else sb := null; end if;
  if k = 'subject' then
    if not exists (select 1 from public.gb_comps c where c.subject_id = sb and c.term_id = tm and c.final) then raise exception 'لم يُحدَّد بند اختبار نهاية هذا الفصل للمادة. الحل: حدّده من «الجاهزية» أولاً'; end if;
  else tm := null; end if;
  if (k = 'subject' and coalesce(a,0) not between 2 and 11) or (k = 'all' and coalesce(a,0) not between 1 and 4) or (k = 'year1' and coalesce(a,0) not between 1 and 2) or (k = 'exempt' and coalesce(a,0) not in (30,31)) then raise exception 'اختر المخالفة أو سبب الإعفاء من نص اللائحة'; end if;
  if k not in ('subject','all','year1','exempt') then a := null; end if;
  if length(nt) not between 5 and 300 then raise exception 'اكتب رقم المحضر أو القرار وتاريخه بوضوح'; end if;
  if exists (select 1 from public.rs_cases c where c.year_id = p_year and c.grade = p_grade and c.student_id = st and c.void_at is null and (c.kind = k or (k like 'board%' and c.kind like 'board%')) and c.subject_id is not distinct from sb and c.term_id is not distinct from tm) then raise exception 'الحالة مسجلة لهذا الطالب من قبل. الحل: ألغِ السابقة أولاً إن أردت تغييرها'; end if;
  insert into public.rs_cases(year_id, grade, student_id, kind, subject_id, term_id, art, note, by_user) values (p_year, p_grade, st, k, sb, tm, a, nt, auth.uid()) returning id into i;
  insert into public.rs_log(org_id, year_id, grade, student_id, event, new, reason, by_user) select y.org_id, p_year, p_grade, st, 'case', k || coalesce('/' || a, '') || coalesce(' ' || (select name from public.gb_subjects where id = sb), ''), nt, auth.uid() from public.gb_years y where y.id = p_year;
  return i; end $$;

create or replace function public.rs_case_void(p_id uuid, p_reason text) returns void language plpgsql security definer set search_path = public as $$
declare c public.rs_cases; r public.rs_rules; begin
  select * into c from public.rs_cases where id = p_id; if c.id is null then raise exception 'الحالة غير موجودة. الحل: حدّث الصفحة'; end if;
  r := public.rs_open(c.year_id, c.grade, 1); select * into c from public.rs_cases where id = p_id for update;
  if c.void_at is not null then raise exception 'أُلغيت هذه الحالة من قبل. الحل: حدّث الصفحة'; end if;
  if length(btrim(coalesce(p_reason,''))) not between 5 and 300 then raise exception 'اكتب سبب إلغاء الحالة بوضوح'; end if;
  update public.rs_cases set void_at = now(), void_by = auth.uid(), void_reason = btrim(p_reason) where id = p_id;
  insert into public.rs_log(org_id, year_id, grade, student_id, event, old, reason, by_user) select y.org_id, c.year_id, c.grade, c.student_id, 'uncase', c.kind || coalesce('/' || c.art, ''), btrim(p_reason), auth.uid() from public.gb_years y where y.id = c.year_id; end $$;

-- ===== نتائج الصفين السابقين =====
create or replace function public.rs_prior_get(p_year uuid, p_grade text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare o uuid := (select org_id from public.gb_years where id = p_year); begin
  perform public.rs_view(o);
  return jsonb_build_object('subjects', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'track', track) order by track, ord, name), '[]') from public.gb_subjects where year_id = p_year and grade = p_grade and counted),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('id', st.id, 'no', st.student_no, 'name', st.full_name, 'section', e.section, 'track', e.track,
       'm', (select coalesce(jsonb_object_agg(p.subject_id || ':' || p.lvl, p.mark), '{}') from public.rs_prior p join public.gb_subjects s on s.id = p.subject_id where p.student_id = st.id and s.year_id = p_year and s.grade = p_grade)) order by e.section, st.full_name, st.student_no), '[]')
      from public.gb_enroll e join public.students st on st.id = e.student_id where e.year_id = p_year and e.grade = p_grade and e.active)); end $$;

create or replace function public.rs_prior_save(p_year uuid, p_grade text, p_rows jsonb, p_source text) returns int language plpgsql security definer set search_path = public as $$
declare r public.rs_rules := public.rs_open(p_year, p_grade, 1); o uuid := (select org_id from public.gb_years where id = p_year); x record; nm text; cur numeric; n int := 0; begin
  if r.stage not in ('g9','g12') then raise exception 'نتائج الصفين السابقين للتاسع والثالث الثانوي فقط. الحل: راجع مرحلة الصف في «الجاهزية»'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 20000 then raise exception 'بيانات غير صالحة. الحل: أعد فتح الصفحة'; end if;
  if coalesce(p_source,'manual') not in ('manual','excel') then raise exception 'مصدر غير صالح. الحل: أعد فتح الصفحة'; end if;
  for x in select (z->>'s')::uuid s, (z->>'b')::uuid b, (z->>'l')::int l, nullif(z->>'v','')::numeric v, nullif(z->>'was','')::numeric was from jsonb_array_elements(p_rows) z loop
    select st.full_name into nm from public.gb_enroll e join public.students st on st.id = e.student_id join public.gb_subjects s on s.id = x.b and s.year_id = p_year and s.grade = p_grade and (s.track = '' or s.track = e.track) where e.year_id = p_year and e.grade = p_grade and e.student_id = x.s and e.active;
    if nm is null or x.l is null or x.l not in (1,2) then raise exception 'أحد الطلاب أو المواد ليس من هذا الصف. الحل: أعد فتح الصفحة'; end if;
    if x.v is not null and not (x.v between 0 and 100 and x.v = trunc(x.v)) then raise exception 'درجة «%» (%) غير صالحة. الحل: اكتب عدداً صحيحاً من 0 إلى 100', nm, x.v; end if;
    cur := null; select mark into cur from public.rs_prior where subject_id = x.b and student_id = x.s and lvl = x.l for update;
    if cur is not distinct from x.v then continue; end if;
    if cur is distinct from x.was then raise exception 'غيّر مستخدم آخر درجة «%» أثناء عملك. الحل: أعد فتح الصفحة ثم راجعها', nm; end if;
    if x.v is null then delete from public.rs_prior where subject_id = x.b and student_id = x.s and lvl = x.l;
    else insert into public.rs_prior(subject_id, student_id, lvl, mark, source, by_user) values (x.b, x.s, x.l, x.v, coalesce(p_source,'manual'), auth.uid())
      on conflict (subject_id, student_id, lvl) do update set mark = excluded.mark, source = excluded.source, by_user = excluded.by_user, at = now(); end if;
    insert into public.rs_log(org_id, year_id, grade, student_id, event, old, new, reason, by_user) select o, p_year, p_grade, x.s, 'prior', cur::text, x.v::text, name || ' / ' || x.l, auth.uid() from public.gb_subjects where id = x.b;
    n := n + 1;
  end loop; return n; end $$;

-- يملأ الفارغ من نتائج معتمدة في المنصة لأعوام سابقة (الدور الثاني يغلب الأول)
-- «الفلسفة والمنطق وعلم النفس» لا مقابل لها في الأول والثاني الثانوي: تأخذ معدل الطالب العام في كل صف (قرار إدارة المدرسة)
create or replace function public.rs_prior_fill(p_year uuid, p_grade text) returns int language plpgsql security definer set search_path = public as $$
declare r public.rs_rules := public.rs_open(p_year, p_grade, 1); o uuid := (select org_id from public.gb_years where id = p_year); b int; n int; begin
  b := case r.stage when 'g9' then 6 when 'g12' then 9 end;
  if b is null then raise exception 'نتائج الصفين السابقين للتاسع والثالث الثانوي فقط. الحل: راجع مرحلة الصف في «الجاهزية»'; end if;
  with src as (select distinct on (w.student_id, s.id, l.lvl) w.student_id, s.id sid, s.name, l.lvl, case when os.id is null then w.av else (w.d->os.id::text->>'m')::numeric end m
      from public.gb_enroll e join public.gb_subjects s on s.year_id = p_year and s.grade = p_grade and s.counted and (s.track = '' or s.track = e.track)
      cross join (values (1),(2)) l(lvl) join public.rs_rows w on w.student_id = e.student_id and w.res = 'pass'
      join public.rs_runs u on u.id = w.run_id and u.org_id = o and u.year_id <> p_year and u.status in ('approved','published') and public.rs_no(u.grade) = b + l.lvl
      left join public.gb_subjects os on os.year_id = u.year_id and os.grade = u.grade and w.d ? os.id::text and public.rs_norm(os.name) = public.rs_norm(s.name)
      where e.year_id = p_year and e.grade = p_grade and e.active and case when os.id is null then r.stage = 'g12' and public.rs_norm(s.name) like '%فلسف%' and w.av is not null else (w.d->os.id::text->>'m') is not null end order by w.student_id, s.id, l.lvl, u.round desc, u.calc_at desc),
    ins as (insert into public.rs_prior(subject_id, student_id, lvl, mark, source, by_user) select sid, student_id, lvl, m, 'auto', auth.uid() from src where m between 0 and 100 on conflict do nothing returning 1)
    select count(*) into n from ins;
  insert into public.rs_log(org_id, year_id, grade, event, new, by_user) values (o, p_year, p_grade, 'prior_fill', n::text, auth.uid());
  return n; end $$;

-- ===== الحساب =====
create or replace function public.rs_compute(p_year uuid, p_grade text, p_round int)
returns table(student_id uuid, section text, track text, res text, total numeric, mx numeric, av numeric, label text, fails int, d jsonb)
language sql stable security definer set search_path = public as $$
with rl as materialized (select * from public.rs_rules where year_id = p_year and grade = p_grade),
tm as materialized (select id, no, no = min(no) over () first, no = max(no) over () last from public.gb_terms where year_id = p_year),
en as materialized (select e.student_id, e.section, e.track from public.gb_enroll e where e.year_id = p_year and e.grade = p_grade and e.active
  and (p_round = 1 or exists (select 1 from public.rs_runs u join public.rs_rows w on w.run_id = u.id where u.year_id = p_year and u.grade = p_grade and u.round = 1 and w.student_id = e.student_id and w.res = 'resit'))),
sb as materialized (select s.id, s.track, s.name, s.pass_min from public.gb_subjects s where s.year_id = p_year and s.grade = p_grade and s.counted),
cp as materialized (select c.id, c.subject_id, c.max, c.final, tm.no, tm.last, c.term_id from public.gb_comps c join tm on tm.id = c.term_id join sb on sb.id = c.subject_id where tm.first or (select stage from rl) <> 'g12'),
cs as materialized (select k.* from public.rs_cases k where k.year_id = p_year and k.grade = p_grade and k.void_at is null),
-- درجة كل بند: الغائب صفر، والمحروم من اختبار الفصل صفر في بند الاختبار (م93/أ)
m1 as (select en.student_id, cp.subject_id, cp.no, cp.max, cp.last, cp.final, m.mark, m.flag, (m.comp_id is null) miss,
    (cp.final and exists (select 1 from cs where cs.kind = 'subject' and cs.student_id = en.student_id and cs.subject_id = cp.subject_id and cs.term_id = cp.term_id)) bar
  from en join sb on (sb.track = '' or sb.track = en.track) join cp on cp.subject_id = sb.id left join public.gb_marks m on m.comp_id = cp.id and m.student_id = en.student_id),
m2 as (select student_id, subject_id, no, sum(case when bar then 0 else coalesce(mark, 0) end) v, sum(max) mx, count(*) filter (where miss and not bar) ms,
    count(*) filter (where flag = 'excused' and not bar and not (final and last)) ex, bool_or(mark is not null) anym,
    bool_or(final and last) hf, bool_and(flag is not null) filter (where final and last) nof, bool_or(bar and last) barl, bool_or(bar) barx
  from m1 group by 1,2,3),
m3 as (select student_id, subject_id, sum(v) v, sum(mx) mx, sum(ms) ms, sum(ex) ex, bool_or(anym) anym, coalesce(bool_or(nof), false) nof, coalesce(bool_or(barl), false) barl, coalesce(bool_or(barx), false) barx, jsonb_agg(trim_scale(v) order by no) t from m2 group by 1,2),
x0 as (select en.student_id, sb.id sid, sb.name, sb.pass_min pm, coalesce(m3.v, 0) v, m3.mx, coalesce(m3.ms, 1) ms, coalesce(m3.ex, 0) ex, coalesce(m3.anym, false) anym,
    coalesce(m3.nof, false) nof, coalesce(m3.barl, false) barl, coalesce(m3.barx, false) barx, m3.t,
    exists (select 1 from cs where cs.kind = 'exempt' and cs.student_id = en.student_id and cs.subject_id = sb.id) exm, p1.mark p1, p2.mark p2, rz.mark rm, rz.flag rf, rl.stage, rl.need_final nf
  from en cross join rl join sb on (sb.track = '' or sb.track = en.track) left join m3 on m3.student_id = en.student_id and m3.subject_id = sb.id
  left join public.rs_prior p1 on p1.subject_id = sb.id and p1.student_id = en.student_id and p1.lvl = 1 left join public.rs_prior p2 on p2.subject_id = sb.id and p2.student_id = en.student_id and p2.lvl = 2
  left join public.rs_resit rz on p_round = 2 and rz.subject_id = sb.id and rz.student_id = en.student_id),
-- مجموع المادة يُجبر كسره 0.5 فما فوق (م77)، والتراكمي 20% + 20% + 10% (م20)
x1 as (select x0.*, round(v) mk, round(p1 * 0.2) c1, round(p2 * 0.2) c2, round(v / nullif(mx, 0) * 10) c3 from x0),
x2 as (select x1.*, case when exm then 'exempt'
    when stage = 'g12' then case when ms > 0 or ex > 0 or p1 is null or p2 is null then 'pending' when c1 + c2 + c3 >= 25 then 'ok' else 'short' end
    when stage = 'self' then case when anym then 'ok' else 'none' end
    when ms > 0 or ex > 0 then 'pending' when barl then 'barred' when nf and nof then 'nofinal' when mk >= pm then 'ok' else 'fail' end s1 from x1),
-- الدور الثاني: الناجح تُحسب له النهاية الصغرى فقط، والغائب أو الراسب يعيد السنة (م86)
x3 as (select x2.*, case when p_round = 2 and s1 in ('fail','barred','nofinal') then case when rm is null and rf is null then 'pending' when rf is null and rm >= pm then 'rok' else 'rfail' end else s1 end s2 from x2),
x4 as (select x3.*, case when s2 = 'rok' then pm else mk end m, case when s2 in ('ok','rok') and stage = 'g9' and p1 is not null and p2 is not null then round((p1 + p2 + case when s2 = 'rok' then pm else mk end) / 3) end ach from x3),
a1 as (select student_id, count(*) filter (where s2 <> 'exempt') n, count(*) filter (where s2 = 'pending') pend, count(*) filter (where s2 in ('fail','barred','nofinal','short','rfail')) f,
    count(*) filter (where s2 in ('ok','rok') and stage = 'g9' and ach is null) noach,
    sum(case when s2 in ('exempt','none') then null when stage = 'g9' then ach when stage = 'g12' then c1 + c2 + c3 else m end) tot,
    sum(case when s2 in ('exempt','none') then null when stage = 'g12' then 50 when stage = 'g9' then 100 else mx end) mxs,
    sum(m) filter (where stage = 'sec1' and s2 in ('ok','rok') and public.rs_norm(name) ~ '(رياضيات|فيزياء|كيمياء|احياء)') sv, sum(mx) filter (where stage = 'sec1' and s2 in ('ok','rok') and public.rs_norm(name) ~ '(رياضيات|فيزياء|كيمياء|احياء)') sx,
    jsonb_object_agg(sid, jsonb_strip_nulls(jsonb_build_object('t', t, 'v', case when s2 <> 'exempt' then trim_scale(v) end, 'm', case when s2 not in ('exempt','none','pending') then trim_scale(m) end, 'x', trim_scale(mx), 's', s2, 'p', case when stage in ('g9','g12') then jsonb_build_array(p1, p2) end,
      'a', ach, 'c', case when stage = 'g12' and s2 <> 'exempt' then jsonb_build_array(c1, c2, c3, c1 + c2 + c3) end, 'q', case when stage in ('sec1','sec2') and s2 in ('ok','rok') then round(m * 0.2) end, 'r', coalesce(trim_scale(rm)::text, rf), 'b', case when barx then 1 end))) d
  from x4 group by 1),
k1 as (select student_id, bool_or(kind in ('all','year1','year3')) bar, bool_or(kind = 'quit') quit, bool_or(kind = 'attend') att, max(kind) filter (where kind like 'board%') bd,
    jsonb_agg(jsonb_strip_nulls(jsonb_build_object('k', kind, 'a', art)) order by at, id) cj from cs group by 1),
r1 as (select en.*, rl.stage, rl.resit_max, rl.l_exc, rl.l_vgood, rl.l_good, a1.tot, a1.mxs, a1.f, a1.sv, a1.sx, a1.d dd, k1.cj,
    case when k1.bar then 'barred' when k1.quit then 'quit'
      when rl.stage = 'self' then case k1.bd when 'board_stay' then 'stay' when 'board_help' then 'help' else 'pass' end
      when coalesce(a1.n, 0) = 0 or a1.pend > 0 then 'pending'
      when rl.stage = 'g12' then case when k1.att or a1.f > 0 then 'short' else 'ready' end
      when a1.f = 0 then case when a1.noach > 0 then 'pending' else 'pass' end
      when rl.stage = 'g3' then case k1.bd when 'board_up' then 'pass' when 'board_stay' then 'stay' when 'board_help' then 'help' else 'board' end
      when p_round = 1 and a1.f <= rl.resit_max then 'resit' else 'fail' end r
  from en cross join rl left join a1 on a1.student_id = en.student_id left join k1 on k1.student_id = en.student_id),
r2 as (select r1.*, case when r in ('barred','quit','pending') or (stage = 'g9' and r <> 'pass') then null else tot end tt from r1),
r3 as (select r2.*, round(tt * 100 / nullif(mxs, 0)) v100 from r2)
select student_id, section, track, r, trim_scale(tt), case when tt is not null then trim_scale(mxs) end, v100,
  case when r = 'pass' and v100 is not null then case when v100 >= l_exc then 'exc' when v100 >= l_vgood then 'vgood' when v100 >= l_good then 'good' when v100 >= 50 then 'ok' else 'weak' end end, coalesce(f, 0)::int,
  coalesce(dd, '{}') || jsonb_strip_nulls(jsonb_build_object('_c', cj, '_sci', case when r = 'pass' and sx > 0 then jsonb_build_object('v', trim_scale(sv), 'x', trim_scale(sx), 'ok', sv * 100 >= sx * 65) end))
from r3 $$;

create or replace function public.rs_sig(p_year uuid, p_grade text, p_round int) returns text language sql stable security definer set search_path = public as $$
  select md5(coalesce(string_agg(row(c.*)::text, '|' order by c.student_id), '')) from public.rs_compute(p_year, p_grade, p_round) c $$;

-- ما يمنع الحساب (stop) وما يستحق الانتباه (warn)
create or replace function public.rs_check(p_year uuid, p_grade text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r public.rs_rules; o jsonb := '[]'; a jsonb; n int; std boolean; tn int; begin
  select * into r from public.rs_rules where year_id = p_year and grade = p_grade;
  if r.year_id is null then return '[{"k":"norule","l":"stop"}]'; end if;
  std := r.stage in ('g3','basic','g9','sec1','sec2'); select count(*) into tn from public.gb_terms where year_id = p_year;
  select count(*) into n from public.gb_enroll where year_id = p_year and grade = p_grade and active; if n = 0 then o := o || '[{"k":"nostud","l":"stop"}]'; end if;
  if r.stage <> 'self' then
    if tn < 2 and (std or r.stage = 'g12') then o := o || '[{"k":"terms","l":"stop"}]'; end if;
    if not exists (select 1 from public.gb_subjects where year_id = p_year and grade = p_grade and counted) then o := o || '[{"k":"nosubj","l":"stop"}]'; end if;
    select jsonb_agg(name) into a from public.gb_subjects s where year_id = p_year and grade = p_grade and counted and not exists (select 1 from public.gb_comps c join public.gb_terms t on t.id = c.term_id where c.subject_id = s.id and (r.stage <> 'g12' or t.no = (select min(no) from public.gb_terms where year_id = p_year)));
    if a is not null then o := o || jsonb_build_object('k', 'nocomps', 'l', 'stop', 'v', a); end if;
    if r.stage <> 'g12' then
      select jsonb_agg(name) into a from public.gb_subjects s where year_id = p_year and grade = p_grade and counted and pass_min is null;
      if a is not null then o := o || jsonb_build_object('k', 'nopass', 'l', 'stop', 'v', a); end if;
    end if;
    if std then
      select jsonb_agg(name || ' (' || trim_scale(x) || ')') into a from (select s.name, (select sum(max) from public.gb_comps c where c.subject_id = s.id) x from public.gb_subjects s where year_id = p_year and grade = p_grade and counted) z where x <> 100;
      if a is not null then o := o || jsonb_build_object('k', 'max100', 'l', 'stop', 'v', a); end if;
      select jsonb_agg(name || ' (' || trim_scale(pass_min) || ')') into a from public.gb_subjects where year_id = p_year and grade = p_grade and counted and pass_min <> 50;
      if a is not null then o := o || jsonb_build_object('k', 'pass50', 'l', 'warn', 'v', a); end if;
    end if;
    if r.need_final then
      select jsonb_agg(name) into a from public.gb_subjects s where year_id = p_year and grade = p_grade and counted and exists (select 1 from public.gb_comps c where c.subject_id = s.id) and not exists (select 1 from public.gb_comps c join public.gb_terms t on t.id = c.term_id where c.subject_id = s.id and c.final and t.no = (select max(no) from public.gb_terms where year_id = p_year));
      if a is not null then o := o || jsonb_build_object('k', 'nofinal', 'l', 'stop', 'v', a); end if;
    end if;
    select count(*) into n from public.gb_enroll e where year_id = p_year and grade = p_grade and active and exists (select 1 from public.gb_subjects s where s.year_id = p_year and s.grade = p_grade and s.counted and s.track <> '')
      and not exists (select 1 from public.gb_subjects s where s.year_id = p_year and s.grade = p_grade and s.counted and s.track <> '' and s.track = e.track);
    if n > 0 then o := o || jsonb_build_object('k', 'notrack', 'l', 'stop', 'n', n); end if;
    with q as (select distinct s.name sn, c.name cn, e.section from public.gb_subjects s join public.gb_comps c on c.subject_id = s.id join public.gb_terms t on t.id = c.term_id join public.gb_enroll e on e.year_id = p_year and e.grade = p_grade and e.active and (s.track = '' or s.track = e.track)
        left join public.gb_sheets h on h.comp_id = c.id and h.section = e.section where s.year_id = p_year and s.grade = p_grade and s.counted and coalesce(h.status,'draft') <> 'approved' and (r.stage <> 'g12' or t.no = (select min(no) from public.gb_terms where year_id = p_year)))
      select count(*), (select jsonb_agg(x) from (select sn || ' / ' || cn || case when section <> '' then ' / ' || section else '' end x from q order by 1 limit 8) z) into n, a from q;
    if n > 0 then o := o || jsonb_build_object('k', 'sheets', 'l', 'stop', 'n', n, 'v', a); end if;
  end if;
  if r.stage in ('g9','g12') then
    select count(distinct e.student_id) into n from public.gb_enroll e join public.gb_subjects s on s.year_id = p_year and s.grade = p_grade and s.counted and (s.track = '' or s.track = e.track) cross join (values (1),(2)) l(v)
      where e.year_id = p_year and e.grade = p_grade and e.active and not exists (select 1 from public.rs_prior p where p.subject_id = s.id and p.student_id = e.student_id and p.lvl = l.v)
        and not exists (select 1 from public.rs_cases c where c.year_id = p_year and c.grade = p_grade and c.student_id = e.student_id and c.void_at is null and (c.kind = 'quit' or (c.kind = 'exempt' and c.subject_id = s.id)));
    if n > 0 then o := o || jsonb_build_object('k', 'prior', 'l', 'warn', 'n', n); end if;
    select count(*) into n from public.rs_prior p join public.gb_subjects s on s.id = p.subject_id where s.year_id = p_year and s.grade = p_grade and p.mark < 50;
    if n > 0 then o := o || jsonb_build_object('k', 'priorlow', 'l', 'warn', 'n', n); end if;
  end if;
  select jsonb_agg(st.full_name) into a from (select student_id from public.rs_cases where year_id = p_year and grade = p_grade and kind = 'subject' and void_at is null group by 1 having count(*) > 1) z join public.students st on st.id = z.student_id
    where not exists (select 1 from public.rs_cases c where c.year_id = p_year and c.grade = p_grade and c.student_id = z.student_id and c.void_at is null and c.kind in ('all','year1','year3'));
  if a is not null then o := o || jsonb_build_object('k', 'repeat', 'l', 'warn', 'v', a); end if;
  select count(*) into n from public.students st join public.gb_years y on y.id = p_year and y.org_id = st.org_id where st.status = 'active' and btrim(st.grade) = p_grade and not exists (select 1 from public.gb_enroll e where e.year_id = p_year and e.student_id = st.id and e.active);
  if n > 0 then o := o || jsonb_build_object('k', 'unenrolled', 'l', 'warn', 'n', n); end if;
  return o; end $$;

create or replace function public.rs_calc(p_year uuid, p_grade text, p_round int) returns uuid language plpgsql security definer set search_path = public as $$
declare r public.rs_rules; u public.rs_runs; f public.rs_runs; o uuid; n int; begin
  if p_round is null or p_round not in (1,2) then raise exception 'الدور غير صالح. الحل: حدّث الصفحة'; end if;
  r := public.rs_open(p_year, p_grade, p_round); select org_id into o from public.gb_years where id = p_year;
  if exists (select 1 from jsonb_array_elements(public.rs_check(p_year, p_grade)) z where z->>'l' = 'stop') then raise exception 'لم يكتمل ما يلزم لحساب النتيجة. الحل: أكمل البنود المعلّمة بالأحمر في «الجاهزية»'; end if;
  if p_round = 2 then
    select * into f from public.rs_runs where year_id = p_year and grade = p_grade and round = 1;
    if f.status is null or f.status not in ('approved','published') then raise exception 'لم تُقَر نتيجة الدور الأول بعد. الحل: اعتمدها بقرار المجلس المدرسي أولاً'; end if;
    if not exists (select 1 from public.rs_rows where run_id = f.id and res = 'resit') then raise exception 'لا طلاب لهم حق الدور الثاني في هذا الصف'; end if;
  end if;
  select * into u from public.rs_runs where year_id = p_year and grade = p_grade and round = p_round for update;
  create temp table _o on commit drop as select w.student_id, w.res, w.total from public.rs_rows w where w.run_id = u.id;
  if u.id is null then
    insert into public.rs_runs(org_id, year_id, grade, round, sig, rule, calc_by) values (o, p_year, p_grade, p_round, '', to_jsonb(r), auth.uid()) returning * into u;
  end if;
  delete from public.rs_rows where run_id = u.id;
  insert into public.rs_rows(run_id, student_id, section, track, res, total, mx, av, label, fails, d) select u.id, c.* from public.rs_compute(p_year, p_grade, p_round) c;
  get diagnostics n = row_count;
  update public.rs_runs set sig = public.rs_sig(p_year, p_grade, p_round), rule = to_jsonb(r), calc_by = auth.uid(), calc_at = now(), review_by = null, review_at = null where id = u.id;
  insert into public.rs_log(org_id, year_id, grade, round, event, new, by_user) values (o, p_year, p_grade, p_round, 'calc', n::text, auth.uid());
  -- بعد الإعادة: يُسجَّل كل طالب تغيّرت نتيجته
  if u.reopened > 0 then
    insert into public.rs_log(org_id, year_id, grade, round, student_id, event, old, new, reason, by_user)
      select o, p_year, p_grade, p_round, coalesce(a.student_id, b.student_id), 'change', a.res || coalesce(' ' || a.total, ''), b.res || coalesce(' ' || b.total, ''), u.note, auth.uid()
      from _o a full join (select student_id, res, total from public.rs_rows where run_id = u.id) b on b.student_id = a.student_id where (a.res, a.total) is distinct from (b.res, b.total);
  end if;
  drop table _o; return u.id; end $$;

create or replace function public.rs_can(p_org uuid, p_step text) returns boolean language sql stable security definer set search_path = public as $$
  select public.gb_role(p_org, case p_step when 'review' then array['exam_manager','academic_director','supervisor','grade_approver'] else array['academic_director','institution_head'] end) $$;

create or replace function public.rs_step(p_run uuid, p_action text, p jsonb) returns void language plpgsql security definer set search_path = public as $$
declare u public.rs_runs; nt text := btrim(coalesce(p->>'note','')); no_ text := btrim(coalesce(p->>'no','')); dt date := nullif(p->>'date','')::date; mb text[]; n int; td date := (now() at time zone 'Asia/Aden')::date; begin
  select * into u from public.rs_runs where id = p_run; if u.id is null then raise exception 'النتيجة غير موجودة. الحل: حدّث الصفحة'; end if;
  if p_action is null or p_action not in ('review','approve','publish','return') then raise exception 'إجراء غير معروف. الحل: حدّث الصفحة'; end if;
  if not (public.rs_can(u.org_id, case when p_action = 'review' or (p_action = 'return' and u.status = 'reviewed') then 'review' else 'approve' end)) then
    raise exception 'هذه الخطوة ليست من صلاحياتك. الحل: المراجعة للموجّه أو معتمد النتائج أو مدير الامتحانات، والإقرار والإعلان لمدير الجهة أو المدير الأكاديمي'; end if;
  perform public.gb_year_open(u.year_id);
  perform 1 from public.rs_rules where year_id = u.year_id and grade = u.grade for update; select * into u from public.rs_runs where id = p_run for update;
  if p_action in ('review','approve') then
    if u.status <> (case p_action when 'review' then 'calc' else 'reviewed' end) then raise exception 'تغيّرت حالة النتيجة. الحل: حدّث الصفحة'; end if;
    if u.sig is distinct from p->>'sig' then raise exception 'أُعيد حساب النتيجة بعد أن فتحتها. الحل: حدّث الصفحة وراجعها من جديد'; end if;
    if u.calc_by = auth.uid() then raise exception 'لا يراجع أحد نتيجة حسبها بنفسه ولا يقرّها. الحل: يتولاها زميل يملك الصلاحية'; end if;
    perform 1 from public.gb_sheets h join public.gb_comps c on c.id = h.comp_id join public.gb_subjects s on s.id = c.subject_id where s.year_id = u.year_id and s.grade = u.grade order by h.comp_id, h.section for share of h;
    if exists (select 1 from jsonb_array_elements(public.rs_check(u.year_id, u.grade)) z where z->>'l' = 'stop') or public.rs_sig(u.year_id, u.grade, u.round) <> u.sig then
      raise exception 'تغيّرت درجات أو بيانات بعد حساب النتيجة. الحل: يُعاد حسابها ثم تُراجع'; end if;
    select count(*) into n from public.rs_rows where run_id = u.id and res in ('pending','board');
    if n > 0 then raise exception 'بقي % طالباً لم تكتمل نتيجته. الحل: أكمل درجاته أو سجّل حالته ثم أعد الحساب', n; end if;
  end if;
  if p_action = 'review' then
    if exists (select 1 from public.rs_prior q join public.gb_subjects s on s.id = q.subject_id where s.year_id = u.year_id and s.grade = u.grade and q.by_user = auth.uid() and q.source <> 'auto')
      or (u.round = 2 and exists (select 1 from public.rs_resit q join public.gb_subjects s on s.id = q.subject_id where s.year_id = u.year_id and s.grade = u.grade and q.by_user = auth.uid())) then
      raise exception 'أدخلت درجات في هذه النتيجة، فلا تراجعها بنفسك. الحل: يراجعها زميل يملك الصلاحية'; end if;
    update public.rs_runs set status = 'reviewed', review_by = auth.uid(), review_at = now(), note = null where id = u.id;
  elsif p_action = 'approve' then
    mb := array(select btrim(x) from jsonb_array_elements_text(case when jsonb_typeof(p->'members') = 'array' then p->'members' else '[]' end) x where btrim(x) <> '');
    if length(no_) not between 1 and 40 then raise exception 'اكتب رقم قرار المجلس المدرسي (م97)'; end if;
    if dt is null or dt > td or dt < (u.calc_at at time zone 'Asia/Aden')::date then raise exception 'تاريخ القرار يجب أن يكون بين يوم حساب النتيجة واليوم. الحل: صحّح التاريخ'; end if;
    if cardinality(mb) not between 2 and 20 or exists (select 1 from unnest(mb) x where length(x) > 80) then raise exception 'اكتب أسماء رئيس المجلس المدرسي وأعضائه الموقّعين، من اثنين إلى عشرين، كل اسم في سطر'; end if;
    update public.rs_runs set status = 'approved', council_no = no_, council_date = dt, council = mb, approve_by = auth.uid(), approve_at = now() where id = u.id;
  elsif p_action = 'publish' then
    if u.status <> 'approved' then raise exception 'لا تُعلن نتيجة قبل إقرارها. الحل: حدّث الصفحة'; end if;
    update public.rs_runs set status = 'published', publish_by = auth.uid(), publish_at = now() where id = u.id;
  else
    if u.status = 'calc' then raise exception 'النتيجة في مرحلة الحساب أصلاً. الحل: حدّث الصفحة'; end if;
    if length(nt) not between 5 and 300 then raise exception 'اكتب سبب إعادة النتيجة بوضوح'; end if;
    if u.round = 1 and exists (select 1 from public.rs_runs where year_id = u.year_id and grade = u.grade and round = 2 and status <> 'calc') then raise exception 'نتيجة الدور الثاني رُوجعت أو اعتُمدت. الحل: أعدها أولاً ثم أعد الدور الأول'; end if;
    if u.round = 1 then delete from public.rs_rows where run_id in (select id from public.rs_runs where year_id = u.year_id and grade = u.grade and round = 2); delete from public.rs_runs where year_id = u.year_id and grade = u.grade and round = 2; end if;
    update public.rs_runs set status = 'calc', reopened = reopened + 1, note = nt, review_by = null, review_at = null, council_no = null, council_date = null, council = null, approve_by = null, approve_at = null, publish_by = null, publish_at = null where id = u.id;
  end if;
  insert into public.rs_log(org_id, year_id, grade, round, event, old, new, reason, by_user) values (u.org_id, u.year_id, u.grade, u.round, p_action, u.status, case when p_action = 'approve' then no_ || ' / ' || dt when p_action = 'return' and u.council_no is not null then 'قرار ' || u.council_no || ' / ' || u.council_date end, nullif(nt,''), auth.uid()); end $$;

-- ===== الدور الثاني (م86) =====
create or replace function public.rs_resit_get(p_year uuid, p_grade text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare u public.rs_runs; r public.rs_rules; o uuid := (select org_id from public.gb_years where id = p_year); begin
  perform public.rs_view(o); select * into r from public.rs_rules where year_id = p_year and grade = p_grade; select * into u from public.rs_runs where year_id = p_year and grade = p_grade and round = 1;
  if u.status is null or u.status not in ('approved','published') then return jsonb_build_object('ready', false); end if;
  return jsonb_build_object('ready', true, 'from', u.council_date + r.resit_days, 'open', (now() at time zone 'Asia/Aden')::date >= u.council_date + r.resit_days, 'rows',
    (select coalesce(jsonb_agg(jsonb_build_object('id', st.id, 'no', st.student_no, 'name', st.full_name, 'section', w.section, 'subs',
        (select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'pm', s.pass_min, 'mx', (w.d->s.id::text->>'x')::numeric, 'm', w.d->s.id::text->'m', 's', w.d->s.id::text->>'s', 'v', trim_scale(z.mark), 'f', z.flag) order by s.ord, s.name)
          from public.gb_subjects s left join public.rs_resit z on z.subject_id = s.id and z.student_id = w.student_id where s.year_id = p_year and s.grade = p_grade and w.d->s.id::text->>'s' in ('fail','barred','nofinal'))) order by w.section, st.full_name), '[]')
      from public.rs_rows w join public.students st on st.id = w.student_id where w.run_id = u.id and w.res = 'resit')); end $$;

create or replace function public.rs_resit_save(p_year uuid, p_grade text, p_rows jsonb) returns int language plpgsql security definer set search_path = public as $$
declare r public.rs_rules := public.rs_open(p_year, p_grade, 2); y public.gb_years; u public.rs_runs; x record; nm text; mx numeric; cur text; nw text; n int := 0; begin
  select * into y from public.gb_years where id = p_year; select * into u from public.rs_runs where year_id = p_year and grade = p_grade and round = 1;
  if u.status is null or u.status not in ('approved','published') then raise exception 'لم تُقَر نتيجة الدور الأول بعد. الحل: اعتمدها بقرار المجلس المدرسي أولاً'; end if;
  if (now() at time zone 'Asia/Aden')::date < u.council_date + r.resit_days then raise exception 'يبدأ الدور الثاني في % (م86). الحل: ارصد الدرجات بعد هذا التاريخ', to_char(u.council_date + r.resit_days, 'YYYY-MM-DD'); end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 5000 then raise exception 'بيانات غير صالحة. الحل: أعد فتح الصفحة'; end if;
  for x in select (z->>'s')::uuid s, (z->>'b')::uuid b, nullif(z->>'v','')::numeric v, nullif(z->>'f','') f, z->>'was' was from jsonb_array_elements(p_rows) z loop
    nm := null; select st.full_name, (w.d->x.b::text->>'x')::numeric into nm, mx from public.rs_rows w join public.students st on st.id = w.student_id where w.run_id = u.id and w.student_id = x.s and w.res = 'resit' and w.d->x.b::text->>'s' in ('fail','barred','nofinal');
    if nm is null then raise exception 'الطالب أو المادة ليس ضمن الدور الثاني. الحل: أعد فتح الصفحة'; end if;
    if x.v is not null and x.f is not null then raise exception 'اختر لـ «%» درجة أو حالة، لا كليهما. الحل: امسح أحدهما', nm; end if;
    if x.f is not null and x.f not in ('absent','barred') then raise exception 'حالة غير معروفة. الحل: اختر غائب أو محروم'; end if;
    if x.v is not null and not (x.v between 0 and mx) then raise exception 'درجة «%» هي %، والمسموح من 0 إلى %. الحل: صحّح الدرجة', nm, x.v, mx; end if;
    if x.v is not null and mod(x.v, y.step) <> 0 then raise exception 'درجة «%» (%) لا تقبل هذا الكسر. الحل: استخدم مضاعفات %', nm, trim_scale(x.v), trim_scale(y.step); end if;
    cur := null; select coalesce(trim_scale(mark)::text, flag) into cur from public.rs_resit where subject_id = x.b and student_id = x.s for update; nw := coalesce(trim_scale(x.v)::text, x.f);
    if cur is not distinct from nw then continue; end if;
    if cur is distinct from x.was then raise exception 'غيّر مستخدم آخر درجة «%» أثناء عملك. الحل: أعد فتح الصفحة ثم راجعها', nm; end if;
    if nw is null then delete from public.rs_resit where subject_id = x.b and student_id = x.s;
    else insert into public.rs_resit(subject_id, student_id, mark, flag, by_user) values (x.b, x.s, x.v, x.f, auth.uid()) on conflict (subject_id, student_id) do update set mark = excluded.mark, flag = excluded.flag, by_user = excluded.by_user, at = now(); end if;
    insert into public.rs_log(org_id, year_id, grade, round, student_id, event, old, new, reason, by_user) select y.org_id, p_year, p_grade, 2, x.s, 'resit', cur, nw, name, auth.uid() from public.gb_subjects where id = x.b;
    n := n + 1;
  end loop; return n; end $$;

-- ===== القراءة =====
create or replace function public.rs_home(p_year uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare y public.gb_years; begin
  select * into y from public.gb_years where id = p_year; perform public.rs_view(y.org_id);
  return (select coalesce(jsonb_agg(jsonb_build_object('grade', g.grade, 'n', g.n, 'no', public.rs_no(g.grade), 'stage', coalesce(r.stage, public.rs_stage(g.grade)), 'ruled', r.year_id is not null,
      'runs', (select coalesce(jsonb_agg(jsonb_build_object('round', u.round, 'status', u.status, 'at', u.calc_at) order by u.round), '[]') from public.rs_runs u where u.year_id = p_year and u.grade = g.grade)) order by public.rs_no(g.grade) nulls last, g.grade), '[]')
    from (select grade, count(*) n from public.gb_enroll where year_id = p_year and active group by 1) g left join public.rs_rules r on r.year_id = p_year and r.grade = g.grade); end $$;

create or replace function public.rs_grade(p_year uuid, p_grade text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare y public.gb_years; begin
  select * into y from public.gb_years where id = p_year; perform public.rs_view(y.org_id);
  return jsonb_build_object('mgr', public.gb_mgr(y.org_id) and y.status = 'open', 'docs', public.rs_docs(y.org_id), 'review', public.rs_can(y.org_id, 'review') and y.status = 'open', 'approve', public.rs_can(y.org_id, 'approve') and y.status = 'open', 'me', auth.uid(), 'step', y.step,
    'rule', (select to_jsonb(r) from public.rs_rules r where r.year_id = p_year and r.grade = p_grade), 'guess', public.rs_stage(p_grade), 'check', public.rs_check(p_year, p_grade),
    'terms', (select jsonb_agg(jsonb_build_object('id', id, 'name', name) order by no) from public.gb_terms where year_id = p_year),
    'subjects', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'track', s.track, 'counted', s.counted, 'pm', s.pass_min,
        'comps', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'term', c.term_id, 'name', c.name, 'max', c.max, 'final', c.final) order by t.no, c.ord), '[]') from public.gb_comps c join public.gb_terms t on t.id = c.term_id where c.subject_id = s.id)) order by s.track, s.ord, s.name), '[]') from public.gb_subjects s where s.year_id = p_year and s.grade = p_grade),
    'students', (select coalesce(jsonb_agg(jsonb_build_object('id', st.id, 'no', st.student_no, 'name', st.full_name, 'section', e.section, 'track', e.track) order by e.section, st.full_name, st.student_no), '[]') from public.gb_enroll e join public.students st on st.id = e.student_id where e.year_id = p_year and e.grade = p_grade and e.active),
    'cases', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'student', st.full_name, 'no', st.student_no, 'kind', c.kind, 'art', c.art, 'subject', s.name, 'term', t.name, 'note', c.note, 'at', c.at, 'by', p.full_name, 'void', c.void_reason) order by c.void_at is not null, c.at desc), '[]')
      from public.rs_cases c join public.students st on st.id = c.student_id left join public.gb_subjects s on s.id = c.subject_id left join public.gb_terms t on t.id = c.term_id left join public.profiles p on p.id = c.by_user where c.year_id = p_year and c.grade = p_grade),
    'runs', (select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'round', u.round, 'status', u.status, 'sig', u.sig, 'note', u.note, 'reopened', u.reopened, 'calc_id', u.calc_by, 'calc_by', a.full_name, 'calc_at', u.calc_at, 'review_by', b.full_name, 'review_at', u.review_at,
        'no', u.council_no, 'date', u.council_date, 'members', to_jsonb(u.council), 'approve_by', c.full_name, 'approve_at', u.approve_at, 'publish_by', d.full_name, 'publish_at', u.publish_at,
        'cnt', (select coalesce(jsonb_object_agg(res, n), '{}') from (select res, count(*) n from public.rs_rows where run_id = u.id group by 1) z)) order by u.round), '[]')
      from public.rs_runs u left join public.profiles a on a.id = u.calc_by left join public.profiles b on b.id = u.review_by left join public.profiles c on c.id = u.approve_by left join public.profiles d on d.id = u.publish_by where u.year_id = p_year and u.grade = p_grade)); end $$;

create or replace function public.rs_result(p_run uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare u public.rs_runs; begin
  select * into u from public.rs_runs where id = p_run; perform public.rs_view(u.org_id);
  return jsonb_build_object('sig', u.sig, 'stage', u.rule->>'stage', 'status', u.status, 'langs', coalesce((select to_jsonb(q.langs) from public.rs_rules q where q.year_id = u.year_id and q.grade = u.grade), '[]'),
    'stale', u.status = 'calc' and public.rs_sig(u.year_id, u.grade, u.round) <> u.sig,
    'subjects', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'track', s.track) order by s.track, s.ord, s.name), '[]') from public.gb_subjects s where s.year_id = u.year_id and s.grade = u.grade and s.counted),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('id', st.id, 'no', st.student_no, 'name', st.full_name, 'section', w.section, 'track', w.track, 'res', w.res, 'total', w.total, 'mx', w.mx, 'av', w.av, 'label', w.label, 'fails', w.fails, 'd', w.d) order by w.track, w.section, st.full_name, st.student_no), '[]') from public.rs_rows w join public.students st on st.id = w.student_id where w.run_id = u.id)); end $$;

-- كشف المدرسة وبيان درجات الطالب: محصلة كل فصل واختباره لكل مادة، مع النتيجة المعتمدة إن وُجدت
create or replace function public.rs_slips(p_year uuid, p_grade text, p_section text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare y public.gb_years; sec text := coalesce(p_section,''); r public.rs_rules; begin
  select * into y from public.gb_years where id = p_year; perform public.rs_view(y.org_id);
  select * into r from public.rs_rules where year_id = p_year and grade = p_grade;
  return (with tm as (select id, no, name from public.gb_terms where year_id = p_year),
    en as materialized (select e.student_id, e.track, st.student_no, st.full_name from public.gb_enroll e join public.students st on st.id = e.student_id where e.year_id = p_year and e.grade = p_grade and e.section = sec and e.active),
    sb as materialized (select s.* from public.gb_subjects s where s.year_id = p_year and s.grade = p_grade and s.counted and (s.track = '' or s.track in (select track from en))),
    cp as materialized (select c.* from public.gb_comps c join sb on sb.id = c.subject_id),
    cs as (select * from public.rs_cases where year_id = p_year and grade = p_grade and void_at is null),
    mk as materialized (select en.student_id, cp.subject_id, cp.term_id, sum(m.mark) filter (where not cp.final) w,
        case when bool_or(cs.id is not null) then 0 else sum(m.mark) filter (where cp.final) end f, bool_or(cs.id is not null) bar,
        count(*) filter (where m.comp_id is null and not (cp.final and cs.id is not null)) miss, count(*) filter (where m.flag = 'excused') ex, count(*) filter (where m.flag = 'absent' and cp.final) ab
      from en join sb on (sb.track = '' or sb.track = en.track) join cp on cp.subject_id = sb.id left join public.gb_marks m on m.comp_id = cp.id and m.student_id = en.student_id
      left join cs on cs.kind = 'subject' and cp.final and cs.student_id = en.student_id and cs.subject_id = cp.subject_id and cs.term_id = cp.term_id group by 1,2,3),
    rn as (select * from public.rs_runs where year_id = p_year and grade = p_grade and status in ('approved','published')),
    rw as materialized (select distinct on (w.student_id) w.* from public.rs_rows w join rn on rn.id = w.run_id order by w.student_id, rn.round desc)
    select jsonb_build_object('stage', r.stage, 'lang', sec = any(coalesce(r.langs,'{}')), 'lim', jsonb_build_array(coalesce(r.l_exc,90), coalesce(r.l_vgood,80), coalesce(r.l_good,65)), 'approved', exists (select 1 from rn where round = 1),
      'terms', (select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'no', no) order by no) from tm),
      'subjects', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'track', track, 'pm', pass_min,
          'x', (select coalesce(jsonb_object_agg(term_id, jsonb_build_array(w, f)), '{}') from (select term_id, sum(max) filter (where not final) w, sum(max) filter (where final) f from cp where cp.subject_id = sb.id group by 1) z),
          'draft', (select coalesce(jsonb_agg(distinct cp.term_id), '[]') from cp left join public.gb_sheets h on h.comp_id = cp.id and h.section = sec where cp.subject_id = sb.id and coalesce(h.status,'draft') <> 'approved')) order by track, ord, name), '[]') from sb where exists (select 1 from cp where cp.subject_id = sb.id)),
      'rows', (select coalesce(jsonb_agg(jsonb_build_object('sn', public.rs_serial(en.student_id), 'no', en.student_no, 'name', en.full_name, 'id', en.student_id, 'track', en.track,
          'ex', (select coalesce(jsonb_agg(subject_id), '[]') from cs where kind = 'exempt' and cs.student_id = en.student_id),
          'm', (select coalesce(jsonb_object_agg(subject_id || ':' || term_id, jsonb_build_object('w', trim_scale(w), 'f', trim_scale(f), 'bar', bar, 'ab', ab > 0, 'ok', miss = 0 and ex = 0)), '{}') from mk where mk.student_id = en.student_id),
          'r', (select jsonb_build_object('res', rw.res, 'total', rw.total, 'mx', rw.mx, 'av', rw.av, 'label', rw.label, 'd', rw.d) from rw where rw.student_id = en.student_id)) order by en.full_name, en.student_no), '[]') from en))); end $$;

create or replace function public.rs_history(p_year uuid, p_grade text) returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.rs_view((select org_id from public.gb_years where id = p_year));
  return (select coalesce(jsonb_agg(z order by z.id desc), '[]') from (select l.id, l.event, l.round, l.old, l.new, l.reason, l.at, st.full_name student, p.full_name by from public.rs_log l left join public.students st on st.id = l.student_id left join public.profiles p on p.id = l.by_user
    where l.year_id = p_year and l.grade = p_grade order by l.id desc limit 400) z); end $$;

-- ===== الشهادات: بيانات الطالب الشخصية، والترويسة، وبيانات الطباعة =====
create table if not exists public.rs_people (
  student_id uuid primary key references public.students(id),
  birth_date date check (birth_date between '1950-01-01' and '2100-01-01'),
  birth_place text not null default '' check (length(birth_place) <= 80),
  gender text not null default '' check (gender in ('','m','f')),
  nationality text not null default '' check (length(nationality) <= 40),
  religion text not null default '' check (length(religion) <= 40),
  reg_no text not null default '' check (length(reg_no) <= 40),
  name_en text not null default '' check (name_en ~ '^[A-Za-z .''-]{0,100}$'), place_en text not null default '' check (place_en ~ '^[A-Za-z .,''()-]{0,80}$'), nat_en text not null default '' check (nat_en ~ '^[A-Za-z .''-]{0,40}$'),
  by_user uuid, at timestamptz not null default now()
);
create table if not exists public.rs_cert_cfg (
  org_id uuid primary key references public.orgs(id),
  cfg jsonb not null, by_user uuid, at timestamptz not null default now()
);
alter table public.rs_people enable row level security; alter table public.rs_cert_cfg enable row level security;
revoke all on public.rs_people, public.rs_cert_cfg from public, anon, authenticated;

create or replace function public.rs_docs(p_org uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.gb_role(p_org, array['exam_manager','academic_director','institution_head']) $$;
create or replace function public.rs_docs_need(p_org uuid) returns void language plpgsql stable security definer set search_path = public as $$
begin if p_org is null or not public.rs_docs(p_org) then raise exception 'الشهادات وبيانات الطلاب لمدير الجهة أو المدير الأكاديمي أو مدير الامتحانات. الحل: اطلبها من أحدهم'; end if; end $$;

create or replace function public.rs_people_get(p_year uuid, p_grade text) returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.rs_docs_need((select org_id from public.gb_years where id = p_year));
  return (select coalesce(jsonb_agg(jsonb_build_object('id', st.id, 'no', st.student_no, 'name', st.full_name, 'section', e.section, 'bd', p.birth_date, 'bp', coalesce(p.birth_place,''), 'g', coalesce(p.gender,''), 'nt', coalesce(p.nationality,''), 'rl', coalesce(p.religion,''), 'rg', coalesce(p.reg_no,''), 'ne', coalesce(p.name_en,''), 'pe', coalesce(p.place_en,''), 'te', coalesce(p.nat_en,'')) order by e.section, st.full_name, st.student_no), '[]')
    from public.gb_enroll e join public.students st on st.id = e.student_id left join public.rs_people p on p.student_id = st.id where e.year_id = p_year and e.grade = p_grade and e.active); end $$;

create or replace function public.rs_people_save(p_year uuid, p_grade text, p_rows jsonb) returns int language plpgsql security definer set search_path = public as $$
declare o uuid := (select org_id from public.gb_years where id = p_year); x record; nm text; n int := 0; td date := (now() at time zone 'Asia/Aden')::date; begin
  perform public.rs_docs_need(o);
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 5000 then raise exception 'بيانات غير صالحة. الحل: أعد فتح الصفحة'; end if;
  for x in select (z->>'s')::uuid s, nullif(btrim(z->>'bd'),'')::date bd, btrim(coalesce(z->>'bp','')) bp, btrim(coalesce(z->>'g','')) g, btrim(coalesce(z->>'nt','')) nt, btrim(coalesce(z->>'rl','')) rl, btrim(coalesce(z->>'rg','')) rg, regexp_replace(btrim(coalesce(z->>'ne','')), '\s+', ' ', 'g') ne, btrim(coalesce(z->>'pe','')) pe, btrim(coalesce(z->>'te','')) te from jsonb_array_elements(p_rows) z loop
    select st.full_name into nm from public.gb_enroll e join public.students st on st.id = e.student_id and st.org_id = o where e.year_id = p_year and e.grade = p_grade and e.student_id = x.s;
    if nm is null then raise exception 'الطالب ليس مقيداً في هذا الصف. الحل: اختره من القائمة'; end if;
    if x.bd is not null and not (x.bd between '1950-01-01' and td - 365) then raise exception 'تاريخ ميلاد «%» غير صالح. الحل: اكتبه سنة ثم شهراً ثم يوماً', nm; end if;
    if x.g not in ('','m','f') then raise exception 'جنس «%» غير معروف. الحل: اختر ذكر أو أنثى', nm; end if;
    if length(x.bp) > 80 or greatest(length(x.nt), length(x.rl), length(x.rg)) > 40 then raise exception 'إحدى بيانات «%» أطول من المسموح. الحل: اختصرها', nm; end if;
    if x.ne !~ '^[A-Za-z .''-]{0,100}$' or x.pe !~ '^[A-Za-z .,''()-]{0,80}$' or x.te !~ '^[A-Za-z .''-]{0,40}$' then raise exception 'البيانات الإنجليزية لـ «%» فيها حروف غير إنجليزية أو أطول من المسموح. الحل: اكتبها بالحروف الإنجليزية كما في الجواز', nm; end if;
    insert into public.rs_people(student_id, birth_date, birth_place, gender, nationality, religion, reg_no, name_en, place_en, nat_en, by_user) values (x.s, x.bd, x.bp, x.g, x.nt, x.rl, x.rg, x.ne, x.pe, x.te, auth.uid())
      on conflict (student_id) do update set birth_date = excluded.birth_date, birth_place = excluded.birth_place, gender = excluded.gender, nationality = excluded.nationality, religion = excluded.religion, reg_no = excluded.reg_no, name_en = excluded.name_en, place_en = excluded.place_en, nat_en = excluded.nat_en, by_user = excluded.by_user, at = now()
      where (rs_people.birth_date, rs_people.birth_place, rs_people.gender, rs_people.nationality, rs_people.religion, rs_people.reg_no, rs_people.name_en, rs_people.place_en, rs_people.nat_en) is distinct from (excluded.birth_date, excluded.birth_place, excluded.gender, excluded.nationality, excluded.religion, excluded.reg_no, excluded.name_en, excluded.place_en, excluded.nat_en);
    if found then n := n + 1; insert into public.rs_log(org_id, year_id, grade, student_id, event, by_user) values (o, p_year, p_grade, x.s, 'people', auth.uid()); end if;
  end loop; return n; end $$;

create or replace function public.rs_cert_cfg_save(p_org uuid, p_cfg jsonb) returns void language plpgsql security definer set search_path = public as $$
declare k text; v jsonb; begin
  perform public.rs_docs_need(p_org);
  if jsonb_typeof(p_cfg) is distinct from 'object' or length(p_cfg::text) > 12000 then raise exception 'إعدادات الترويسة غير صالحة. الحل: أعد فتح الصفحة'; end if;
  for k, v in select * from jsonb_each(p_cfg) loop
    if k not in ('head','logoR','logoC','logoL','logoB','t1','t2','t3','box1','box2','note','wm','bg','c1','c2','photo') or jsonb_typeof(v) not in ('string','boolean') then raise exception 'إعدادات الترويسة غير صالحة. الحل: أعد فتح الصفحة'; end if;
    -- الشعارات من تخزين المنصة أو من ملفاتها فقط
    if k like 'logo%' and v #>> '{}' not in ('','-') and v #>> '{}' !~ '^(https://[a-z0-9]+[.]supabase[.]co/storage/v1/object/public/[A-Za-z0-9_./-]+|[.]/cert/[a-z]+[.]png)$' then raise exception 'رابط أحد الشعارات غير مقبول. الحل: ارفع الصورة من هذه الصفحة'; end if;
    if k in ('c1','c2') and v #>> '{}' !~ '^#[0-9a-fA-F]{6}$' then raise exception 'لون الكتابة غير صالح. الحل: اختره من مربع الألوان'; end if;
    if length(v #>> '{}') > 1200 then raise exception 'أحد نصوص الترويسة أطول من المسموح. الحل: اختصره'; end if;
  end loop;
  insert into public.rs_cert_cfg(org_id, cfg, by_user) values (p_org, p_cfg, auth.uid()) on conflict (org_id) do update set cfg = excluded.cfg, by_user = excluded.by_user, at = now(); end $$;

-- الرقم المدرسي (وهو التسلسلي): سنة نهاية عام الإصدار (رقمان) ثم تسلسل من أربعة أرقام أو أكثر؛ يُعطى مرة واحدة لكل طالب، ويبقى معه في كل الأعوام، ولا يتكرر في الجهة
create table if not exists public.rs_serials (
  year_id uuid not null references public.gb_years(id), student_id uuid not null references public.students(id),
  org_id uuid not null references public.orgs(id), yy text not null, n int not null check (n > 0),
  by_user uuid, at timestamptz not null default now(),
  primary key (student_id), unique (org_id, yy, n)
);
create index if not exists rs_serials_year on public.rs_serials(year_id);
alter table public.rs_serials enable row level security; revoke all on public.rs_serials from public, anon, authenticated;
create or replace function public.rs_serial(p_student uuid) returns text language sql stable security definer set search_path = public as $$
  select yy || lpad(n::text, greatest(4, length(n::text)), '0') from public.rs_serials where student_id = p_student $$;
create or replace function public.rs_serials_make(p_year uuid, p_grade text) returns int language plpgsql security definer set search_path = public as $$
declare y public.gb_years; pre text; st int; k int; begin
  select * into y from public.gb_years where id = p_year; perform public.rs_docs_need(y.org_id);
  perform 1 from public.orgs where id = y.org_id for no key update;
  pre := right(coalesce((select m[1] from regexp_matches(y.name, '([0-9]{4})', 'g') with ordinality q(m, o) order by o desc limit 1), to_char(now(), 'YYYY')), 2);
  st := coalesce(nullif((select names->>'serial' from public.rs_names where org_id = y.org_id), '')::int, 1);
  st := greatest(st - 1, coalesce((select max(n) from public.rs_serials where org_id = y.org_id and yy = pre), 0));
  insert into public.rs_serials(year_id, student_id, org_id, yy, n, by_user)
    select p_year, e.student_id, y.org_id, pre, st + row_number() over (order by e.section, s.full_name, s.student_no), auth.uid() from public.gb_enroll e join public.students s on s.id = e.student_id
      where e.year_id = p_year and e.grade = p_grade and e.active and not exists (select 1 from public.rs_serials z where z.student_id = e.student_id);
  get diagnostics k = row_count;
  if k > 0 then insert into public.rs_log(org_id, year_id, grade, event, new, by_user) values (y.org_id, p_year, p_grade, 'serial', k::text, auth.uid()); end if;
  return k; end $$;

-- أسماء الموقّعين والفرع: تُكتب مرة واحدة للجهة وتظهر في كل الكشوف والشهادات
create table if not exists public.rs_names (
  org_id uuid primary key references public.orgs(id),
  names jsonb not null, by_user uuid, at timestamptz not null default now()
);
alter table public.rs_names enable row level security; revoke all on public.rs_names from public, anon, authenticated;
create or replace function public.rs_names_get(p_org uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
begin perform public.rs_view(p_org); return coalesce((select names from public.rs_names where org_id = p_org), '{}'); end $$;
create or replace function public.rs_names_save(p_org uuid, p jsonb) returns void language plpgsql security definer set search_path = public as $$
declare k text; v jsonb; begin
  perform public.rs_docs_need(p_org);
  if jsonb_typeof(p) is distinct from 'object' then raise exception 'بيانات غير صالحة. الحل: أعد فتح الصفحة'; end if;
  for k, v in select * from jsonb_each(p) loop
    if k not in ('principal','writer','reviewer','control','council','branch','serial') or jsonb_typeof(v) <> 'string' then raise exception 'بيانات غير صالحة. الحل: أعد فتح الصفحة'; end if;
    if length(v #>> '{}') > (case when k = 'council' then 1600 else 80 end) then raise exception 'أحد الأسماء أطول من المسموح. الحل: اختصره'; end if;
    if k = 'serial' and v #>> '{}' !~ '^([1-9][0-9]{0,4})?$' then raise exception 'بداية التسلسل رقم من 1 إلى 99999. الحل: صحّحها'; end if;
  end loop;
  insert into public.rs_names(org_id, names, by_user) values (p_org, p, auth.uid()) on conflict (org_id) do update set names = excluded.names, by_user = excluded.by_user, at = now(); end $$;

create or replace function public.rs_cert(p_year uuid, p_grade text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare y public.gb_years; r public.rs_rules; u public.rs_runs; begin
  select * into y from public.gb_years where id = p_year; perform public.rs_docs_need(y.org_id);
  select * into r from public.rs_rules where year_id = p_year and grade = p_grade; select * into u from public.rs_runs where year_id = p_year and grade = p_grade and round = 1;
  if u.id is null then raise exception 'لم تُحسب نتيجة هذا الصف بعد. الحل: احسبها من «الجاهزية» أولاً'; end if;
  return (with rn as (select * from public.rs_runs q where q.year_id = p_year and q.grade = p_grade and (q.id = u.id or q.status in ('approved','published'))),
    rw as materialized (select distinct on (w.student_id) w.*, rn.round, w.section = any(r.langs) lang from public.rs_rows w join rn on rn.id = w.run_id order by w.student_id, rn.round desc),
    rk as materialized (select student_id, rank() over (partition by track, lang order by total desc) g, rank() over (partition by section, track order by total desc) s from rw where res = 'pass' and total is not null),
    sb as materialized (select s.* from public.gb_subjects s where s.year_id = p_year and s.grade = p_grade),
    -- المواد خارج المجموع (الحاسوب والفنية والبدنية): مجموع كل فصل كما رُصد في كشوف معتمدة
    xt as (select m.student_id, c.subject_id, t.no, sum(m.mark) v from public.gb_marks m join public.gb_comps c on c.id = m.comp_id join sb on sb.id = c.subject_id and not sb.counted join public.gb_terms t on t.id = c.term_id
      join public.gb_sheets h on h.comp_id = c.id and h.section = m.section and h.status = 'approved' group by 1,2,3)
    select jsonb_build_object('stage', r.stage, 'no', public.rs_no(p_grade), 'year', y.name, 'status', u.status, 'cfg', coalesce((select cfg from public.rs_cert_cfg where org_id = y.org_id), '{}'),
      'terms', (select jsonb_agg(name order by no) from public.gb_terms where year_id = p_year),
      'subjects', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'track', track, 'counted', counted) order by counted desc, ord, name), '[]') from sb),
      'rows', (select coalesce(jsonb_agg(jsonb_build_object('sn', public.rs_serial(st.id), 'ph', coalesce(st.face_src = 'upload' and st.photo_thumb is not null, false), 'id', st.id, 'no', st.student_no, 'name', st.full_name, 'section', rw.section, 'track', rw.track, 'lang', rw.lang, 'round', rw.round, 'res', rw.res, 'total', rw.total, 'mx', rw.mx, 'av', rw.av, 'label', rw.label, 'd', rw.d, 'rg', rk.g, 'rs', rk.s,
          'x', (select coalesce(jsonb_object_agg(subject_id, o), '{}') from (select subject_id, jsonb_object_agg(no, trim_scale(v)) o from xt where xt.student_id = rw.student_id group by 1) z),
          'p', (select jsonb_build_object('bd', p.birth_date, 'bp', p.birth_place, 'g', p.gender, 'nt', p.nationality, 'ne', p.name_en, 'pe', p.place_en, 'te', p.nat_en) from public.rs_people p where p.student_id = rw.student_id)) order by rw.track, rw.section, st.full_name, st.student_no), '[]')
        from rw join public.students st on st.id = rw.student_id left join rk on rk.student_id = rw.student_id))); end $$;

-- صور الشهادة: المرفوعة من الإدارة وحدها، لا صورة الدخول الملتقطة للتحقق من الهوية
create or replace function public.rs_photos(p_year uuid, p_students uuid[]) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare o uuid := (select org_id from public.gb_years where id = p_year); begin
  perform public.rs_docs_need(o); if coalesce(cardinality(p_students), 0) > 100 then raise exception 'عدد غير صالح. الحل: أعد فتح الصفحة'; end if;
  return (select coalesce(jsonb_object_agg(st.id, st.photo_thumb), '{}') from public.students st join public.gb_enroll e on e.student_id = st.id and e.year_id = p_year
    where st.id = any(p_students) and st.org_id = o and st.face_src = 'upload' and st.photo_thumb ~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$'); end $$;

create or replace function public.rs_cert_log(p_year uuid, p_grade text, p_n int) returns void language plpgsql security definer set search_path = public as $$
declare o uuid := (select org_id from public.gb_years where id = p_year); begin
  perform public.rs_docs_need(o); if p_n is null or p_n not between 1 and 5000 then raise exception 'عدد غير صالح. الحل: أعد فتح الصفحة'; end if;
  insert into public.rs_log(org_id, year_id, grade, event, new, by_user) values (o, p_year, p_grade, 'cert', p_n::text, auth.uid()); end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'rs\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname in ('rs_rule_save','rs_template','rs_langs','rs_finals','rs_case_add','rs_case_void','rs_prior_get','rs_prior_save','rs_prior_fill','rs_calc','rs_step','rs_resit_get','rs_resit_save','rs_home','rs_grade','rs_result','rs_slips','rs_people_get','rs_people_save','rs_cert_cfg_save','rs_serials_make','rs_names_get','rs_names_save','rs_cert','rs_photos','rs_cert_log','rs_history') then execute format('grant execute on function %s to authenticated', f.sig); end if;
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;
