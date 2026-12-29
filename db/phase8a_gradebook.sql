-- المرحلة 8أ: سجل الدرجات — الأعوام والفصول، ومواد كل صف وتوزيع درجاتها، وقيد الطلاب، والرصد والاعتماد، وسجل لا يُحذف
-- كل الجداول مغلقة أمام القراءة والكتابة المباشرة؛ الوصول عبر الدوال أدناه فقط، وكل دالة تتحقق من الدور والنطاق

create table if not exists public.gb_years (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),
  name text not null check (length(btrim(name)) between 4 and 40),
  status text not null default 'open' check (status in ('open','closed')),
  step numeric not null default 0.5 check (step in (0.01, 0.1, 0.25, 0.5, 1)),   -- أصغر كسر مسموح في الدرجة
  created_by uuid, created_at timestamptz not null default now(),
  unique (org_id, name)
);
create table if not exists public.gb_terms (
  id uuid primary key default gen_random_uuid(),
  year_id uuid not null references public.gb_years(id),
  no int not null check (no between 1 and 6),
  name text not null check (length(btrim(name)) between 1 and 60),
  status text not null default 'open' check (status in ('open','closed')),
  unique (year_id, no)
);
create table if not exists public.gb_subjects (
  id uuid primary key default gen_random_uuid(),
  year_id uuid not null references public.gb_years(id),
  org_id uuid not null references public.orgs(id),
  grade text not null check (btrim(grade) <> ''),
  track text not null default '',            -- المسار (علمي/أدبي)؛ فارغ = لكل طلاب الصف
  name text not null check (btrim(name) <> ''),
  pass_min numeric check (pass_min is null or pass_min >= 0),   -- النهاية الصغرى للعام؛ فارغة = لم تُحدَّد
  counted boolean not null default true,     -- تدخل في المجموع
  ord int not null default 0,
  created_at timestamptz not null default now(),
  unique (year_id, grade, track, name)
);
create table if not exists public.gb_comps (
  id uuid primary key default gen_random_uuid(),
  subject_id uuid not null references public.gb_subjects(id),
  term_id uuid not null references public.gb_terms(id),
  name text not null check (btrim(name) <> ''),
  max numeric not null check (max > 0 and max <= 1000),
  min numeric check (min is null or (min >= 0 and min <= max)),
  units uuid[] not null default '{}',        -- امتحانات المنصة المربوطة بالبند
  ord int not null default 0,
  created_at timestamptz not null default now(),
  unique (subject_id, term_id, name)
);
create index if not exists gb_comps_term on public.gb_comps(term_id);
create table if not exists public.gb_enroll (
  year_id uuid not null references public.gb_years(id),
  student_id uuid not null references public.students(id),
  grade text not null,
  section text not null default '',
  track text not null default '',
  active boolean not null default true,
  updated_at timestamptz not null default now(),
  primary key (year_id, student_id)
);
create index if not exists gb_enroll_class on public.gb_enroll(year_id, grade, section);
create index if not exists gb_enroll_student on public.gb_enroll(student_id);
create table if not exists public.gb_marks (
  comp_id uuid not null references public.gb_comps(id),
  student_id uuid not null references public.students(id),
  mark numeric check (mark is null or mark >= 0),
  flag text check (flag in ('absent','excused')),
  source text not null default 'manual' check (source in ('manual','excel','exam')),
  attempt_id uuid,
  section text not null default '',          -- الشعبة التي رُصدت فيها: قفل كشفها يبقى سارياً بعد نقل الطالب
  by_user uuid,
  at timestamptz not null default now(),
  primary key (comp_id, student_id),
  check ((mark is null) <> (flag is null))   -- درجة أو حالة، لا كلاهما
);
create index if not exists gb_marks_student on public.gb_marks(student_id);
create table if not exists public.gb_sheets (
  comp_id uuid not null references public.gb_comps(id),
  section text not null default '',
  status text not null default 'draft' check (status in ('draft','submitted','approved')),
  submitted_by uuid, submitted_at timestamptz,
  decided_by uuid, decided_at timestamptz, note text,
  reopened int not null default 0,
  primary key (comp_id, section)
);
create table if not exists public.gb_log (
  id bigint generated always as identity primary key,
  org_id uuid not null,
  comp_id uuid, student_id uuid, section text,
  event text not null,                       -- mark | submit | approve | return | reopen | setup
  old text, new text, reason text, source text,
  by_user uuid, at timestamptz not null default now()
);
create index if not exists gb_log_mark on public.gb_log(comp_id, student_id);
create index if not exists gb_log_org on public.gb_log(org_id, at desc);

do $$ declare t text; begin
  foreach t in array array['gb_years','gb_terms','gb_subjects','gb_comps','gb_enroll','gb_marks','gb_sheets','gb_log'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
  end loop;
  revoke all on sequence public.gb_log_id_seq from public, anon, authenticated;
end $$;

create or replace function public.gb_log_lock() returns trigger language plpgsql set search_path = public as $$
begin raise exception 'سجل الرصد غير قابل للتعديل أو الحذف. الحل: سجّل تعديلاً جديداً'; end $$;
drop trigger if exists gb_log_lock on public.gb_log;
create trigger gb_log_lock before update or delete on public.gb_log for each row execute function public.gb_log_lock();
drop trigger if exists gb_log_lock_t on public.gb_log;
create trigger gb_log_lock_t before truncate on public.gb_log for each statement execute function public.gb_log_lock();

-- ===== الصلاحيات =====
-- الحساب الموقوف أو غير المعتمد لا يصل إلى السجل ولو بقي له دور في الجهة
create or replace function public.gb_live() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and (p.role = 'admin' or p.approved)) $$;
create or replace function public.gb_role(p_org uuid, p_roles text[]) returns boolean language sql stable security definer set search_path = public as $$
  select p_org is not null and public.gb_live() and public.has_org_role(p_org, p_roles) $$;
create or replace function public.gb_lead(p_org uuid) returns boolean language sql stable security definer set search_path = public as $$
  select p_org is not null and public.gb_live() and public.lp_lead(p_org) $$;
create or replace function public.gb_teach(p_org uuid) returns boolean language sql stable security definer set search_path = public as $$
  select p_org is not null and public.gb_live() and exists (select 1 from public.lp_my_scopes(p_org)) $$;
create or replace function public.gb_mgr(p_org uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.gb_role(p_org, array['exam_manager','academic_director']) $$;
create or replace function public.gb_can_enter(p_org uuid, p_grade text, p_section text, p_subject text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.gb_mgr(p_org) or public.gb_live() and exists (select 1 from public.lp_my_scopes(p_org) m
    where (cardinality(m.grades) = 0 or p_grade = any(m.grades)) and (cardinality(m.sections) = 0 or p_section = any(m.sections))
      and (cardinality(m.subjects) = 0 or p_subject = any(m.subjects))) $$;
create or replace function public.gb_can_view(p_org uuid, p_grade text, p_section text, p_subject text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.gb_lead(p_org) or public.gb_can_enter(p_org, p_grade, p_section, p_subject) $$;

create or replace function public.gb_need_mgr(p_org uuid) returns void language plpgsql stable security definer set search_path = public as $$
begin if p_org is null or not public.gb_mgr(p_org) then
  raise exception 'إعداد سجل الدرجات لمدير الامتحانات أو المدير الأكاديمي في الجهة. الحل: اطلب من مدير المنصة إضافة الدور لك'; end if; end $$;

create or replace function public.gb_year_open(p_year uuid) returns public.gb_years language plpgsql stable security definer set search_path = public as $$
declare y public.gb_years; begin
  select * into y from public.gb_years where id = p_year;
  if y.id is null then raise exception 'العام الدراسي غير موجود. الحل: حدّث الصفحة واختره من جديد'; end if;
  if y.status = 'closed' then raise exception 'العام الدراسي مغلق ولا يقبل تعديلاً. الحل: يعيد فتحه المدير الأكاديمي من «الإعداد»'; end if;
  return y; end $$;

-- ===== العام والفصول =====
create or replace function public.gb_home(p_org uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare ent boolean := public.gb_mgr(p_org) or public.gb_teach(p_org);
begin
  if not (ent or public.gb_lead(p_org)) then
    raise exception 'لا تملك صلاحية سجل الدرجات في هذه الجهة. الحل: اطلب من مدير المنصة تحديد «نطاق التدريس» لك (الصف والشعبة والمادة)'; end if;
  return jsonb_build_object('mgr', public.gb_mgr(p_org), 'lead', public.gb_lead(p_org), 'enter', ent,
    'approve', public.gb_role(p_org, array['exam_manager','academic_director','supervisor','grade_approver']),
    'reopen', public.gb_mgr(p_org), 'close', public.gb_role(p_org, array['academic_director']),
    'years', (select coalesce(jsonb_agg(jsonb_build_object('id', y.id, 'name', y.name, 'status', y.status, 'step', y.step,
        'terms', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'no', t.no, 'name', t.name, 'status', t.status) order by t.no), '[]') from public.gb_terms t where t.year_id = y.id))
        order by y.name desc), '[]') from public.gb_years y where y.org_id = p_org));
end $$;

create or replace function public.gb_year_save(p_org uuid, p_name text, p_terms text[], p_step numeric) returns uuid
language plpgsql security definer set search_path = public as $$
declare i uuid; k int; nm text := regexp_replace(btrim(coalesce(p_name,'')), '\s+', ' ', 'g'); begin
  perform public.gb_need_mgr(p_org);
  if length(nm) < 4 then raise exception 'اكتب اسم العام الدراسي، مثل 2026-2027'; end if;
  if coalesce(cardinality(p_terms),0) not between 1 and 6 then raise exception 'أضف فصلاً واحداً على الأقل، وستة على الأكثر'; end if;
  if exists (select 1 from unnest(p_terms) x where btrim(coalesce(x,'')) = '') then raise exception 'اسم أحد الفصول فارغ. الحل: اكتبه أو احذف سطره'; end if;
  if coalesce(p_step,0.5) not in (0.01,0.1,0.25,0.5,1) then raise exception 'كسر الدرجة غير صالح. الحل: اختره من القائمة'; end if;
  if exists (select 1 from public.gb_years where org_id = p_org and name = nm) then raise exception 'هذا العام موجود في الجهة. الحل: اختره من القائمة'; end if;
  insert into public.gb_years(org_id, name, step, created_by) values (p_org, nm, coalesce(p_step,0.5), auth.uid()) returning id into i;
  for k in 1 .. cardinality(p_terms) loop insert into public.gb_terms(year_id, no, name) values (i, k, btrim(p_terms[k])); end loop;
  insert into public.gb_log(org_id, event, new, by_user) values (p_org, 'setup', 'عام جديد: ' || nm, auth.uid());
  return i; end $$;

create or replace function public.gb_status(p_year uuid, p_term uuid, p_closed boolean) returns void
language plpgsql security definer set search_path = public as $$
declare y public.gb_years; n int; begin
  select * into y from public.gb_years where id = p_year for update;
  if y.id is null or not public.gb_role(y.org_id, array['academic_director']) then raise exception 'إغلاق العام أو الفصل وفتحه للمدير الأكاديمي فقط. الحل: اطلبه منه'; end if;
  if p_closed then
    select count(*) into n from public.gb_sheets s join public.gb_comps c on c.id = s.comp_id join public.gb_terms t on t.id = c.term_id
      where t.year_id = p_year and (p_term is null or t.id = p_term) and s.status = 'submitted';
    if n > 0 then raise exception 'يوجد % كشف بانتظار الاعتماد. الحل: اعتمدها أو أعدها ثم أغلق', n; end if;
  end if;
  if p_term is null then update public.gb_years set status = case when p_closed then 'closed' else 'open' end where id = p_year;
  else
    perform public.gb_year_open(p_year);
    update public.gb_terms set status = case when p_closed then 'closed' else 'open' end where id = p_term and year_id = p_year;
    if not found then raise exception 'الفصل غير موجود في هذا العام. الحل: حدّث الصفحة'; end if;
  end if;
  insert into public.gb_log(org_id, event, new, by_user) values (y.org_id, 'setup',
    (case when p_closed then 'إغلاق ' else 'فتح ' end) || y.name || coalesce(' / ' || (select name from public.gb_terms where id = p_term), ''), auth.uid());
end $$;

-- ===== قيد الطلاب =====
-- الصف والشعبة يُحفظان لكل عام، فلا تتغير سجلات العام السابق عند ترفيع الطلاب
create or replace function public.gb_enroll_sync(p_year uuid, p_grade text) returns jsonb language plpgsql security definer set search_path = public as $$
declare y public.gb_years := public.gb_year_open(p_year); a int; m int; o int; bad text; begin
  perform public.gb_need_mgr(y.org_id);
  if btrim(coalesce(p_grade,'')) = '' then raise exception 'اختر الصف أولاً. الحل: اختره من القائمة'; end if;
  -- من ترك الصف أو تغيّرت حالته: يُوقَف قيده وتبقى درجاته
  update public.gb_enroll e set active = false, updated_at = now() from public.students s
    where e.year_id = p_year and e.grade = p_grade and s.id = e.student_id and e.active and (s.status <> 'active' or coalesce(btrim(s.grade),'') <> p_grade);
  get diagnostics o = row_count;
  select string_agg(distinct format('%s (%s)', st.full_name, c.name), '، ') into bad
    from public.gb_enroll e join public.students st on st.id = e.student_id and st.org_id = y.org_id and st.status = 'active' and btrim(st.grade) = p_grade
    join public.gb_marks m on m.student_id = st.id join public.gb_comps c on c.id = m.comp_id join public.gb_subjects b on b.id = c.subject_id and b.year_id = p_year and b.grade = p_grade
    join public.gb_sheets h on h.comp_id = c.id and h.section = coalesce(btrim(st.section),'') and h.status <> 'draft'
    where e.year_id = p_year and (e.section <> coalesce(btrim(st.section),'') or not e.active or e.grade <> p_grade) and m.section <> coalesce(btrim(st.section),'')
      and not exists (select 1 from public.gb_sheets o where o.comp_id = c.id and o.section = m.section and o.status = 'approved');
  if bad is not null then raise exception 'درجات غير معتمدة لطلاب نُقلوا إلى شعبة كشفها مقفل: %. الحل: اعتمد كشف الشعبة السابقة، أو أعد فتح كشف الشعبة الجديدة، ثم حدّث القيد', left(bad, 300); end if;
  update public.gb_enroll e set grade = p_grade, section = coalesce(btrim(s.section),''), active = true, updated_at = now(),
      track = case when e.grade = p_grade then e.track else '' end
    from public.students s where e.year_id = p_year and s.id = e.student_id and s.org_id = y.org_id and s.status = 'active' and btrim(s.grade) = p_grade
      and (e.grade, e.section, e.active) is distinct from (p_grade, coalesce(btrim(s.section),''), true);
  get diagnostics m = row_count;
  insert into public.gb_enroll(year_id, student_id, grade, section, track)
    select p_year, s.id, p_grade, coalesce(btrim(s.section),''),
      coalesce((select max(e.track) from public.gb_enroll e where e.year_id = p_year and e.grade = p_grade and e.section = coalesce(btrim(s.section),'') and e.active), '')
    from public.students s where s.org_id = y.org_id and s.status = 'active' and btrim(s.grade) = p_grade
    on conflict (year_id, student_id) do nothing;
  get diagnostics a = row_count;
  insert into public.gb_log(org_id, event, new, by_user) values (y.org_id, 'setup', format('قيد %s: جديد %s، محدَّث %s، موقوف %s', p_grade, a, m, o), auth.uid());
  return jsonb_build_object('added', a, 'moved', m, 'stopped', o); end $$;

create or replace function public.gb_track_set(p_year uuid, p_grade text, p_section text, p_track text) returns int language plpgsql security definer set search_path = public as $$
declare y public.gb_years := public.gb_year_open(p_year); n int; begin
  perform public.gb_need_mgr(y.org_id);
  if length(coalesce(p_track,'')) > 40 then raise exception 'الاسم أطول من المسموح. الحل: اختصره'; end if;
  if exists (select 1 from public.gb_sheets s join public.gb_comps c on c.id = s.comp_id join public.gb_subjects b on b.id = c.subject_id
    where b.year_id = p_year and b.grade = p_grade and s.section = coalesce(p_section,'') and s.status <> 'draft') then
    raise exception 'للشعبة كشوف مُرسلة أو معتمدة، فلا يتغير مسارها. الحل: أعد فتح تلك الكشوف أولاً'; end if;
  update public.gb_enroll set track = btrim(coalesce(p_track,'')), updated_at = now() where year_id = p_year and grade = p_grade and section = coalesce(p_section,'');
  get diagnostics n = row_count;
  insert into public.gb_log(org_id, section, event, new, by_user) values (y.org_id, coalesce(p_section,''), 'setup', format('مسار %s: %s', p_grade, coalesce(nullif(btrim(p_track),''),'—')), auth.uid());
  return n; end $$;

-- ===== المواد وتوزيع الدرجات =====
create or replace function public.gb_setup(p_year uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare y public.gb_years; begin
  select * into y from public.gb_years where id = p_year;
  perform public.gb_need_mgr(y.org_id);
  return jsonb_build_object(
    'students', (select coalesce(jsonb_agg(z order by z.grade), '[]') from (select btrim(grade) grade, count(*) n from public.students where org_id = y.org_id and status = 'active' and btrim(coalesce(grade,'')) <> '' group by 1) z),
    'nograde', (select count(*) from public.students where org_id = y.org_id and status = 'active' and btrim(coalesce(grade,'')) = ''),
    'classes', (select coalesce(jsonb_agg(z order by z.grade, z.section), '[]') from (select grade, section, max(track) track, count(*) n from public.gb_enroll where year_id = p_year and active group by 1,2) z),
    'subjects', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'grade', s.grade, 'track', s.track, 'name', s.name, 'pass_min', s.pass_min, 'counted', s.counted, 'ord', s.ord,
      'comps', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'term', c.term_id, 'name', c.name, 'max', c.max, 'min', c.min, 'ord', c.ord, 'units', cardinality(c.units),
          'used', exists (select 1 from public.gb_marks m where m.comp_id = c.id)) order by t.no, c.ord, c.created_at), '[]')
        from public.gb_comps c join public.gb_terms t on t.id = c.term_id where c.subject_id = s.id)) order by s.grade, s.ord, s.name), '[]')
      from public.gb_subjects s where s.year_id = p_year));
end $$;

create or replace function public.gb_subject_save(p_year uuid, p_id uuid, p jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare y public.gb_years := public.gb_year_open(p_year); s public.gb_subjects; i uuid; mx numeric; pm numeric := nullif(p->>'pass_min','')::numeric; nm text := regexp_replace(btrim(coalesce(p->>'name','')), '\s+', ' ', 'g'); begin
  perform public.gb_need_mgr(y.org_id);
  if nm = '' or btrim(coalesce(p->>'grade','')) = '' then raise exception 'اكتب اسم المادة والصف'; end if;
  if length(nm) > 80 or length(p->>'grade') > 80 or length(coalesce(p->>'track','')) > 40 then raise exception 'الاسم أطول من المسموح. الحل: اختصره'; end if;
  if pm is not null and not (pm >= 0 and pm <= 100000) then raise exception 'النهاية الصغرى غير صالحة. الحل: اكتب رقماً موجباً'; end if;
  if exists (select 1 from public.gb_subjects where year_id = p_year and grade = btrim(p->>'grade') and track = btrim(coalesce(p->>'track','')) and name = nm and id is distinct from p_id) then
    raise exception 'المادة «%» موجودة في هذا الصف. الحل: افتحها من القائمة', nm; end if;
  if p_id is null then
    insert into public.gb_subjects(year_id, org_id, grade, track, name, pass_min, counted, ord)
      values (p_year, y.org_id, btrim(p->>'grade'), btrim(coalesce(p->>'track','')), nm, pm, coalesce((p->>'counted')::boolean, true),
        coalesce((p->>'ord')::int, (select coalesce(max(ord),0)+1 from public.gb_subjects where year_id = p_year and grade = btrim(p->>'grade')))) returning id into i;
    return i;
  end if;
  select * into s from public.gb_subjects where id = p_id and year_id = p_year for update;
  if s.id is null then raise exception 'المادة غير موجودة. الحل: حدّث الصفحة'; end if;
  select sum(max) into mx from public.gb_comps where subject_id = p_id;
  if pm is not null and (pm < 0 or pm > coalesce(mx, pm)) then raise exception 'النهاية الصغرى (%) أكبر من مجموع درجات المادة (%). الحل: صحّح أحدهما', pm, mx; end if;
  if exists (select 1 from public.gb_comps c join public.gb_marks m on m.comp_id = c.id where c.subject_id = p_id)
     and (s.name, s.track) is distinct from (nm, btrim(coalesce(p->>'track',''))) then raise exception 'للمادة درجات مرصودة، فلا يتغير اسمها ولا مسارها. الحل: أضف مادة جديدة بالاسم الصحيح'; end if;
  if pm is distinct from s.pass_min and exists (select 1 from public.gb_comps c join public.gb_sheets h on h.comp_id = c.id where c.subject_id = p_id and h.status = 'approved') then
    raise exception 'للمادة كشوف معتمدة، فلا تتغير نهايتها الصغرى. الحل: أعد فتح الكشوف أولاً'; end if;
  update public.gb_subjects set name = nm, track = btrim(coalesce(p->>'track','')), pass_min = pm, counted = coalesce((p->>'counted')::boolean, counted), ord = coalesce((p->>'ord')::int, ord) where id = p_id;
  insert into public.gb_log(org_id, event, old, new, by_user) values (y.org_id, 'setup', format('%s: صغرى %s، في المجموع %s', s.name, coalesce(s.pass_min::text,'—'), s.counted), format('%s: صغرى %s، في المجموع %s', nm, coalesce(pm::text,'—'), coalesce((p->>'counted')::boolean, s.counted)), auth.uid());
  return p_id; end $$;

create or replace function public.gb_subject_del(p_id uuid) returns void language plpgsql security definer set search_path = public as $$
declare s public.gb_subjects; begin
  select * into s from public.gb_subjects where id = p_id for update;
  if s.id is null then return; end if;
  perform public.gb_need_mgr(s.org_id); perform public.gb_year_open(s.year_id);
  if exists (select 1 from public.gb_comps c join public.gb_log l on l.comp_id = c.id where c.subject_id = p_id) then
    raise exception 'رُصدت في هذه المادة درجات، فلا تُحذف. الحل: ألغِ «تدخل في المجموع» إن لم تعد مطلوبة'; end if;
  delete from public.gb_sheets where comp_id in (select id from public.gb_comps where subject_id = p_id);
  delete from public.gb_comps where subject_id = p_id; delete from public.gb_subjects where id = p_id;
  insert into public.gb_log(org_id, event, old, by_user) values (s.org_id, 'setup', 'حذف مادة: ' || s.grade || ' / ' || s.name, auth.uid());
end $$;

-- يحفظ توزيع مادة كاملاً: القائمة المرسلة هي التوزيع الجديد
create or replace function public.gb_comps_save(p_subject uuid, p_items jsonb) returns void language plpgsql security definer set search_path = public as $$
declare s public.gb_subjects; it jsonb; c public.gb_comps; keep uuid[] := '{}'; i uuid; k int := 0; mx numeric; mn numeric; nm text; tid uuid; hi numeric; tot numeric; st text; begin
  select * into s from public.gb_subjects where id = p_subject for update;
  perform public.gb_need_mgr(s.org_id); perform public.gb_year_open(s.year_id);
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) > 40 then raise exception 'توزيع غير صالح. الحل: أعد فتح المادة'; end if;
  -- أسماء مؤقتة حتى يمكن تبديل أسماء البنود دون تعارض
  for it in select value from jsonb_array_elements(p_items) loop
    k := k + 1; nm := regexp_replace(btrim(coalesce(it->>'name','')), '\s+', ' ', 'g'); mx := nullif(it->>'max','')::numeric; mn := nullif(it->>'min','')::numeric; tid := (it->>'term')::uuid;
    if nm = '' then raise exception 'اسم أحد البنود فارغ. الحل: اكتبه أو احذف البند'; end if;
    if length(nm) > 80 or position(chr(1) in nm) > 0 then raise exception 'الاسم أطول من المسموح. الحل: اختصره'; end if;
    if mx is null or mx <= 0 or mx > 1000 then raise exception 'الدرجة العظمى للبند «%» غير صالحة. الحل: اكتب رقماً أكبر من صفر', nm; end if;
    if mn is not null and (mn < 0 or mn > mx) then raise exception 'النهاية الصغرى للبند «%» يجب أن تكون بين 0 و%. الحل: صحّحها', nm, mx; end if;
    select status into st from public.gb_terms where id = tid and year_id = s.year_id;
    if st is null then raise exception 'الفصل غير موجود في هذا العام. الحل: حدّث الصفحة'; end if;
    if (select count(*) from jsonb_array_elements(p_items) z where (z->>'term')::uuid = tid and regexp_replace(btrim(z->>'name'), '\s+', ' ', 'g') = nm) > 1 then raise exception 'البند «%» مكرر في الفصل نفسه. الحل: غيّر اسم أحدهما', nm; end if;
    if nullif(it->>'id','') is null then
      if st = 'closed' then raise exception 'الفصل مغلق ولا يقبل بنوداً جديدة. الحل: يعيد فتحه المدير الأكاديمي'; end if;
      delete from public.gb_comps x where x.subject_id = p_subject and x.term_id = tid and x.name = nm
        and x.id not in (select (z->>'id')::uuid from jsonb_array_elements(p_items) z where nullif(z->>'id','') is not null)
        and not exists (select 1 from public.gb_log l where l.comp_id = x.id) and not exists (select 1 from public.gb_sheets h where h.comp_id = x.id);
      if exists (select 1 from public.gb_comps x where x.subject_id = p_subject and x.term_id = tid and x.name = nm) then raise exception 'البند «%» موجود من قبل. الحل: أعد فتح المادة ثم عدّله', nm; end if;
      insert into public.gb_comps(subject_id, term_id, name, max, min, ord) values (p_subject, tid, nm, mx, mn, k) returning id into i;
      keep := keep || i;
    else
      select * into c from public.gb_comps where id = (it->>'id')::uuid and subject_id = p_subject for update;
      if c.id is null then raise exception 'البند «%» لم يعد موجوداً. الحل: أعد فتح المادة', nm; end if;
      if c.name <> nm and exists (select 1 from public.gb_sheets where comp_id = c.id and status <> 'draft') then raise exception 'للبند «%» كشوف مُرسلة أو معتمدة، فلا يتغير اسمه. الحل: أعد فتح الكشوف أولاً', c.name; end if;
      if (c.max, c.min, c.term_id) is distinct from (mx, mn, tid) then
        if exists (select 1 from public.gb_sheets where comp_id = c.id and status <> 'draft') then raise exception 'للبند «%» كشوف مُرسلة أو معتمدة، فلا تتغير درجته. الحل: أعد فتح الكشوف أولاً', c.name; end if;
        if st = 'closed' or (select status from public.gb_terms where id = c.term_id) = 'closed' then raise exception 'الفصل مغلق، فلا يتغير البند «%». الحل: يعيد فتحه المدير الأكاديمي', c.name; end if;
        if c.term_id <> tid and exists (select 1 from public.gb_marks where comp_id = c.id) then raise exception 'للبند «%» درجات مرصودة، فلا يُنقل إلى فصل آخر. الحل: أضف بنداً جديداً في الفصل الآخر', c.name; end if;
        select max(mark) into hi from public.gb_marks where comp_id = c.id;
        if hi > mx then raise exception 'رُصدت في «%» درجة % وهي أكبر من العظمى الجديدة %. الحل: صحّح الدرجة أو اختر عظمى أكبر', c.name, trim_scale(hi), mx; end if;
        if cardinality(c.units) > 0 and c.max <> mx and hi is not null then raise exception 'البند «%» مربوط بامتحان في المنصة ورُصدت درجاته. الحل: افصل الامتحان أولاً ثم غيّر العظمى', c.name; end if;
        insert into public.gb_log(org_id, comp_id, event, old, new, by_user) select s.org_id, c.id, 'setup', format('%s: %s/%s', c.name, c.max, coalesce(c.min::text,'—')), format('%s: %s/%s', nm, mx, coalesce(mn::text,'—')), auth.uid()
          where exists (select 1 from public.gb_marks where comp_id = c.id);
      end if;
      update public.gb_comps set name = nm || case when name <> nm then chr(1) else '' end, max = mx, min = mn, term_id = tid, ord = k where id = c.id;
      keep := keep || c.id;
    end if;
  end loop;
  if exists (select 1 from public.gb_comps x where x.subject_id = p_subject and not (x.id = any(keep)) and (exists (select 1 from public.gb_log l where l.comp_id = x.id) or exists (select 1 from public.gb_sheets h where h.comp_id = x.id and h.status <> 'draft'))) then
    raise exception 'لا يُحذف بند رُصدت فيه درجات: «%». الحل: أبقه في التوزيع', (select string_agg(x.name, '، ') from public.gb_comps x where x.subject_id = p_subject and not (x.id = any(keep)) and exists (select 1 from public.gb_log l where l.comp_id = x.id)); end if;
  delete from public.gb_sheets where comp_id in (select id from public.gb_comps where subject_id = p_subject and not (id = any(keep)));
  delete from public.gb_comps where subject_id = p_subject and not (id = any(keep));
  update public.gb_comps set name = replace(name, chr(1), '') where subject_id = p_subject and position(chr(1) in name) > 0;
  select sum(max) into tot from public.gb_comps where subject_id = p_subject;
  if s.pass_min > coalesce(tot, 0) and tot is not null then raise exception 'مجموع التوزيع (%) أقل من النهاية الصغرى للمادة (%). الحل: صحّح أحدهما', trim_scale(tot), trim_scale(s.pass_min); end if;
end $$;

-- نسخ توزيع مادة إلى مواد أخرى لم يُرصد فيها شيء
create or replace function public.gb_comps_copy(p_from uuid, p_to uuid[]) returns jsonb language plpgsql security definer set search_path = public as $$
declare f public.gb_subjects; t public.gb_subjects; done int := 0; sk text[] := '{}'; tot numeric; begin
  select * into f from public.gb_subjects where id = p_from; perform public.gb_need_mgr(f.org_id); perform public.gb_year_open(f.year_id);
  select sum(max) into tot from public.gb_comps where subject_id = p_from;
  if tot is null then raise exception 'لا توزيع في المادة «%» لنسخه. الحل: احفظ توزيعها أولاً', f.name; end if;
  if exists (select 1 from public.gb_comps c join public.gb_terms z on z.id = c.term_id where c.subject_id = p_from and z.status = 'closed') then raise exception 'في التوزيع فصل مغلق. الحل: أعد فتح الفصل أولاً'; end if;
  for t in select * from public.gb_subjects where id = any(p_to) and id <> p_from and year_id = f.year_id for update loop
    if exists (select 1 from public.gb_comps c join public.gb_log l on l.comp_id = c.id where c.subject_id = t.id) or exists (select 1 from public.gb_comps c where c.subject_id = t.id and cardinality(c.units) > 0) or t.pass_min > tot then sk := sk || t.name; continue; end if;
    delete from public.gb_sheets where comp_id in (select id from public.gb_comps where subject_id = t.id);
    delete from public.gb_comps where subject_id = t.id;
    insert into public.gb_comps(subject_id, term_id, name, max, min, ord) select t.id, term_id, name, max, min, ord from public.gb_comps where subject_id = p_from;
    update public.gb_subjects set pass_min = coalesce(pass_min, f.pass_min) where id = t.id;
    done := done + 1;
  end loop;
  return jsonb_build_object('done', done, 'skipped', to_jsonb(sk)); end $$;

-- ===== الربط بامتحانات المنصة =====
create or replace function public.gb_units(p_comp uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.gb_subjects; c public.gb_comps; begin
  select * into c from public.gb_comps where id = p_comp; select * into s from public.gb_subjects where id = c.subject_id; perform public.gb_need_mgr(s.org_id);
  return (select coalesce(jsonb_agg(z order by z.linked desc, z.last desc), '[]') from (
    select x.unit, (public.ana_unit(x.unit)).title title, x.n, x.pending, x.last, x.unit = any(c.units) linked,
      (select jsonb_agg(jsonb_build_object('s', b.name, 'c', k.name)) from public.gb_comps k join public.gb_subjects b on b.id = k.subject_id where x.unit = any(k.units) and k.id <> c.id) used
    from (select coalesce(a.paper_id, a.exam_id) unit, count(distinct a.student_id) n, count(*) filter (where a.pending > 0) pending, max(a.created_at) last
      from public.exam_attempts a join public.gb_enroll e on e.student_id = a.student_id and e.year_id = s.year_id and e.grade = s.grade
      where not a.voided group by 1) x where x.unit is not null and (public.ana_unit(x.unit)).org = s.org_id) z);
end $$;

-- يجلب آخر محاولة سارية مكتملة التصحيح لكل طالب. لا يمس كشفاً مُرسلاً أو معتمداً
create or replace function public.gb_sync(p_comp uuid) returns int language plpgsql security definer set search_path = public as $$
declare c public.gb_comps; s public.gb_subjects; y public.gb_years; n int := 0; r record; begin
  select * into c from public.gb_comps where id = p_comp for no key update;
  if c.id is null or cardinality(c.units) = 0 then return 0; end if;
  select * into s from public.gb_subjects where id = c.subject_id; select * into y from public.gb_years where id = s.year_id;
  if y.status = 'closed' or (select status from public.gb_terms where id = c.term_id) = 'closed' then return 0; end if;
  perform 1 from public.gb_sheets where comp_id = p_comp for update;
  for r in
    with en as (select e.student_id, e.section from public.gb_enroll e where e.year_id = s.year_id and e.grade = s.grade and e.active and (s.track = '' or e.track = s.track)
        and not exists (select 1 from public.gb_sheets h where h.comp_id = p_comp and h.section = e.section and h.status <> 'draft')),
    at as (select distinct on (a.student_id) a.student_id, a.id, a.pending, round(round(a.score / a.total * c.max / y.step) * y.step, 2) v
      from public.exam_attempts a join en on en.student_id = a.student_id
      where coalesce(a.paper_id, a.exam_id) = any(c.units) and not a.voided and a.total > 0 order by a.student_id, a.created_at desc, a.id)
    select en.student_id, en.section, at.id aid, case when at.id is null or at.pending > 0 then null else least(greatest(at.v, 0), c.max) end v, m.mark, m.flag, m.source, m.attempt_id
    from en left join at using (student_id) left join public.gb_marks m on m.comp_id = p_comp and m.student_id = en.student_id
    where not exists (select 1 from public.gb_sheets o where o.comp_id = p_comp and o.section = m.section and o.section <> en.section and o.status <> 'draft') and (
          (at.id is not null and at.pending = 0 and (m.student_id is null or m.source <> 'exam' or m.mark is distinct from least(greatest(at.v,0), c.max) or m.attempt_id is distinct from at.id))
       or (m.source = 'exam' and (at.id is null or at.pending > 0)))
  loop
    if r.v is null then delete from public.gb_marks where comp_id = p_comp and student_id = r.student_id;
    else insert into public.gb_marks(comp_id, student_id, mark, flag, source, attempt_id, section, by_user, at) values (p_comp, r.student_id, r.v, null, 'exam', r.aid, r.section, null, now())
      on conflict (comp_id, student_id) do update set section = excluded.section, mark = excluded.mark, flag = null, source = 'exam', attempt_id = excluded.attempt_id, by_user = null, at = now(); end if;
    if coalesce(trim_scale(r.mark)::text, r.flag) is distinct from trim_scale(r.v)::text then
      insert into public.gb_log(org_id, comp_id, student_id, section, event, old, new, source, reason)
        values (s.org_id, p_comp, r.student_id, r.section, 'mark', coalesce(trim_scale(r.mark)::text, r.flag), trim_scale(r.v)::text, 'exam', case when r.v is null then 'أُلغيت محاولة الامتحان أو عادت إلى التصحيح' else 'من امتحان المنصة' end);
      n := n + 1; end if;
  end loop;
  return n; end $$;

create or replace function public.gb_link(p_comp uuid, p_units uuid[]) returns int language plpgsql security definer set search_path = public as $$
declare c public.gb_comps; s public.gb_subjects; u uuid; us uuid[] := (select coalesce(array_agg(distinct x), '{}') from unnest(coalesce(p_units,'{}')) x where x is not null); begin
  select * into c from public.gb_comps where id = p_comp for update; select * into s from public.gb_subjects where id = c.subject_id;
  perform public.gb_need_mgr(s.org_id); perform public.gb_year_open(s.year_id);
  if (select status from public.gb_terms where id = c.term_id) = 'closed' then raise exception 'الفصل مغلق ولا يقبل تعديلاً. الحل: يعيد فتحه المدير الأكاديمي'; end if;
  if exists (select 1 from public.gb_sheets where comp_id = p_comp and status <> 'draft') then raise exception 'للبند كشوف مُرسلة أو معتمدة. الحل: أعد فتحها قبل تغيير الربط'; end if;
  foreach u in array us loop
    if (public.ana_unit(u)).org is distinct from s.org_id then raise exception 'الامتحان لا يتبع هذه الجهة. الحل: اختر امتحاناً من القائمة'; end if; end loop;
  update public.gb_comps set units = us where id = p_comp;
  insert into public.gb_log(org_id, comp_id, event, old, new, by_user) values (s.org_id, p_comp, 'setup', 'امتحانات مربوطة: ' || cardinality(c.units), 'امتحانات مربوطة: ' || cardinality(us), auth.uid());
  -- عند فك الربط تبقى الدرجات المجلوبة وتصبح قابلة للتعديل كأي رصد يدوي
  if cardinality(us) = 0 then update public.gb_marks set source = 'manual', attempt_id = null, by_user = auth.uid() where comp_id = p_comp and source = 'exam'; return 0; end if;
  return public.gb_sync(p_comp); end $$;

-- ===== الرصد =====
create or replace function public.gb_board(p_year uuid, p_term uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare y public.gb_years; begin
  select * into y from public.gb_years where id = p_year;
  if y.id is null or not (public.gb_lead(y.org_id) or public.gb_mgr(y.org_id) or public.gb_teach(y.org_id)) then raise exception 'لا تملك صلاحية سجل الدرجات في هذه الجهة. الحل: اطلب من مدير المنصة تحديد «نطاق التدريس» لك'; end if;
  return (with cl as (select e.grade, e.section, e.track, count(*) n from public.gb_enroll e where e.year_id = p_year and e.active group by 1,2,3),
    ss as (select s.id, s.grade, s.name, s.track, s.ord, cl.section, sum(cl.n)::int n from public.gb_subjects s join cl on cl.grade = s.grade and (s.track = '' or s.track = cl.track)
      where s.year_id = p_year group by s.id, cl.section),
    ok as materialized (select ss.*, public.gb_can_enter(y.org_id, ss.grade, ss.section, ss.name) ent from ss where public.gb_can_view(y.org_id, ss.grade, ss.section, ss.name)),
    fl as materialized (select m.comp_id, e.section, count(*)::int f from public.gb_marks m join public.gb_comps c on c.id = m.comp_id and c.term_id = p_term join public.gb_subjects s on s.id = c.subject_id
      join public.gb_enroll e on e.student_id = m.student_id and e.year_id = p_year and e.active and e.grade = s.grade and (s.track = '' or e.track = s.track)
      where c.subject_id in (select id from ok) group by 1,2)
    select coalesce(jsonb_agg(jsonb_build_object('id', ok.id, 'grade', ok.grade, 'section', ok.section, 'name', ok.name, 'track', ok.track, 'n', ok.n, 'enter', ok.ent,
      'comps', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'max', c.max, 'f', coalesce(fl.f,0), 'st', coalesce(h.status,'draft'), 'exam', cardinality(c.units) > 0) order by c.ord), '[]')
        from public.gb_comps c left join fl on fl.comp_id = c.id and fl.section = ok.section left join public.gb_sheets h on h.comp_id = c.id and h.section = ok.section where c.subject_id = ok.id and c.term_id = p_term)
      ) order by ok.grade, ok.section, ok.ord, ok.name), '[]') from ok);
end $$;

create or replace function public.gb_sheet(p_subject uuid, p_term uuid, p_section text) returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.gb_subjects; y public.gb_years; t public.gb_terms; c uuid; sec text := coalesce(p_section,''); begin
  select * into s from public.gb_subjects where id = p_subject;
  if s.id is null then raise exception 'المادة غير موجودة. الحل: ارجع إلى القائمة وحدّثها'; end if;
  if not public.gb_can_view(s.org_id, s.grade, sec, s.name) then raise exception 'هذا الكشف خارج نطاق تدريسك. الحل: اطلب من مدير المنصة تعديل نطاقك'; end if;
  select * into y from public.gb_years where id = s.year_id; select * into t from public.gb_terms where id = p_term and year_id = s.year_id;
  if t.id is null then raise exception 'الفصل غير موجود. الحل: حدّث الصفحة'; end if;
  for c in select id from public.gb_comps where subject_id = p_subject and term_id = p_term and cardinality(units) > 0 order by id loop perform public.gb_sync(c); end loop;
  return jsonb_build_object('grade', s.grade, 'section', sec, 'name', s.name, 'track', s.track, 'year', y.name, 'term', t.name, 'step', y.step, 'org', s.org_id,
    'closed', y.status = 'closed' or t.status = 'closed', 'enter', public.gb_can_enter(s.org_id, s.grade, sec, s.name),
    'comps', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'max', c.max, 'min', c.min, 'units', cardinality(c.units), 'st', coalesce(h.status,'draft'), 'note', h.note, 'reopened', coalesce(h.reopened,0),
        'sub_by', (select full_name from public.profiles where id = h.submitted_by), 'sub_at', h.submitted_at, 'dec_by', (select full_name from public.profiles where id = h.decided_by), 'dec_at', h.decided_at,
        'mine', h.submitted_by = auth.uid() or exists (select 1 from public.gb_marks m where m.comp_id = c.id and m.by_user = auth.uid()
              and m.student_id in (select student_id from public.gb_enroll e where e.year_id = s.year_id and e.section = sec and e.grade = s.grade)),
        'pending', (select count(*) from public.exam_attempts a join public.gb_enroll e on e.student_id = a.student_id and e.year_id = s.year_id and e.grade = s.grade and e.section = sec and e.active
              where coalesce(a.paper_id, a.exam_id) = any(c.units) and not a.voided and a.pending > 0),
        -- درجات تغيّرت في الامتحان بعد إرسال الكشف أو اعتماده
        'drift', case when coalesce(h.status,'draft') = 'draft' then 0 else (select count(*) from public.gb_marks m join public.gb_enroll e on e.student_id = m.student_id and e.year_id = s.year_id and e.section = sec and e.grade = s.grade
              left join public.exam_attempts a on a.id = m.attempt_id
              where m.comp_id = c.id and m.source = 'exam' and (a.id is null or a.voided or a.pending > 0 or least(round(round(a.score / nullif(a.total,0) * c.max / y.step) * y.step, 2), c.max) is distinct from m.mark)) end
      ) order by c.ord), '[]') from public.gb_comps c left join public.gb_sheets h on h.comp_id = c.id and h.section = sec where c.subject_id = p_subject and c.term_id = p_term),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('id', st.id, 'no', st.student_no, 'name', st.full_name,
        'm', (select coalesce(jsonb_object_agg(m.comp_id, jsonb_build_object('v', trim_scale(m.mark), 'f', m.flag, 's', m.source)), '{}') from public.gb_marks m join public.gb_comps c on c.id = m.comp_id and c.subject_id = p_subject and c.term_id = p_term where m.student_id = st.id)
      ) order by st.full_name, st.student_no), '[]') from public.gb_enroll e join public.students st on st.id = e.student_id
      where e.year_id = s.year_id and e.grade = s.grade and e.section = sec and e.active and (s.track = '' or e.track = s.track)));
end $$;

-- p_rows: [{c: البند, s: الطالب, v: الدرجة أو null, f: absent|excused|null, was: القيمة التي كانت على الشاشة}]
create or replace function public.gb_marks_save(p_subject uuid, p_term uuid, p_section text, p_rows jsonb, p_source text, p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.gb_subjects; y public.gb_years; sec text := coalesce(p_section,''); r record; c public.gb_comps; h public.gb_sheets; m public.gb_marks; nm text; cur text; nw text; n int := 0; cid uuid; why text := nullif(btrim(coalesce(p_reason,'')),''); begin
  select * into s from public.gb_subjects where id = p_subject;
  if s.id is null or not public.gb_can_enter(s.org_id, s.grade, sec, s.name) then raise exception 'لا تملك صلاحية الرصد في هذا الكشف. الحل: اطلب من مدير المنصة تعديل «نطاق التدريس»'; end if;
  y := public.gb_year_open(s.year_id);
  if not exists (select 1 from public.gb_terms where id = p_term and year_id = y.id and status = 'open') then raise exception 'الفصل مغلق ولا يقبل الرصد. الحل: يعيد فتحه المدير الأكاديمي'; end if;
  if coalesce(p_source,'manual') not in ('manual','excel') then raise exception 'مصدر غير صالح. الحل: أعد فتح الكشف'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 5000 then raise exception 'بيانات الرصد غير صالحة. الحل: أعد فتح الكشف'; end if;
  for cid in select distinct (x->>'c')::uuid from jsonb_array_elements(p_rows) x order by 1 loop
    select * into c from public.gb_comps where id = cid and subject_id = p_subject and term_id = p_term for share;
    if c.id is null then raise exception 'أحد البنود لم يعد موجوداً. الحل: أعد فتح الكشف'; end if;
    insert into public.gb_sheets(comp_id, section) values (cid, sec) on conflict do nothing;
    select * into h from public.gb_sheets where comp_id = cid and section = sec for update;
    if h.status <> 'draft' then raise exception 'كشف «%» % ولا يقبل التعديل. الحل: %', c.name, case h.status when 'approved' then 'معتمد' else 'بانتظار الاعتماد' end,
      case h.status when 'approved' then 'يعيد فتحه مدير الامتحانات أو المدير الأكاديمي بمبرر مكتوب' else 'يعيده المعتمِد إليك أولاً' end; end if;
    for r in select (x->>'s')::uuid sid, nullif(x->>'v','')::numeric v, nullif(x->>'f','') f, x->>'was' was, x ? 'was' haswas, case when x->>'src' in ('manual','excel') then x->>'src' else coalesce(p_source,'manual') end src from jsonb_array_elements(p_rows) x where (x->>'c')::uuid = cid loop
      select st.full_name into nm from public.gb_enroll e join public.students st on st.id = e.student_id
        where e.year_id = y.id and e.student_id = r.sid and e.grade = s.grade and e.section = sec and e.active and (s.track = '' or e.track = s.track);
      if nm is null then raise exception 'أحد الطلاب ليس في هذه الشعبة. الحل: أعد فتح الكشف'; end if;
      if r.v is not null and r.f is not null then raise exception 'اختر لـ «%» درجة أو حالة، لا كليهما. الحل: امسح أحدهما', nm; end if;
      if r.f is not null and r.f not in ('absent','excused') then raise exception 'حالة غير معروفة. الحل: اختر غائب أو معذور'; end if;
      if r.v < 0 or r.v > c.max then raise exception 'درجة «%» في «%» هي %، والمسموح من 0 إلى %. الحل: صحّح الدرجة', nm, c.name, trim_scale(r.v), trim_scale(c.max); end if;
      if r.v is not null and mod(r.v, y.step) <> 0 then raise exception 'درجة «%» (%) لا تقبل هذا الكسر. الحل: استخدم مضاعفات %', nm, trim_scale(r.v), trim_scale(y.step); end if;
      m := null; select * into m from public.gb_marks where comp_id = cid and student_id = r.sid for update;
      cur := coalesce(trim_scale(m.mark)::text, m.flag); nw := coalesce(trim_scale(r.v)::text, r.f);
      if cur is not distinct from nw then continue; end if;
      if r.haswas and r.was is distinct from cur then raise exception 'غيّر مستخدم آخر درجة «%» في «%» إلى % أثناء عملك. الحل: أعد فتح الكشف ثم راجعها', nm, c.name, coalesce(cur,'فارغة'); end if;
      if m.section <> sec and exists (select 1 from public.gb_sheets o where o.comp_id = cid and o.section = m.section and o.status <> 'draft') then raise exception 'درجة «%» في «%» مقفلة في كشف شعبته السابقة. الحل: يعيد فتح ذلك الكشف مدير الامتحانات أو المدير الأكاديمي', nm, c.name; end if;
      if m.source = 'exam' then raise exception 'درجة «%» في «%» من امتحان المنصة. الحل: عدّلها من تصحيح الامتحان ليبقى سجلها', nm, c.name; end if;
      if h.reopened > 0 and why is null then raise exception 'سبق اعتماد كشف «%»، فاكتب سبب التعديل. الحل: اكتبه في خانة السبب', c.name; end if;
      if nw is null then delete from public.gb_marks where comp_id = cid and student_id = r.sid;
      else insert into public.gb_marks(comp_id, student_id, mark, flag, source, section, by_user, at) values (cid, r.sid, r.v, r.f, r.src, sec, auth.uid(), now())
        on conflict (comp_id, student_id) do update set section = excluded.section, mark = excluded.mark, flag = excluded.flag, source = excluded.source, attempt_id = null, by_user = excluded.by_user, at = now(); end if;
      insert into public.gb_log(org_id, comp_id, student_id, section, event, old, new, reason, source, by_user) values (s.org_id, cid, r.sid, sec, 'mark', cur, nw, why, r.src, auth.uid());
      n := n + 1;
    end loop;
  end loop;
  return jsonb_build_object('saved', n); end $$;

create or replace function public.gb_submit(p_comp uuid, p_section text) returns void language plpgsql security definer set search_path = public as $$
declare c public.gb_comps; s public.gb_subjects; h public.gb_sheets; sec text := coalesce(p_section,''); n int; tot int; begin
  select * into c from public.gb_comps where id = p_comp for no key update; select * into s from public.gb_subjects where id = c.subject_id;
  if s.id is null or not public.gb_can_enter(s.org_id, s.grade, sec, s.name) then raise exception 'لا تملك صلاحية إرسال هذا الكشف. الحل: اطلب من مدير المنصة تعديل «نطاق التدريس»'; end if;
  perform public.gb_year_open(s.year_id);
  if (select status from public.gb_terms where id = c.term_id) = 'closed' then raise exception 'الفصل مغلق. الحل: يعيد فتحه المدير الأكاديمي'; end if;
  insert into public.gb_sheets(comp_id, section) values (p_comp, sec) on conflict do nothing;
  select * into h from public.gb_sheets where comp_id = p_comp and section = sec for update;
  if h.status <> 'draft' then raise exception 'أُرسل هذا الكشف من قبل. الحل: حدّث الصفحة'; end if;
  if cardinality(c.units) > 0 then perform public.gb_sync(p_comp); end if;
  select count(*), count(*) filter (where m.student_id is null) into tot, n from public.gb_enroll e left join public.gb_marks m on m.comp_id = p_comp and m.student_id = e.student_id
    where e.year_id = s.year_id and e.grade = s.grade and e.section = sec and e.active and (s.track = '' or e.track = s.track);
  if tot = 0 then raise exception 'لا طلاب في هذه الشعبة. الحل: قيّد الطلاب من «الإعداد»'; end if;
  if n > 0 then raise exception 'بقي % طالباً بلا درجة في «%». الحل: ارصد درجته أو سجّله غائباً أو معذوراً', n, c.name; end if;
  update public.gb_sheets set status = 'submitted', submitted_by = auth.uid(), submitted_at = now(), decided_by = null, decided_at = null, note = null where comp_id = p_comp and section = sec;
  insert into public.gb_log(org_id, comp_id, section, event, new, by_user) values (s.org_id, p_comp, sec, 'submit', tot::text, auth.uid());
end $$;

create or replace function public.gb_decide(p_comp uuid, p_section text, p_action text, p_note text, p_seen timestamptz) returns void language plpgsql security definer set search_path = public as $$
declare c public.gb_comps; s public.gb_subjects; h public.gb_sheets; sec text := coalesce(p_section,''); nt text := nullif(btrim(coalesce(p_note,'')),''); begin
  select * into c from public.gb_comps where id = p_comp for share; select * into s from public.gb_subjects where id = c.subject_id;
  if s.id is null then raise exception 'البند غير موجود. الحل: حدّث الصفحة'; end if;
  perform public.gb_year_open(s.year_id);
  if (select status from public.gb_terms where id = c.term_id) = 'closed' then raise exception 'الفصل مغلق. الحل: يعيد فتحه المدير الأكاديمي أولاً'; end if;
  select * into h from public.gb_sheets where comp_id = p_comp and section = sec for update;
  if p_action = 'reopen' then
    if not public.gb_mgr(s.org_id) then raise exception 'إعادة فتح كشف معتمد لمدير الامتحانات أو المدير الأكاديمي. الحل: اطلبها من أحدهما'; end if;
    if h.status is distinct from 'approved' then raise exception 'الكشف ليس معتمداً. الحل: حدّث الصفحة'; end if;
    if length(coalesce(nt,'')) < 5 then raise exception 'اكتب سبب إعادة الفتح بوضوح'; end if;
    update public.gb_sheets set status = 'draft', reopened = reopened + 1, note = nt, decided_by = auth.uid(), decided_at = now() where comp_id = p_comp and section = sec;
  elsif p_action in ('approve','return') then
    if not public.gb_role(s.org_id, array['exam_manager','academic_director','supervisor','grade_approver']) then raise exception 'اعتماد الكشوف للموجّه أو معتمد النتائج أو مدير الامتحانات أو المدير الأكاديمي. الحل: اطلب الاعتماد من أحدهم'; end if;
    if h.status is distinct from 'submitted' then raise exception 'الكشف ليس بانتظار الاعتماد. الحل: حدّث الصفحة'; end if;
    if p_action = 'approve' then
      if p_seen is distinct from h.submitted_at then raise exception 'أُعيد إرسال هذا الكشف بعد أن فتحته. الحل: أعد فتحه وراجعه ثم اعتمده'; end if;
      if h.submitted_by = auth.uid() or exists (select 1 from public.gb_marks m join public.gb_enroll e on e.student_id = m.student_id and e.year_id = s.year_id and e.grade = s.grade and e.section = sec where m.comp_id = p_comp and m.by_user = auth.uid()) then
        raise exception 'لا يعتمد أحد كشفاً رصده أو أرسله بنفسه. الحل: يعتمده زميل يملك صلاحية الاعتماد'; end if;
      update public.gb_sheets set status = 'approved', decided_by = auth.uid(), decided_at = now(), note = nt where comp_id = p_comp and section = sec;
    else
      if length(coalesce(nt,'')) < 3 then raise exception 'اكتب سبب الإعادة ليعرف المعلم ما يصححه'; end if;
      update public.gb_sheets set status = 'draft', decided_by = auth.uid(), decided_at = now(), note = nt where comp_id = p_comp and section = sec;
    end if;
  else raise exception 'إجراء غير معروف. الحل: حدّث الصفحة'; end if;
  insert into public.gb_log(org_id, comp_id, section, event, reason, by_user) values (s.org_id, p_comp, sec, p_action, nt, auth.uid());
end $$;

create or replace function public.gb_history(p_comp uuid, p_section text, p_student uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare s public.gb_subjects; begin
  select b.* into s from public.gb_subjects b join public.gb_comps c on c.subject_id = b.id where c.id = p_comp;
  if s.id is null or not public.gb_can_view(s.org_id, s.grade, coalesce(p_section,''), s.name) then raise exception 'هذا السجل خارج نطاقك. الحل: اطلب من مدير المنصة تعديل نطاقك'; end if;
  return (select coalesce(jsonb_agg(z order by z.id desc), '[]') from (select l.id, l.event, l.old, l.new, l.reason, l.source, l.at, st.full_name student, p.full_name by
    from public.gb_log l left join public.students st on st.id = l.student_id left join public.profiles p on p.id = l.by_user
    where l.comp_id = p_comp and (l.section = coalesce(p_section,'') or (l.section is null and l.event = 'setup')) and (p_student is null or l.student_id = p_student) order by l.id desc limit 300) z);
end $$;

-- ===== كشف الشعبة: مجموع كل طالب في كل مادة (الغائب صفر، والمعذور أو غير المرصود يجعل المجموع غير مكتمل) =====
create or replace function public.gb_class(p_year uuid, p_grade text, p_section text, p_term uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare y public.gb_years; sec text := coalesce(p_section,''); begin
  select * into y from public.gb_years where id = p_year;
  if y.id is null then raise exception 'العام الدراسي غير موجود. الحل: حدّث الصفحة'; end if;
  if not exists (select 1 from public.gb_subjects s where s.year_id = p_year and s.grade = p_grade and public.gb_can_view(y.org_id, s.grade, sec, s.name)) then raise exception 'لا مواد لهذه الشعبة في نطاقك. الحل: أضف المواد من «الإعداد» أو راجع نطاق تدريسك'; end if;
  return (with sb as materialized (select s.*, (select sum(c.max) from public.gb_comps c where c.subject_id = s.id and (p_term is null or c.term_id = p_term)) mx,
        (select count(*) from public.gb_comps c where c.subject_id = s.id and (p_term is null or c.term_id = p_term)) nc,
        exists (select 1 from public.gb_comps c left join public.gb_sheets h on h.comp_id = c.id and h.section = sec where c.subject_id = s.id and (p_term is null or c.term_id = p_term) and coalesce(h.status,'draft') <> 'approved') draft
      from public.gb_subjects s where s.year_id = p_year and s.grade = p_grade and public.gb_can_view(y.org_id, s.grade, sec, s.name)
        and (s.track = '' or exists (select 1 from public.gb_enroll e where e.year_id = p_year and e.grade = p_grade and e.section = sec and e.track = s.track and e.active))),
    en as (select e.student_id, e.track, st.student_no, st.full_name from public.gb_enroll e join public.students st on st.id = e.student_id where e.year_id = p_year and e.grade = p_grade and e.section = sec and e.active),
    tt as materialized (select en.student_id, sb.id sid, sum(m.mark) v, count(m.comp_id) f, count(*) filter (where m.flag = 'absent') ab, count(*) filter (where m.flag = 'excused') ex
      from en join sb on (sb.track = '' or sb.track = en.track) join public.gb_comps c on c.subject_id = sb.id and (p_term is null or c.term_id = p_term) left join public.gb_marks m on m.comp_id = c.id and m.student_id = en.student_id group by 1,2)
    select jsonb_build_object('subjects', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'max', mx, 'min', case when p_term is null then pass_min end, 'counted', counted, 'draft', draft) order by ord, name), '[]') from sb where nc > 0),
      'rows', (select coalesce(jsonb_agg(jsonb_build_object('no', en.student_no, 'name', en.full_name,
          't', (select coalesce(jsonb_object_agg(tt.sid, jsonb_build_object('v', trim_scale(coalesce(tt.v,0)), 'ok', tt.f = sb.nc and tt.ex = 0, 'any', tt.f > 0, 'ab', tt.ab, 'ex', tt.ex)), '{}') from tt join sb on sb.id = tt.sid where tt.student_id = en.student_id)
        ) order by en.full_name, en.student_no), '[]') from en)));
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'gb\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    -- الدوال المساعدة تُستدعى من داخل الدوال الأخرى فقط
    if f.proname not in ('gb_sync','gb_need_mgr','gb_year_open','gb_log_lock','gb_can_enter','gb_can_view','gb_mgr','gb_live','gb_role','gb_lead','gb_teach') then execute format('grant execute on function %s to authenticated', f.sig); end if;
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;
