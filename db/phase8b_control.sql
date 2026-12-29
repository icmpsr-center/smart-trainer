-- المرحلة 8ب: الكنترول — جدول الامتحانات، اللجان وأرقام الجلوس، الحضور والأعذار، الأرقام السرية، تسليم الأوراق، الرصد المزدوج، الترحيل إلى سجل الدرجات
-- القاعدة: من يعرف صاحب الورقة لا يرصد درجتها، ومن يرصدها لا يعرف صاحبها
-- كل الجداول مغلقة أمام الوصول المباشر، والوصول عبر دوال ct_* التي تتحقق من المهمة في الدورة

create table if not exists public.ct_rounds (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),
  term_id uuid not null references public.gb_terms(id),
  name text not null check (length(btrim(name)) between 3 and 80),
  secret boolean not null default true,                 -- أرقام سرية؛ وإلا يُرصد برقم الجلوس
  bundle int not null default 25 check (bundle between 5 and 200),
  status text not null default 'open' check (status in ('open','closed')),
  created_by uuid, created_at timestamptz not null default now(),
  unique (term_id, name)
);
create table if not exists public.ct_exams (
  id uuid primary key default gen_random_uuid(),
  round_id uuid not null references public.ct_rounds(id),
  comp_id uuid not null unique references public.gb_comps(id),   -- بند سجل الدرجات الذي تُرحَّل إليه الدرجات
  day date, start_at time, mins int check (mins between 10 and 600),
  posted_at timestamptz, posted_by uuid
);
create index if not exists ct_exams_round on public.ct_exams(round_id);
create table if not exists public.ct_rooms (
  id uuid primary key default gen_random_uuid(),
  round_id uuid not null references public.ct_rounds(id),
  no int not null check (no between 1 and 999),
  place text not null default '', cap int not null check (cap between 1 and 1000),
  staff text not null default '',                       -- أسماء رئيس اللجنة والملاحظين للمطبوعات
  unique (round_id, no)
);
create table if not exists public.ct_members (
  id uuid primary key default gen_random_uuid(),
  round_id uuid not null references public.ct_rounds(id),
  user_id uuid not null, duty text not null check (duty in ('head','secret','entry','room')),
  room_id uuid references public.ct_rooms(id),
  added_by uuid, added_at timestamptz not null default now(),
  check ((duty = 'room') = (room_id is not null))
);
create unique index if not exists ct_members_one on public.ct_members(round_id, user_id, duty, coalesce(room_id, '00000000-0000-0000-0000-000000000000'));
create index if not exists ct_members_room on public.ct_members(room_id);
create table if not exists public.ct_seats (
  round_id uuid not null references public.ct_rounds(id),
  student_id uuid not null references public.students(id),
  seat_no int not null check (seat_no > 0),
  room_id uuid not null references public.ct_rooms(id),
  primary key (round_id, student_id), unique (round_id, seat_no)
);
create index if not exists ct_seats_room on public.ct_seats(room_id);
create index if not exists ct_seats_student on public.ct_seats(student_id);
create table if not exists public.ct_attend (
  exam_id uuid not null references public.ct_exams(id),
  student_id uuid not null references public.students(id),
  status text not null check (status in ('present','absent','excused')),
  note text, by_user uuid, at timestamptz not null default now(),
  primary key (exam_id, student_id)
);
create index if not exists ct_attend_student on public.ct_attend(student_id);
create table if not exists public.ct_room_done (
  exam_id uuid not null references public.ct_exams(id),
  room_id uuid not null references public.ct_rooms(id),
  present int not null, papers int not null, note text, by_user uuid, at timestamptz not null default now(),
  primary key (exam_id, room_id)
);
create index if not exists ct_room_done_room on public.ct_room_done(room_id);
create table if not exists public.ct_codes (
  exam_id uuid not null references public.ct_exams(id),
  student_id uuid not null references public.students(id),
  code int not null, bundle int not null,
  primary key (exam_id, student_id), unique (exam_id, code)
);
create index if not exists ct_codes_student on public.ct_codes(student_id);
create table if not exists public.ct_passes (
  exam_id uuid not null references public.ct_exams(id),
  bundle int not null, pass int not null check (pass in (1,2)),
  user_id uuid not null, done_at timestamptz,
  primary key (exam_id, bundle, pass)
);
create table if not exists public.ct_marks (
  exam_id uuid not null references public.ct_exams(id),
  code int not null, pass int not null check (pass in (1,2)),
  mark numeric not null check (mark >= 0), by_user uuid not null, at timestamptz not null default now(),
  primary key (exam_id, code, pass)
);
create table if not exists public.ct_moves (
  id bigint generated always as identity primary key,
  exam_id uuid not null references public.ct_exams(id),
  bundle int not null, event text not null check (event in ('out','in','store')),
  person text not null, cnt int not null, note text, by_user uuid, at timestamptz not null default now()
);
create index if not exists ct_moves_exam on public.ct_moves(exam_id, bundle);
create table if not exists public.ct_log (
  id bigint generated always as identity primary key,
  round_id uuid not null, exam_id uuid, student_id uuid, bundle int,
  event text not null, old text, new text, reason text,
  by_user uuid, at timestamptz not null default now()
);
create index if not exists ct_log_round on public.ct_log(round_id, id desc);

alter table public.gb_marks drop constraint if exists gb_marks_source_check;
alter table public.gb_marks add constraint gb_marks_source_check check (source in ('manual','excel','exam','control'));

do $$ declare t text; begin
  foreach t in array array['ct_rounds','ct_exams','ct_rooms','ct_members','ct_seats','ct_attend','ct_room_done','ct_codes','ct_passes','ct_marks','ct_moves','ct_log'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
  end loop;
  revoke all on sequence public.ct_moves_id_seq, public.ct_log_id_seq from public, anon, authenticated;
end $$;

create or replace function public.ct_log_lock() returns trigger language plpgsql set search_path = public as $$
begin raise exception 'سجل الكنترول غير قابل للتعديل أو الحذف. الحل: سجّل إجراءً جديداً'; end $$;
do $$ declare t text; begin foreach t in array array['ct_log','ct_moves'] loop
  execute format('drop trigger if exists ct_lock on public.%I', t); execute format('create trigger ct_lock before update or delete on public.%I for each row execute function public.ct_log_lock()', t);
  execute format('drop trigger if exists ct_lock_t on public.%I', t); execute format('create trigger ct_lock_t before truncate on public.%I for each statement execute function public.ct_log_lock()', t);
end loop; end $$;

-- ===== حماية سجل الدرجات: بند الكنترول لا يُرصد ولا يُرسل ولا تتغير درجته إلا بالترحيل =====
create or replace function public.ct_guard_marks() returns trigger language plpgsql security definer set search_path = public as $$
declare c uuid := case when tg_op = 'DELETE' then old.comp_id else new.comp_id end; begin
  if coalesce(current_setting('ct.post', true), '') <> c::text and exists (select 1 from public.ct_exams where comp_id = c) then
    raise exception 'درجات هذا البند تُرصد في الكنترول. الحل: ارصدها من صفحة «الكنترول»، ثم يرحّلها رئيس الكنترول'; end if;
  return case when tg_op = 'DELETE' then old else new end; end $$;
drop trigger if exists ct_guard on public.gb_marks;
create trigger ct_guard before insert or update or delete on public.gb_marks for each row execute function public.ct_guard_marks();

create or replace function public.ct_guard_sheet() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = old.status then return new; end if;
  if new.status = 'submitted' and coalesce(current_setting('ct.post', true), '') <> new.comp_id::text and exists (select 1 from public.ct_exams where comp_id = new.comp_id) then
    raise exception 'كشف هذا البند يُرسل للاعتماد بترحيله من الكنترول. الحل: يرحّله رئيس الكنترول'; end if;
  if new.status = 'approved' and exists (select 1 from public.ct_exams e join public.ct_marks m on m.exam_id = e.id where e.comp_id = new.comp_id and m.by_user = auth.uid()) then
    raise exception 'لا يعتمد أحد كشفاً شارك في رصده. الحل: يعتمده زميل يملك صلاحية الاعتماد'; end if;
  return new; end $$;
drop trigger if exists ct_guard on public.gb_sheets;
create trigger ct_guard before update on public.gb_sheets for each row execute function public.ct_guard_sheet();

create or replace function public.ct_guard_comp() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.ct_exams where comp_id = old.id) then return case when tg_op = 'DELETE' then old else new end; end if;
  if tg_op = 'DELETE' then raise exception 'البند «%» في جدول امتحانات الكنترول، فلا يُحذف. الحل: احذفه من جدول الكنترول أولاً', old.name; end if;
  if (new.max, new.term_id, new.units) is distinct from (old.max, old.term_id, old.units) then raise exception 'البند «%» في جدول امتحانات الكنترول، فلا تتغير درجته ولا ربطه. الحل: احذفه من جدول الكنترول أولاً', old.name; end if;
  return new; end $$;
drop trigger if exists ct_guard on public.gb_comps;
create trigger ct_guard before update or delete on public.gb_comps for each row execute function public.ct_guard_comp();

-- ===== الصلاحيات =====
create or replace function public.ct_can(p_round uuid, p_duties text[], p_mgr boolean) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.ct_rounds r where r.id = p_round and public.account_live() and (
    (p_mgr and public.gb_mgr(r.org_id))
    or (public.has_org_role(r.org_id) and exists (select 1 from public.ct_members m where m.round_id = r.id and m.user_id = auth.uid() and m.duty = any(p_duties))))) $$;
create or replace function public.ct_need(p_round uuid, p_duties text[], p_mgr boolean, p_write boolean) returns public.ct_rounds language plpgsql stable security definer set search_path = public as $$
declare r public.ct_rounds; begin
  select * into r from public.ct_rounds where id = p_round;
  if r.id is null or not public.ct_can(p_round, p_duties, p_mgr) then raise exception 'هذا الإجراء ليس من مهامك في هذه الدورة. الحل: اطلب من مدير الامتحانات إضافة المهمة لك في «الفريق»'; end if;
  if p_write then
    if r.status = 'closed' then raise exception 'الدورة الامتحانية مغلقة. الحل: يعيد فتحها المدير الأكاديمي'; end if;
    perform public.gb_year_open((select year_id from public.gb_terms where id = r.term_id));
    if (select status from public.gb_terms where id = r.term_id) = 'closed' then raise exception 'الفصل مغلق. الحل: يعيد فتحه المدير الأكاديمي'; end if;
  end if;
  return r; end $$;
create or replace function public.ct_round_of(p_exam uuid) returns uuid language sql stable security definer set search_path = public as $$ select round_id from public.ct_exams where id = p_exam $$;

-- طلاب الامتحان: كل طالب نشط في صف المادة ومسارها، مع مقعده إن وُجد
create or replace function public.ct_sitters(p_exam uuid) returns table(student_id uuid, section text, seat_no int, room_id uuid) language sql stable security definer set search_path = public as $$
  select e.student_id, e.section, s.seat_no, s.room_id
  from public.ct_exams x join public.gb_comps c on c.id = x.comp_id join public.gb_subjects b on b.id = c.subject_id
  join public.gb_enroll e on e.year_id = b.year_id and e.grade = b.grade and e.active and (b.track = '' or e.track = b.track)
  left join public.ct_seats s on s.round_id = x.round_id and s.student_id = e.student_id where x.id = p_exam $$;

-- ===== الدورة =====
create or replace function public.ct_home(p_org uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare mgr boolean := public.gb_mgr(p_org); begin
  if not mgr and not (public.account_live() and public.has_org_role(p_org) and exists (select 1 from public.ct_members m join public.ct_rounds r on r.id = m.round_id where r.org_id = p_org and m.user_id = auth.uid())) then
    raise exception 'لست ضمن فريق الكنترول في هذه الجهة. الحل: يضيفك مدير الامتحانات من «الكنترول» ← «الفريق»'; end if;
  return jsonb_build_object('mgr', mgr, 'close', public.gb_role(p_org, array['academic_director']),
    'terms', case when mgr then (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', y.name || ' — ' || t.name) order by y.name desc, t.no), '[]') from public.gb_terms t join public.gb_years y on y.id = t.year_id where y.org_id = p_org and y.status = 'open' and t.status = 'open') else '[]' end,
    'rounds', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'term', y.name || ' — ' || t.name, 'year', y.name, 'secret', r.secret, 'bundle', r.bundle, 'status', r.status,
        'duties', (select coalesce(jsonb_agg(distinct m.duty), '[]') from public.ct_members m where m.round_id = r.id and m.user_id = auth.uid())) order by r.created_at desc), '[]')
      from public.ct_rounds r join public.gb_terms t on t.id = r.term_id join public.gb_years y on y.id = t.year_id
      where r.org_id = p_org and (mgr or exists (select 1 from public.ct_members m where m.round_id = r.id and m.user_id = auth.uid()))));
end $$;

create or replace function public.ct_round_save(p_org uuid, p_id uuid, p jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare r public.ct_rounds; i uuid; nm text := regexp_replace(btrim(coalesce(p->>'name','')), '\s+', ' ', 'g'); sz int := coalesce(nullif(p->>'bundle','')::int, 25); sec boolean := coalesce((p->>'secret')::boolean, true); t uuid := nullif(p->>'term','')::uuid; begin
  if length(nm) not between 3 and 80 then raise exception 'اكتب اسم الدورة، مثل «امتحانات نهاية الفصل الأول»'; end if;
  if sz not between 5 and 200 then raise exception 'حجم الحزمة من 5 إلى 200 ورقة. الحل: صحّح الرقم'; end if;
  if p_id is null then
    perform public.gb_need_mgr(p_org);
    if not exists (select 1 from public.gb_terms z join public.gb_years y on y.id = z.year_id where z.id = t and y.org_id = p_org and y.status = 'open' and z.status = 'open') then raise exception 'اختر فصلاً مفتوحاً من سجل الدرجات. الحل: أنشئ العام والفصول هناك أولاً'; end if;
    if exists (select 1 from public.ct_rounds where term_id = t and name = nm) then raise exception 'توجد دورة بهذا الاسم في الفصل. الحل: اخترها من القائمة أو غيّر الاسم'; end if;
    insert into public.ct_rounds(org_id, term_id, name, secret, bundle, created_by) values (p_org, t, nm, sec, sz, auth.uid()) returning id into i;
    insert into public.ct_log(round_id, event, new, by_user) values (i, 'round', nm, auth.uid());
    return i;
  end if;
  r := public.ct_need(p_id, '{}', true, true);
  perform 1 from public.ct_rounds where id = p_id for update;
  if (sec, sz) is distinct from (r.secret, r.bundle) and exists (select 1 from public.ct_codes c join public.ct_exams e on e.id = c.exam_id where e.round_id = p_id) then raise exception 'صدرت أرقام أوراق في هذه الدورة، فلا يتغير نظام الأرقام ولا حجم الحزمة. الحل: أنشئ دورة جديدة'; end if;
  if exists (select 1 from public.ct_rounds where term_id = r.term_id and name = nm and id <> p_id) then raise exception 'توجد دورة بهذا الاسم في الفصل. الحل: اخترها من القائمة أو غيّر الاسم'; end if;
  update public.ct_rounds set name = nm, secret = sec, bundle = sz where id = p_id;
  insert into public.ct_log(round_id, event, old, new, by_user) values (p_id, 'round', format('%s، سري %s، حزمة %s', r.name, r.secret, r.bundle), format('%s، سري %s، حزمة %s', nm, sec, sz), auth.uid());
  return p_id; end $$;

create or replace function public.ct_round_status(p_round uuid, p_closed boolean) returns void language plpgsql security definer set search_path = public as $$
declare r public.ct_rounds; n int; begin
  select * into r from public.ct_rounds where id = p_round for update;
  if r.id is null or not public.gb_role(r.org_id, array['academic_director']) then raise exception 'إغلاق الدورة وفتحها للمدير الأكاديمي فقط. الحل: اطلبه منه'; end if;
  if p_closed then select count(*) into n from public.ct_exams where round_id = p_round and posted_at is null;
    if n > 0 then raise exception 'بقي % امتحاناً لم تُرحَّل درجاته. الحل: رحّلها أو احذفها من الجدول', n; end if; end if;
  update public.ct_rounds set status = case when p_closed then 'closed' else 'open' end where id = p_round;
  insert into public.ct_log(round_id, event, new, by_user) values (p_round, 'round', case when p_closed then 'إغلاق الدورة' else 'فتح الدورة' end, auth.uid()); end $$;

create or replace function public.ct_round(p_round uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, array['head','secret','entry','room'], true, false); full_ boolean := public.ct_can(p_round, array['head'], true); begin
  return jsonb_build_object('id', r.id, 'name', r.name, 'secret', r.secret, 'bundle', r.bundle, 'status', r.status, 'org', (select name from public.orgs where id = r.org_id),
    'mgr', public.gb_mgr(r.org_id), 'duties', (select coalesce(jsonb_agg(distinct duty), '[]') from public.ct_members where round_id = p_round and user_id = auth.uid()),
    'my_rooms', (select coalesce(jsonb_agg(room_id), '[]') from public.ct_members where round_id = p_round and user_id = auth.uid() and duty = 'room'),
    'exams', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'subject', b.name, 'grade', b.grade, 'track', b.track, 'comp', c.name, 'max', c.max, 'day', x.day, 'start', to_char(x.start_at,'HH24:MI'), 'mins', x.mins, 'posted', x.posted_at)
        order by x.day nulls last, x.start_at, b.grade, b.ord), '[]') from public.ct_exams x join public.gb_comps c on c.id = x.comp_id join public.gb_subjects b on b.id = c.subject_id where x.round_id = p_round),
    'rooms', (select coalesce(jsonb_agg(jsonb_build_object('id', z.id, 'no', z.no, 'place', z.place, 'cap', z.cap, 'staff', z.staff, 'n', (select count(*) from public.ct_seats s where s.room_id = z.id)) order by z.no), '[]') from public.ct_rooms z where z.round_id = p_round),
    'seats', (select count(*) from public.ct_seats where round_id = p_round),
    'need', case when full_ then (select count(distinct t.student_id) from public.ct_exams x cross join lateral public.ct_sitters(x.id) t where x.round_id = p_round) end,
    'noseat', case when full_ then (select count(distinct t.student_id) from public.ct_exams x cross join lateral public.ct_sitters(x.id) t where x.round_id = p_round and t.seat_no is null) end,
    'members', case when full_ then (select coalesce(jsonb_agg(jsonb_build_object('user', m.user_id, 'name', p.full_name, 'duty', m.duty, 'room', m.room_id) order by m.duty, p.full_name), '[]') from public.ct_members m left join public.profiles p on p.id = m.user_id where m.round_id = p_round) else '[]' end);
end $$;

-- ===== جدول الامتحانات =====
create or replace function public.ct_comps(p_round uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, '{}', true, false); begin
  return (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'max', c.max, 'subject', b.name, 'grade', b.grade, 'track', b.track) order by b.grade, b.ord, c.ord), '[]')
    from public.gb_comps c join public.gb_subjects b on b.id = c.subject_id where c.term_id = r.term_id and cardinality(c.units) = 0
      and not exists (select 1 from public.ct_exams x where x.comp_id = c.id) and not exists (select 1 from public.gb_marks m where m.comp_id = c.id)
      and not exists (select 1 from public.gb_sheets h where h.comp_id = c.id and h.status <> 'draft')); end $$;

create or replace function public.ct_exam_add(p_round uuid, p_comps uuid[]) returns int language plpgsql security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, '{}', true, true); c record; n int := 0; begin
  for c in select x.id, x.name, x.units, b.name sub, b.grade from public.gb_comps x join public.gb_subjects b on b.id = x.subject_id where x.id = any(p_comps) and x.term_id = r.term_id order by x.id for update of x loop
    if cardinality(c.units) > 0 then raise exception '«%» مربوط بامتحان إلكتروني في المنصة. الحل: افصله في سجل الدرجات أولاً', c.sub || ' / ' || c.name; end if;
    if exists (select 1 from public.gb_marks where comp_id = c.id) or exists (select 1 from public.gb_sheets where comp_id = c.id and status <> 'draft') then raise exception 'رُصدت درجات في «%» من قبل، فلا يدخل الكنترول. الحل: أضف بنداً آخر للامتحان', c.sub || ' / ' || c.name; end if;
    if exists (select 1 from public.ct_exams where comp_id = c.id) then continue; end if;
    insert into public.ct_exams(round_id, comp_id) values (p_round, c.id); n := n + 1;
    insert into public.ct_log(round_id, event, new, by_user) values (p_round, 'schedule', 'إضافة: ' || c.grade || ' / ' || c.sub || ' / ' || c.name, auth.uid());
  end loop;
  return n; end $$;

create or replace function public.ct_exam_save(p_exam uuid, p_day date, p_start time, p_mins int) returns void language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; b record; k record; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, '{}', true, true);
  perform 1 from public.ct_rounds where id = r.id for update; select * into x from public.ct_exams where id = p_exam for update;
  if exists (select 1 from public.ct_room_done where exam_id = p_exam) then raise exception 'اعتُمد حضور في هذا الامتحان، فلا يتغير موعده. الحل: أبقه كما هو'; end if;
  if p_day is null or p_start is null or p_mins is null or p_mins not between 10 and 600 then raise exception 'اكتب اليوم والوقت والمدة (من 10 إلى 600 دقيقة)'; end if;
  if p_start + make_interval(mins => p_mins) <= p_start then raise exception 'ينتهي الامتحان بعد منتصف الليل. الحل: صحّح الوقت أو المدة'; end if;
  if p_day not between current_date - 400 and current_date + 800 then raise exception 'التاريخ غير منطقي. الحل: راجع السنة'; end if;
  select s.* into b from public.gb_comps c join public.gb_subjects s on s.id = c.subject_id where c.id = x.comp_id;
  select s.name into k from public.ct_exams z join public.gb_comps c on c.id = z.comp_id join public.gb_subjects s on s.id = c.subject_id
    where z.round_id = r.id and z.id <> p_exam and z.day = p_day and s.grade = b.grade and (s.track = '' or b.track = '' or s.track = b.track)
      and (z.start_at, z.start_at + make_interval(mins => z.mins)) overlaps (p_start, p_start + make_interval(mins => p_mins)) limit 1;
  if k.name is not null then raise exception 'يتعارض مع امتحان «%» للصف نفسه في الوقت ذاته. الحل: غيّر اليوم أو الوقت', k.name; end if;
  update public.ct_exams set day = p_day, start_at = p_start, mins = p_mins where id = p_exam;
  insert into public.ct_log(round_id, exam_id, event, old, new, by_user) values (r.id, p_exam, 'schedule', concat_ws(' ', x.day, x.start_at, x.mins), concat_ws(' ', p_day, p_start, p_mins), auth.uid()); end $$;

create or replace function public.ct_exam_del(p_exam uuid) returns void language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; begin
  select * into x from public.ct_exams where id = p_exam; if x.id is null then return; end if; r := public.ct_need(x.round_id, '{}', true, true);
  select * into x from public.ct_exams where id = p_exam for update;
  if exists (select 1 from public.ct_attend where exam_id = p_exam) or exists (select 1 from public.ct_codes where exam_id = p_exam) or exists (select 1 from public.ct_moves where exam_id = p_exam) or x.posted_at is not null then raise exception 'بدأ العمل في هذا الامتحان (حضور أو أرقام أوراق)، فلا يُحذف. الحل: أكمله، أو ألغِ أرقام أوراقه إن لم يبدأ الحضور'; end if;
  insert into public.ct_log(round_id, event, old, by_user) select r.id, 'schedule', 'حذف: ' || b.grade || ' / ' || b.name || ' / ' || c.name, auth.uid() from public.gb_comps c join public.gb_subjects b on b.id = c.subject_id where c.id = x.comp_id;
  delete from public.ct_exams where id = p_exam; end $$;

-- ===== اللجان والفريق =====
create or replace function public.ct_room_save(p_round uuid, p_id uuid, p jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, '{}', true, true); i uuid; n int := nullif(p->>'no','')::int; cp int := nullif(p->>'cap','')::int; begin
  if n is null or n not between 1 and 999 or cp is null or cp not between 1 and 1000 then raise exception 'اكتب رقم اللجنة وسعتها. الحل: أرقام صحيحة موجبة'; end if;
  if length(coalesce(p->>'place','')) > 80 or length(coalesce(p->>'staff','')) > 300 then raise exception 'النص أطول من المسموح. الحل: اختصره'; end if;
  if exists (select 1 from public.ct_rooms where round_id = p_round and no = n and id is distinct from p_id) then raise exception 'رقم اللجنة % مستخدم. الحل: اختر رقماً آخر', n; end if;
  if p_id is null then insert into public.ct_rooms(round_id, no, place, cap, staff) values (p_round, n, btrim(coalesce(p->>'place','')), cp, btrim(coalesce(p->>'staff',''))) returning id into i; return i; end if;
  if cp < (select count(*) from public.ct_seats where room_id = p_id) then raise exception 'في اللجنة طلاب أكثر من السعة الجديدة. الحل: انقل بعضهم أولاً'; end if;
  update public.ct_rooms set no = n, place = btrim(coalesce(p->>'place','')), cap = cp, staff = btrim(coalesce(p->>'staff','')) where id = p_id and round_id = p_round;
  if not found then raise exception 'اللجنة غير موجودة. الحل: حدّث الصفحة'; end if; return p_id; end $$;
create or replace function public.ct_room_del(p_room uuid) returns void language plpgsql security definer set search_path = public as $$
declare z public.ct_rooms; r public.ct_rounds; begin
  select * into z from public.ct_rooms where id = p_room; if z.id is null then return; end if; r := public.ct_need(z.round_id, '{}', true, true);
  if exists (select 1 from public.ct_seats where room_id = p_room) or exists (select 1 from public.ct_room_done where room_id = p_room) then raise exception 'في اللجنة % طلاب. الحل: انقلهم أو أعد التوزيع أولاً', z.no; end if;
  delete from public.ct_members where room_id = p_room; delete from public.ct_rooms where id = p_room; end $$;

create or replace function public.ct_people(p_round uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, '{}', true, false); begin
  return (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.full_name, 'roles', z.roles) order by p.full_name), '[]') from (select user_id, jsonb_agg(role) roles from public.org_roles where org_id = r.org_id and active group by 1) z join public.profiles p on p.id = z.user_id and (p.approved or p.role = 'admin')); end $$;

create or replace function public.ct_member(p_round uuid, p_user uuid, p_duty text, p_room uuid, p_on boolean) returns void language plpgsql security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, '{}', true, true); begin
  perform 1 from public.ct_rounds where id = p_round for update;
  if p_duty is null or p_duty not in ('head','secret','entry','room') then raise exception 'مهمة غير معروفة. الحل: اخترها من القائمة'; end if;
  if not p_on then delete from public.ct_members where round_id = p_round and user_id = p_user and duty = p_duty and room_id is not distinct from p_room;
  else
    if not exists (select 1 from public.org_roles o join public.profiles p on p.id = o.user_id where o.org_id = r.org_id and o.user_id = p_user and o.active and (p.approved or p.role = 'admin')) then raise exception 'هذا المستخدم ليس له دور نشط في الجهة. الحل: يضيفه مدير المنصة إلى الجهة أولاً'; end if;
    if (p_duty = 'room') <> (p_room is not null) or (p_room is not null and not exists (select 1 from public.ct_rooms where id = p_room and round_id = p_round)) then raise exception 'اختر اللجنة التي يسجل حضورها'; end if;
    -- الفصل بين معرفة صاحب الورقة ورصد درجتها، ولو تغيّرت المهمة لاحقاً
    if r.secret and p_duty in ('head','secret') and (exists (select 1 from public.ct_members where round_id = p_round and user_id = p_user and duty = 'entry') or exists (select 1 from public.ct_marks m join public.ct_exams e on e.id = m.exam_id where e.round_id = p_round and m.by_user = p_user)) then
      raise exception 'هذا المستخدم راصد درجات في الدورة، فلا يطّلع على الأرقام السرية. الحل: اختر شخصاً آخر'; end if;
    if r.secret and p_duty = 'entry' and (exists (select 1 from public.ct_members where round_id = p_round and user_id = p_user and duty in ('head','secret')) or exists (select 1 from public.ct_log where round_id = p_round and by_user = p_user and event in ('key','codes'))) then
      raise exception 'هذا المستخدم يعرف الأرقام السرية في الدورة، فلا يرصد درجاتها. الحل: اختر شخصاً آخر'; end if;
    insert into public.ct_members(round_id, user_id, duty, room_id, added_by) values (p_round, p_user, p_duty, p_room, auth.uid()) on conflict do nothing;
  end if;
  insert into public.ct_log(round_id, event, new, by_user) values (p_round, 'team', format('%s: %s %s', case when p_on then 'إضافة' else 'إزالة' end, (select full_name from public.profiles where id = p_user), p_duty), auth.uid()); end $$;

-- ===== أرقام الجلوس وتوزيع اللجان =====
-- p: {start, order: class|name|mix, only_new}
create or replace function public.ct_seats_make(p_round uuid, p jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, '{}', true, true); st int := coalesce(nullif(p->>'start','')::int, 1001); od text := coalesce(p->>'order','class'); nw boolean := coalesce((p->>'only_new')::boolean, false); n int; free int; mx int; begin
  perform 1 from public.ct_rounds where id = p_round for update;
  if od not in ('class','name','mix') then raise exception 'ترتيب غير معروف. الحل: اختره من القائمة'; end if;
  if st not between 1 and 9000000 then raise exception 'رقم البداية غير صالح. الحل: اكتب رقماً موجباً'; end if;
  if not nw then
    if exists (select 1 from public.ct_attend a join public.ct_exams e on e.id = a.exam_id where e.round_id = p_round) or exists (select 1 from public.ct_codes c join public.ct_exams e on e.id = c.exam_id where e.round_id = p_round) then raise exception 'بدأ الحضور أو صدرت أرقام الأوراق، فلا يُعاد التوزيع كله. الحل: استخدم «إضافة الطلاب الجدد فقط»'; end if;
    delete from public.ct_seats where round_id = p_round;
  end if;
  create temp table _s on commit drop as select distinct t.student_id from public.ct_exams x cross join lateral public.ct_sitters(x.id) t where x.round_id = p_round and t.seat_no is null;
  select count(*) into n from _s;
  select coalesce(sum(greatest(z.cap - (select count(*) from public.ct_seats s where s.room_id = z.id), 0)), 0) into free from public.ct_rooms z where z.round_id = p_round;
  if n = 0 then drop table _s; return jsonb_build_object('n', 0); end if;
  if n > free then raise exception 'عدد الطلاب % والمقاعد المتاحة %. الحل: أضف لجنة أو زد السعة', n, free; end if;
  select case when nw and count(*) > 0 then max(seat_no) + 1 else greatest(st, coalesce(max(seat_no), 0) + 1) end into mx from public.ct_seats where round_id = p_round;
  insert into public.ct_seats(round_id, student_id, seat_no, room_id)
    with q as (select _s.student_id, e.grade, e.section, s.full_name, row_number() over (partition by e.grade order by e.section, s.full_name, s.id) g
        from _s join public.students s on s.id = _s.student_id join public.gb_enroll e on e.student_id = s.id and e.year_id = (select year_id from public.gb_terms where id = r.term_id)),
      o as (select student_id, row_number() over (order by case when od = 'mix' then g end, case when od = 'class' then grade end, case when od = 'class' then section end, full_name, grade, student_id) k from q),
      v as (select z.id, row_number() over (order by z.no, i) k from public.ct_rooms z cross join lateral generate_series(1, greatest(z.cap - (select count(*) from public.ct_seats s where s.room_id = z.id), 0)::int) i where z.round_id = p_round)
    select p_round, o.student_id, mx + o.k - 1, v.id from o join v using (k);
  drop table _s;
  insert into public.ct_log(round_id, event, new, by_user) values (p_round, 'seats', format('توزيع %s طالباً، البداية %s', n, mx), auth.uid());
  return jsonb_build_object('n', n, 'start', mx); end $$;

create or replace function public.ct_seat_move(p_round uuid, p_student uuid, p_room uuid) returns void language plpgsql security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, '{}', true, true); s public.ct_seats; z public.ct_rooms; begin
  select * into z from public.ct_rooms where id = p_room and round_id = p_round for update; select * into s from public.ct_seats where round_id = p_round and student_id = p_student for update;
  if z.id is null or s.student_id is null then raise exception 'الطالب أو اللجنة غير موجود. الحل: حدّث الصفحة'; end if;
  if s.room_id = p_room then return; end if;
  if (select count(*) from public.ct_seats where room_id = p_room) >= z.cap then raise exception 'اللجنة % ممتلئة. الحل: زد سعتها أو اختر لجنة أخرى', z.no; end if;
  if exists (select 1 from public.ct_room_done d join public.ct_exams e on e.id = d.exam_id cross join lateral public.ct_sitters(e.id) t where e.round_id = p_round and t.student_id = p_student and d.room_id in (s.room_id, p_room)) then raise exception 'اعتُمد حضور إحدى اللجنتين في امتحان لهذا الطالب، فلا يُنقل. الحل: أبقه في لجنته'; end if;
  update public.ct_seats set room_id = p_room where round_id = p_round and student_id = p_student;
  insert into public.ct_log(round_id, student_id, event, old, new, by_user) values (p_round, p_student, 'seats', (select 'لجنة ' || no from public.ct_rooms where id = s.room_id), 'لجنة ' || z.no, auth.uid()); end $$;

create or replace function public.ct_seat_list(p_round uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, array['head','secret','room'], true, false); al boolean := public.ct_can(p_round, array['head','secret'], true); begin
  return (select coalesce(jsonb_agg(jsonb_build_object('id', s.student_id, 'seat', s.seat_no, 'room', s.room_id, 'name', st.full_name, 'no', st.student_no, 'grade', e.grade, 'section', e.section, 'track', e.track) order by s.seat_no), '[]')
    from public.ct_seats s join public.students st on st.id = s.student_id left join public.gb_enroll e on e.student_id = s.student_id and e.year_id = (select year_id from public.gb_terms where id = r.term_id)
    where s.round_id = p_round and (al or s.room_id in (select room_id from public.ct_members where round_id = p_round and user_id = auth.uid() and duty = 'room'))); end $$;

-- ===== الحضور =====
create or replace function public.ct_room_can(p_round uuid, p_room uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.ct_can(p_round, array['head'], true) or (public.ct_can(p_round, array['room'], false) and exists (select 1 from public.ct_members where round_id = p_round and room_id = p_room and user_id = auth.uid() and duty = 'room')) $$;

create or replace function public.ct_att(p_exam uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare rid uuid := public.ct_round_of(p_exam); r public.ct_rounds := public.ct_need(rid, array['head','room'], true, false); begin
  return (select coalesce(jsonb_agg(jsonb_build_object('id', z.id, 'no', z.no, 'place', z.place, 'done', case when d.exam_id is not null then jsonb_build_object('present', d.present, 'papers', d.papers, 'note', d.note, 'at', d.at, 'by', (select full_name from public.profiles where id = d.by_user)) end,
      'rows', (select coalesce(jsonb_agg(jsonb_build_object('id', t.student_id, 'seat', t.seat_no, 'name', s.full_name, 'st', a.status, 'note', a.note) order by t.seat_no), '[]')
        from public.ct_sitters(p_exam) t join public.students s on s.id = t.student_id left join public.ct_attend a on a.exam_id = p_exam and a.student_id = t.student_id where t.room_id = z.id)) order by z.no), '[]')
    from public.ct_rooms z left join public.ct_room_done d on d.exam_id = p_exam and d.room_id = z.id
    where z.round_id = rid and public.ct_room_can(rid, z.id) and exists (select 1 from public.ct_sitters(p_exam) t where t.room_id = z.id)); end $$;

-- p_absent: الغائبون؛ وكل من سواهم حاضر. الاعتماد يتطلب تساوي عدد الأوراق وعدد الحاضرين
create or replace function public.ct_att_save(p_exam uuid, p_room uuid, p_absent uuid[], p_papers int, p_note text) returns int language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; tot int; ab int; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['head','room'], true, true);
  if not public.ct_room_can(r.id, p_room) or not exists (select 1 from public.ct_rooms where id = p_room and round_id = r.id) then raise exception 'هذه اللجنة ليست من مهامك. الحل: اطلب من مدير الامتحانات إضافتها لك'; end if;
  select * into x from public.ct_exams where id = p_exam for update; perform 1 from public.ct_rooms where id = p_room for update;
  if exists (select 1 from public.ct_room_done where exam_id = p_exam and room_id = p_room) then raise exception 'اعتُمد حضور هذه اللجنة من قبل. الحل: يصححه رئيس الكنترول بسبب مكتوب'; end if;
  if x.day is null then raise exception 'لم يُحدَّد موعد الامتحان. الحل: يحدده مدير الامتحانات في الجدول'; end if;
  if x.day > (now() at time zone 'Asia/Aden')::date then raise exception 'لا يُسجَّل الحضور قبل يوم الامتحان (%). الحل: انتظر موعده أو صحّح الجدول', x.day; end if;
  if length(coalesce(p_note,'')) > 500 then raise exception 'النص أطول من المسموح. الحل: اختصره'; end if;
  select count(*), count(*) filter (where t.student_id = any(coalesce(p_absent,'{}'))) into tot, ab from public.ct_sitters(p_exam) t where t.room_id = p_room;
  if tot = 0 then raise exception 'لا طلاب لهذا الامتحان في اللجنة. الحل: حدّث الصفحة'; end if;
  if ab <> (select count(distinct u) from unnest(coalesce(p_absent,'{}')) u) then raise exception 'في قائمة الغياب طالب ليس في اللجنة. الحل: حدّث الصفحة'; end if;
  if p_papers is distinct from tot - ab then raise exception 'عدد الأوراق % وعدد الحاضرين %. الحل: أعد عدّ الأوراق أو راجع الغياب', coalesce(p_papers, 0), tot - ab; end if;
  insert into public.ct_attend(exam_id, student_id, status, by_user) select p_exam, t.student_id, case when t.student_id = any(coalesce(p_absent,'{}')) then 'absent' else 'present' end, auth.uid() from public.ct_sitters(p_exam) t where t.room_id = p_room
    on conflict (exam_id, student_id) do update set status = excluded.status, by_user = excluded.by_user, at = now();
  insert into public.ct_room_done(exam_id, room_id, present, papers, note, by_user) values (p_exam, p_room, tot - ab, p_papers, nullif(btrim(coalesce(p_note,'')),''), auth.uid());
  insert into public.ct_log(round_id, exam_id, event, new, reason, by_user) values (r.id, p_exam, 'attend', format('لجنة %s: حاضر %s، غائب %s', (select no from public.ct_rooms where id = p_room), tot - ab, ab), nullif(btrim(coalesce(p_note,'')),''), auth.uid());
  return tot - ab; end $$;

create or replace function public.ct_att_fix(p_exam uuid, p_student uuid, p_status text, p_reason text) returns void language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; a public.ct_attend; why text := btrim(coalesce(p_reason,'')); rm uuid; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['head'], true, true); select * into x from public.ct_exams where id = p_exam for update;
  if x.posted_at is not null then raise exception 'رُحّلت درجات هذا الامتحان. الحل: يلغي رئيس الكنترول الترحيل أولاً'; end if;
  if p_status is null or p_status not in ('present','absent','excused') then raise exception 'حالة غير معروفة. الحل: اخترها من القائمة'; end if;
  if length(why) not between 3 and 300 then raise exception 'اكتب سبب التصحيح أو رقم العذر'; end if;
  select * into a from public.ct_attend where exam_id = p_exam and student_id = p_student for update;
  select room_id into rm from public.ct_sitters(p_exam) where student_id = p_student;
  if rm is null or not exists (select 1 from public.ct_room_done where exam_id = p_exam and room_id = rm) then raise exception 'لم يُعتمد حضور لجنة الطالب بعد. الحل: اعتمد حضورها أولاً'; end if;
  if a.status = p_status then return; end if;
  -- من أُضيف إلى لجنة بعد اعتماد حضورها لا سطر له، فيُسجَّل هنا
  insert into public.ct_attend(exam_id, student_id, status, note, by_user) values (p_exam, p_student, p_status, why, auth.uid()) on conflict (exam_id, student_id) do update set status = excluded.status, note = excluded.note, by_user = excluded.by_user, at = now();
  if coalesce(a.status, 'absent') = 'present' and p_status <> 'present' or coalesce(a.status, 'absent') <> 'present' and p_status = 'present' then update public.ct_room_done set present = present + case when p_status = 'present' then 1 else -1 end, papers = papers + case when p_status = 'present' then 1 else -1 end where exam_id = p_exam and room_id = rm; end if;
  if p_status <> 'present' then delete from public.ct_marks m using public.ct_codes c where c.exam_id = p_exam and c.student_id = p_student and m.exam_id = p_exam and m.code = c.code; end if;
  insert into public.ct_log(round_id, exam_id, student_id, event, old, new, reason, by_user) values (r.id, p_exam, p_student, 'attend', a.status, p_status, why, auth.uid()); end $$;

-- ===== الأرقام السرية =====
-- الرقم = عدد عشوائي + خانة تحقق تكشف كل خطأ في خانة واحدة، ومعظم حالات تبديل خانتين
create or replace function public.ct_digit(p int) returns int language sql immutable set search_path = public as $$
  select p * 10 + (select (sum(substr(lpad(p::text, 6, '0'), i, 1)::int * (array[7,3,9,7,3,9])[i]) % 10)::int from generate_series(1,6) i) $$;

create or replace function public.ct_codes_make(p_exam uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; n int; lo int; hi int; first_ boolean; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['head','secret'], false, true); select * into x from public.ct_exams where id = p_exam for update;
  if x.posted_at is not null then raise exception 'رُحّلت درجات هذا الامتحان. الحل: يلغي رئيس الكنترول الترحيل أولاً'; end if;
  if exists (select 1 from public.ct_sitters(p_exam) where seat_no is null) then raise exception 'بعض طلاب الامتحان بلا رقم جلوس. الحل: يضيفهم مدير الامتحانات من «اللجان والجلوس»'; end if;
  select count(*) into n from public.ct_sitters(p_exam) t where not exists (select 1 from public.ct_codes c where c.exam_id = p_exam and c.student_id = t.student_id);
  if n = 0 then return jsonb_build_object('n', 0); end if;
  first_ := not exists (select 1 from public.ct_codes where exam_id = p_exam);
  if r.secret then
    select case when n + count(*) <= 3000 then 1000 else 10000 end, case when n + count(*) <= 3000 then 9999 else 99999 end into lo, hi from public.ct_codes where exam_id = p_exam;
    insert into public.ct_codes(exam_id, student_id, code, bundle)
      with s as (select t.student_id, row_number() over (order by gen_random_uuid()) k from public.ct_sitters(p_exam) t where not exists (select 1 from public.ct_codes c where c.exam_id = p_exam and c.student_id = t.student_id)),
        g as (select d, row_number() over (order by gen_random_uuid()) k from (select public.ct_digit(v) d from generate_series(lo, hi) v) z where not exists (select 1 from public.ct_codes c where c.exam_id = p_exam and c.code = z.d))
      select p_exam, s.student_id, g.d, 0 from s join g using (k);
  else insert into public.ct_codes(exam_id, student_id, code, bundle) select p_exam, t.student_id, t.seat_no, 0 from public.ct_sitters(p_exam) t where not exists (select 1 from public.ct_codes c where c.exam_id = p_exam and c.student_id = t.student_id); end if;
  -- الحزم مرتبة بالرقم السري، فلا تدل الحزمة على اللجنة. من يُضاف لاحقاً يدخل حزمة جديدة
  update public.ct_codes c set bundle = z.b from (select student_id, (select coalesce(max(bundle),0) from public.ct_codes where exam_id = p_exam) + ((row_number() over (order by code) - 1) / r.bundle)::int + 1 b from public.ct_codes where exam_id = p_exam and bundle = 0) z
    where c.exam_id = p_exam and c.student_id = z.student_id and c.bundle = 0;
  insert into public.ct_log(round_id, exam_id, event, new, by_user) values (r.id, p_exam, 'codes', format('إصدار %s رقماً%s', n, case when first_ then '' else ' لطلاب أُضيفوا' end), auth.uid());
  return jsonb_build_object('n', n); end $$;

create or replace function public.ct_codes_reset(p_exam uuid, p_reason text) returns void language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['head'], false, true); select * into x from public.ct_exams where id = p_exam for update;
  if length(btrim(coalesce(p_reason,''))) not between 5 and 300 then raise exception 'اكتب سبب إلغاء الأرقام بوضوح'; end if;
  if exists (select 1 from public.ct_passes where exam_id = p_exam) or exists (select 1 from public.ct_moves where exam_id = p_exam) or x.posted_at is not null then raise exception 'بدأ تسليم الأوراق أو رصدها بهذه الأرقام، فلا تُلغى. الحل: أكمل بها'; end if;
  delete from public.ct_codes where exam_id = p_exam;
  insert into public.ct_log(round_id, exam_id, event, new, reason, by_user) values (r.id, p_exam, 'codes', 'إلغاء الأرقام', btrim(p_reason), auth.uid()); end $$;

-- مفتاح الأرقام: لرئيس الكنترول ومسؤول السري فقط، وكل اطلاع يُسجَّل
create or replace function public.ct_key(p_exam uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare rid uuid := public.ct_round_of(p_exam); r public.ct_rounds := public.ct_need(rid, array['head','secret'], false, false); begin
  insert into public.ct_log(round_id, exam_id, event, new, by_user) values (rid, p_exam, 'key', 'اطلاع على مفتاح الأرقام', auth.uid());
  return (select coalesce(jsonb_agg(jsonb_build_object('code', c.code, 'bundle', c.bundle, 'seat', s.seat_no, 'room', z.no, 'name', st.full_name, 'st', a.status) order by z.no, s.seat_no), '[]')
    from public.ct_codes c join public.students st on st.id = c.student_id left join public.ct_seats s on s.round_id = rid and s.student_id = c.student_id left join public.ct_rooms z on z.id = s.room_id left join public.ct_attend a on a.exam_id = p_exam and a.student_id = c.student_id where c.exam_id = p_exam); end $$;

-- ===== الرصد المزدوج =====
-- أوراق الحزمة: أرقام الحاضرين وحدهم
create or replace function public.ct_papers(p_exam uuid) returns table(code int, bundle int) language sql stable security definer set search_path = public as $$
  select c.code, c.bundle from public.ct_codes c join public.ct_sitters(p_exam) t on t.student_id = c.student_id join public.ct_attend a on a.exam_id = p_exam and a.student_id = c.student_id and a.status = 'present' where c.exam_id = p_exam $$;
create or replace function public.ct_ready(p_exam uuid) returns text language sql stable security definer set search_path = public as $$
  select case when not exists (select 1 from public.ct_sitters(p_exam)) then 'لا طلاب لهذا الامتحان'
    when exists (select 1 from public.ct_sitters(p_exam) t where t.seat_no is null) then 'طلاب بلا رقم جلوس'
    when exists (select 1 from public.ct_sitters(p_exam) t where not exists (select 1 from public.ct_room_done d where d.exam_id = p_exam and d.room_id = t.room_id) or not exists (select 1 from public.ct_attend a where a.exam_id = p_exam and a.student_id = t.student_id)) then 'حضور اللجان لم يكتمل'
    when exists (select 1 from public.ct_sitters(p_exam) t where not exists (select 1 from public.ct_codes c where c.exam_id = p_exam and c.student_id = t.student_id)) then 'أرقام الأوراق لم تصدر' end $$;

create or replace function public.ct_entries(p_round uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, array['entry'], false, false); begin
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'subject', b.name, 'grade', b.grade, 'comp', c.name, 'max', c.max, 'day', x.day, 'wait', public.ct_ready(x.id),
      'bundles', case when public.ct_ready(x.id) is null then (select coalesce(jsonb_agg(jsonb_build_object('b', q.bundle, 'n', q.n, 'mine', mp.pass, 'done', mp.done_at is not null, 'other', op.pass is not null,
          'free', mp.pass is null and (select count(*) from public.ct_passes z where z.exam_id = x.id and z.bundle = q.bundle) < 2,
          'bad', case when mp.done_at is not null and op.done_at is not null then (select count(*) from public.ct_papers(x.id) pp left join public.ct_marks m on m.exam_id = x.id and m.code = pp.code and m.pass = mp.pass left join public.ct_marks o on o.exam_id = x.id and o.code = pp.code and o.pass = op.pass where pp.bundle = q.bundle and (m.mark is null or o.mark is null or m.mark <> o.mark)) else 0 end) order by q.bundle), '[]')
        from (select bundle, count(*) n from public.ct_papers(x.id) group by 1) q left join public.ct_passes mp on mp.exam_id = x.id and mp.bundle = q.bundle and mp.user_id = auth.uid()
        left join public.ct_passes op on op.exam_id = x.id and op.bundle = q.bundle and op.user_id <> auth.uid() and mp.pass is not null) else '[]' end) order by x.day, x.start_at), '[]')
    from public.ct_exams x join public.gb_comps c on c.id = x.comp_id join public.gb_subjects b on b.id = c.subject_id where x.round_id = p_round and x.posted_at is null and x.day is not null); end $$;

create or replace function public.ct_entry(p_exam uuid, p_bundle int) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare rid uuid := public.ct_round_of(p_exam); r public.ct_rounds := public.ct_need(rid, array['entry'], false, false); me public.ct_passes; ot public.ct_passes; both_ boolean; w text := public.ct_ready(p_exam); begin
  if w is not null then raise exception 'لا يبدأ الرصد الآن: %. الحل: يكمله فريق الكنترول أولاً', w; end if;
  select * into me from public.ct_passes where exam_id = p_exam and bundle = p_bundle and user_id = auth.uid(); select * into ot from public.ct_passes where exam_id = p_exam and bundle = p_bundle and user_id <> auth.uid() order by pass limit 1;
  if me.pass is null and (select count(*) from public.ct_passes where exam_id = p_exam and bundle = p_bundle) >= 2 then raise exception 'رصد هذه الحزمة راصدان غيرك. الحل: اختر حزمة أخرى'; end if;
  both_ := me.done_at is not null and ot.done_at is not null;
  return (select jsonb_build_object('subject', b.name, 'grade', b.grade, 'comp', c.name, 'max', c.max, 'step', y.step, 'secret', r.secret, 'done', me.done_at is not null, 'both', both_, 'closed', r.status = 'closed' or x.posted_at is not null,
      'rows', (select coalesce(jsonb_agg(jsonb_build_object('code', pp.code, 'v', trim_scale(m.mark), 'bad', both_ and (m.mark is null or o.mark is null or m.mark <> o.mark)) order by pp.code), '[]')
        from public.ct_papers(p_exam) pp left join public.ct_marks m on m.exam_id = p_exam and m.code = pp.code and m.pass = me.pass left join public.ct_marks o on o.exam_id = p_exam and o.code = pp.code and o.pass = ot.pass where pp.bundle = p_bundle))
    from public.ct_exams x join public.gb_comps c on c.id = x.comp_id join public.gb_subjects b on b.id = c.subject_id join public.gb_years y on y.id = b.year_id where x.id = p_exam); end $$;

-- p_rows: [{code, v}] ؛ p_done: اكتمل الرصد. بعد الاكتمال لا يتعدّل إلا ما اختلف فيه الراصدان أو طُلبت مراجعته
create or replace function public.ct_entry_save(p_exam uuid, p_bundle int, p_rows jsonb, p_done boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; me public.ct_passes; ot public.ct_passes; q record; mx numeric; stp numeric; cur numeric; oth numeric; w text; n int := 0; miss int; bad int := 0; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['entry'], false, true); select * into x from public.ct_exams where id = p_exam for update;
  if x.posted_at is not null then raise exception 'رُحّلت درجات هذا الامتحان، فلا يقبل الرصد. الحل: يلغي رئيس الكنترول الترحيل أولاً'; end if;
  if r.secret and exists (select 1 from public.ct_log where round_id = r.id and by_user = auth.uid() and event in ('key','codes')) then raise exception 'اطّلعت على الأرقام السرية في هذه الدورة، فلا ترصد درجاتها. الحل: يرصدها زميل آخر'; end if;
  w := public.ct_ready(p_exam); if w is not null then raise exception 'لا يبدأ الرصد الآن: %. الحل: يكمله فريق الكنترول أولاً', w; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 1000 then raise exception 'بيانات الرصد غير صالحة. الحل: أعد فتح الحزمة'; end if;
  if not exists (select 1 from public.ct_papers(p_exam) where bundle = p_bundle) then raise exception 'الحزمة غير موجودة. الحل: حدّث الصفحة'; end if;
  select c.max, y.step into mx, stp from public.gb_comps c join public.gb_subjects b on b.id = c.subject_id join public.gb_years y on y.id = b.year_id where c.id = x.comp_id;
  select * into me from public.ct_passes where exam_id = p_exam and bundle = p_bundle and user_id = auth.uid();
  if me.pass is null then
    select g into me.pass from generate_series(1,2) g where not exists (select 1 from public.ct_passes where exam_id = p_exam and bundle = p_bundle and pass = g) order by g limit 1;
    if me.pass is null then raise exception 'رصد هذه الحزمة راصدان غيرك. الحل: اختر حزمة أخرى'; end if;
    insert into public.ct_passes(exam_id, bundle, pass, user_id) values (p_exam, p_bundle, me.pass, auth.uid());
  end if;
  select * into ot from public.ct_passes where exam_id = p_exam and bundle = p_bundle and pass <> me.pass;
  for q in select (z->>'code')::int code, nullif(z->>'v','')::numeric v from jsonb_array_elements(p_rows) z loop
    if not exists (select 1 from public.ct_papers(p_exam) pp where pp.bundle = p_bundle and pp.code = q.code) then raise exception 'الرقم % ليس في هذه الحزمة. الحل: راجع الرقم على الورقة', q.code; end if;
    if q.v is not null and not (q.v >= 0 and q.v <= mx) then raise exception 'درجة الرقم % هي %، والمسموح من 0 إلى %. الحل: صحّح الدرجة', q.code, trim_scale(q.v), trim_scale(mx); end if;
    if q.v is not null and mod(q.v, stp) <> 0 then raise exception 'درجة الرقم % (%) لا تقبل هذا الكسر. الحل: استخدم مضاعفات %', q.code, trim_scale(q.v), trim_scale(stp); end if;
    cur := null; oth := null; select mark into cur from public.ct_marks where exam_id = p_exam and code = q.code and pass = me.pass; select mark into oth from public.ct_marks where exam_id = p_exam and code = q.code and pass <> me.pass;
    if cur is not distinct from q.v then continue; end if;
    if me.done_at is not null then
      if q.v is null then raise exception 'لا تُمسح درجة بعد إنهاء الرصد. الحل: اكتب الدرجة الصحيحة للرقم %', q.code; end if;
      if cur is not null and (ot.done_at is null or cur is not distinct from oth) then raise exception 'أنهيت رصد هذه الحزمة، والرقم % مقفل. الحل: يطلب رئيس الكنترول مراجعته إن لزم', q.code; end if;
      insert into public.ct_log(round_id, exam_id, bundle, event, old, new, by_user) values (r.id, p_exam, p_bundle, 'recheck', format('رقم %s: %s', q.code, coalesce(trim_scale(cur)::text,'—')), format('رقم %s: %s', q.code, trim_scale(q.v)), auth.uid());
    end if;
    if q.v is null then delete from public.ct_marks where exam_id = p_exam and code = q.code and pass = me.pass;
    else insert into public.ct_marks(exam_id, code, pass, mark, by_user) values (p_exam, q.code, me.pass, q.v, auth.uid()) on conflict (exam_id, code, pass) do update set mark = excluded.mark, by_user = excluded.by_user, at = now(); end if;
    n := n + 1;
  end loop;
  if p_done and me.done_at is null then
    select count(*) into miss from public.ct_papers(p_exam) pp where pp.bundle = p_bundle and not exists (select 1 from public.ct_marks m where m.exam_id = p_exam and m.code = pp.code and m.pass = me.pass);
    if miss > 0 then raise exception 'بقيت % ورقة بلا درجة. الحل: أكملها ثم أنهِ الرصد', miss; end if;
    update public.ct_passes set done_at = now() where exam_id = p_exam and bundle = p_bundle and pass = me.pass; me.done_at := now();
    insert into public.ct_log(round_id, exam_id, bundle, event, new, by_user) values (r.id, p_exam, p_bundle, 'entry', 'إنهاء الرصد ' || me.pass, auth.uid());
  end if;
  if me.done_at is not null and ot.done_at is not null then select count(*) into bad from public.ct_papers(p_exam) pp left join public.ct_marks a on a.exam_id = p_exam and a.code = pp.code and a.pass = 1 left join public.ct_marks b on b.exam_id = p_exam and b.code = pp.code and b.pass = 2 where pp.bundle = p_bundle and (a.mark is null or b.mark is null or a.mark <> b.mark); end if;
  return jsonb_build_object('saved', n, 'bad', bad, 'both', me.done_at is not null and ot.done_at is not null); end $$;

-- ===== المتابعة والتسليم والترحيل =====
create or replace function public.ct_watch(p_round uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, array['head','secret'], true, false); begin
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'subject', b.name, 'grade', b.grade, 'comp', c.name, 'day', x.day, 'posted', x.posted_at, 'wait', public.ct_ready(x.id),
      'n', (select count(*) from public.ct_sitters(x.id)), 'codes', (select count(*) from public.ct_codes z where z.exam_id = x.id),
      'rooms', (select count(distinct t.room_id) from public.ct_sitters(x.id) t), 'rooms_done', (select count(*) from public.ct_room_done d where d.exam_id = x.id),
      'st', (select jsonb_build_object('present', count(*) filter (where a.status = 'present'), 'absent', count(*) filter (where a.status = 'absent'), 'excused', count(*) filter (where a.status = 'excused')) from public.ct_attend a join public.ct_sitters(x.id) t on t.student_id = a.student_id where a.exam_id = x.id),
      'sheets', (select coalesce(jsonb_object_agg(h.section, h.status), '{}') from public.gb_sheets h where h.comp_id = x.comp_id),
      'notes', (select coalesce(jsonb_agg(jsonb_build_object('no', z.no, 't', d.note) order by z.no), '[]') from public.ct_room_done d join public.ct_rooms z on z.id = d.room_id where d.exam_id = x.id and d.note is not null),
      'bundles', (select coalesce(jsonb_agg(jsonb_build_object('b', q.bundle, 'n', q.n,
          'p1', (select jsonb_build_object('by', pr.full_name, 'done', z.done_at is not null) from public.ct_passes z left join public.profiles pr on pr.id = z.user_id where z.exam_id = x.id and z.bundle = q.bundle and z.pass = 1),
          'p2', (select jsonb_build_object('by', pr.full_name, 'done', z.done_at is not null) from public.ct_passes z left join public.profiles pr on pr.id = z.user_id where z.exam_id = x.id and z.bundle = q.bundle and z.pass = 2),
          'bad', case when (select count(*) from public.ct_passes z where z.exam_id = x.id and z.bundle = q.bundle and z.done_at is not null) = 2 then (select coalesce(jsonb_agg(pp.code order by pp.code), '[]') from public.ct_papers(x.id) pp left join public.ct_marks m1 on m1.exam_id = x.id and m1.code = pp.code and m1.pass = 1 left join public.ct_marks m2 on m2.exam_id = x.id and m2.code = pp.code and m2.pass = 2 where pp.bundle = q.bundle and (m1.mark is null or m2.mark is null or m1.mark <> m2.mark)) else '[]' end,
          'mv', (select jsonb_build_object('e', v.event, 'p', v.person, 'c', v.cnt, 'at', v.at, 'note', v.note) from public.ct_moves v where v.exam_id = x.id and v.bundle = q.bundle order by v.id desc limit 1)) order by q.bundle), '[]')
        from (select bundle, count(*) n from public.ct_papers(x.id) group by 1) q)) order by x.day nulls last, x.start_at, b.grade, b.ord), '[]')
    from public.ct_exams x join public.gb_comps c on c.id = x.comp_id join public.gb_subjects b on b.id = c.subject_id where x.round_id = p_round); end $$;

create or replace function public.ct_move(p_exam uuid, p_bundle int, p_event text, p_person text, p_count int, p_note text) returns void language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; n int; l text; pn text := btrim(coalesce(p_person,'')); w text; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['head','secret'], false, true); perform 1 from public.ct_exams where id = p_exam for update;
  w := public.ct_ready(p_exam); if w is not null then raise exception 'لا تُسلَّم الحزم الآن: %. الحل: أكمله أولاً', w; end if;
  if p_event is null or p_event not in ('out','in','store') then raise exception 'حركة غير معروفة. الحل: اخترها من القائمة'; end if;
  if length(pn) not between 2 and 100 or length(coalesce(p_note,'')) > 300 then raise exception 'اكتب اسم المستلم أو مكان الحفظ'; end if;
  select count(*) into n from public.ct_papers(p_exam) where bundle = p_bundle; if n = 0 then raise exception 'الحزمة غير موجودة. الحل: حدّث الصفحة'; end if;
  select event into l from public.ct_moves where exam_id = p_exam and bundle = p_bundle order by id desc limit 1;
  if p_event = 'out' and l is not distinct from 'out' then raise exception 'الحزمة عند مصحح الآن. الحل: سجّل استلامها منه أولاً'; end if;
  if p_event = 'in' and l is distinct from 'out' then raise exception 'لم تُسلَّم الحزمة لأحد حتى تُستلم. الحل: سجّل تسليمها أولاً'; end if;
  if p_event = 'store' and l is not distinct from 'out' then raise exception 'الحزمة عند مصحح الآن. الحل: سجّل استلامها منه أولاً'; end if;
  if p_count is distinct from n then raise exception 'عدد الأوراق % والمفترض %. الحل: أعد العدّ', coalesce(p_count,0), n; end if;
  insert into public.ct_moves(exam_id, bundle, event, person, cnt, note, by_user) values (p_exam, p_bundle, p_event, pn, n, nullif(btrim(coalesce(p_note,'')),''), auth.uid());
  insert into public.ct_log(round_id, exam_id, bundle, event, new, reason, by_user) values (r.id, p_exam, p_bundle, 'move', p_event || ': ' || pn || ' (' || n || ')', nullif(btrim(coalesce(p_note,'')),''), auth.uid()); end $$;

-- رئيس الكنترول لا يكتب درجة أبداً: يطلب إعادة رصد رقم من الراصدين، أو يفرغ رصداً ليعيده غيره
create or replace function public.ct_recheck(p_exam uuid, p_code int, p_reason text) returns void language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; b int; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['head'], false, true); select * into x from public.ct_exams where id = p_exam for update;
  if x.posted_at is not null then raise exception 'رُحّلت درجات هذا الامتحان. الحل: ألغِ الترحيل أولاً'; end if;
  if length(btrim(coalesce(p_reason,''))) not between 5 and 300 then raise exception 'اكتب سبب المراجعة بوضوح'; end if;
  select bundle into b from public.ct_papers(p_exam) where code = p_code; if b is null then raise exception 'الرقم % ليس لورقة حاضر في هذا الامتحان. الحل: راجع الرقم', p_code; end if;
  if (select count(*) from public.ct_passes where exam_id = p_exam and bundle = b and done_at is not null) < 2 then raise exception 'لم يكتمل رصد الحزمة % بعد. الحل: انتظر اكتمال الرصدين', b; end if;
  insert into public.ct_log(round_id, exam_id, bundle, event, old, new, reason, by_user) values (r.id, p_exam, b, 'recheck', (select string_agg(trim_scale(mark)::text, ' / ' order by pass) from public.ct_marks where exam_id = p_exam and code = p_code), 'طلب مراجعة الرقم ' || p_code, btrim(p_reason), auth.uid());
  delete from public.ct_marks where exam_id = p_exam and code = p_code; end $$;
create or replace function public.ct_pass_reset(p_exam uuid, p_bundle int, p_pass int, p_reason text) returns void language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['head'], false, true); select * into x from public.ct_exams where id = p_exam for update;
  if x.posted_at is not null then raise exception 'رُحّلت درجات هذا الامتحان. الحل: ألغِ الترحيل أولاً'; end if;
  if length(btrim(coalesce(p_reason,''))) not between 5 and 300 then raise exception 'اكتب سبب إلغاء الرصد بوضوح'; end if;
  insert into public.ct_log(round_id, exam_id, bundle, event, old, reason, by_user) select r.id, p_exam, p_bundle, 'reset', format('إلغاء الرصد %s للراصد %s', p_pass, p.full_name), btrim(p_reason), auth.uid() from public.ct_passes z left join public.profiles p on p.id = z.user_id where z.exam_id = p_exam and z.bundle = p_bundle and z.pass = p_pass;
  if not found then raise exception 'لا رصد لإلغائه. الحل: حدّث الصفحة'; end if;
  delete from public.ct_marks m using public.ct_codes c where m.exam_id = p_exam and m.pass = p_pass and c.exam_id = p_exam and c.code = m.code and c.bundle = p_bundle;
  delete from public.ct_passes where exam_id = p_exam and bundle = p_bundle and pass = p_pass; end $$;

create or replace function public.ct_post(p_exam uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; w text; n int; ch int; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['head'], false, true);
  perform 1 from public.gb_comps where id = x.comp_id for no key update; select * into x from public.ct_exams where id = p_exam for update;
  if x.posted_at is not null then raise exception 'رُحّلت درجات هذا الامتحان من قبل. الحل: حدّث الصفحة'; end if;
  w := public.ct_ready(p_exam); if w is not null then raise exception 'لا يمكن الترحيل: %. الحل: أكمله أولاً', w; end if;
  select count(*) into n from (select distinct bundle from public.ct_papers(p_exam)) b where (select count(*) from public.ct_passes z where z.exam_id = p_exam and z.bundle = b.bundle and z.done_at is not null) < 2;
  if n > 0 then raise exception 'بقيت % حزمة لم يكتمل رصدها المزدوج. الحل: أكمل الرصدين', n; end if;
  select count(*) into n from public.ct_papers(p_exam) pp left join public.ct_marks a on a.exam_id = p_exam and a.code = pp.code and a.pass = 1 left join public.ct_marks b on b.exam_id = p_exam and b.code = pp.code and b.pass = 2 where a.mark is null or b.mark is null or a.mark <> b.mark;
  if n > 0 then raise exception 'اختلف الراصدان في % ورقة. الحل: يراجعها الراصدان على الأوراق حتى تتطابق', n; end if;
  insert into public.gb_sheets(comp_id, section) select distinct x.comp_id, t.section from public.ct_sitters(p_exam) t on conflict do nothing;
  perform 1 from public.gb_sheets where comp_id = x.comp_id order by section for update;
  if exists (select 1 from public.gb_sheets where comp_id = x.comp_id and status <> 'draft') then raise exception 'كشف هذه المادة في سجل الدرجات مُرسل أو معتمد. الحل: يُعاد الكشف أو يُفتح هناك أولاً'; end if;
  perform set_config('ct.post', x.comp_id::text, true);
  create temp table _p on commit drop as select t.student_id, t.section, a.status, m.mark, o.mark om, o.flag of_ from public.ct_sitters(p_exam) t join public.ct_attend a on a.exam_id = p_exam and a.student_id = t.student_id
    left join public.ct_codes c on c.exam_id = p_exam and c.student_id = t.student_id left join public.ct_marks m on m.exam_id = p_exam and m.code = c.code and m.pass = 1 and a.status = 'present' left join public.gb_marks o on o.comp_id = x.comp_id and o.student_id = t.student_id;
  insert into public.gb_log(org_id, comp_id, student_id, section, event, old, new, source, reason, by_user)
    select r.org_id, x.comp_id, student_id, section, 'mark', coalesce(trim_scale(om)::text, of_), coalesce(trim_scale(mark)::text, status), 'control', 'من الكنترول: ' || r.name, auth.uid() from _p where coalesce(trim_scale(om)::text, of_) is distinct from coalesce(trim_scale(mark)::text, status);
  get diagnostics ch = row_count;
  insert into public.gb_marks(comp_id, student_id, mark, flag, source, section, by_user) select x.comp_id, student_id, mark, case when mark is null then status end, 'control', section, null from _p
    on conflict (comp_id, student_id) do update set mark = excluded.mark, flag = excluded.flag, source = 'control', section = excluded.section, by_user = null, at = now();
  update public.gb_sheets set status = 'submitted', submitted_by = auth.uid(), submitted_at = now(), decided_by = null, decided_at = null, note = null where comp_id = x.comp_id and section in (select section from _p);
  insert into public.gb_log(org_id, comp_id, section, event, new, source, by_user) select r.org_id, x.comp_id, section, 'submit', count(*)::text, 'control', auth.uid() from _p group by section;
  select count(*) into n from _p; drop table _p; perform set_config('ct.post', '', true);
  update public.ct_exams set posted_at = now(), posted_by = auth.uid() where id = p_exam;
  insert into public.ct_log(round_id, exam_id, event, new, by_user) values (r.id, p_exam, 'post', format('ترحيل %s طالباً، تغيّر %s', n, ch), auth.uid());
  return jsonb_build_object('n', n, 'changed', ch); end $$;

create or replace function public.ct_unpost(p_exam uuid, p_reason text) returns void language plpgsql security definer set search_path = public as $$
declare x public.ct_exams; r public.ct_rounds; begin
  select * into x from public.ct_exams where id = p_exam; r := public.ct_need(x.round_id, array['head'], false, true);
  perform 1 from public.gb_comps where id = x.comp_id for no key update; select * into x from public.ct_exams where id = p_exam for update;
  if x.posted_at is null then raise exception 'لم تُرحَّل درجات هذا الامتحان. الحل: حدّث الصفحة'; end if;
  if length(btrim(coalesce(p_reason,''))) not between 5 and 300 then raise exception 'اكتب سبب إلغاء الترحيل بوضوح'; end if;
  if exists (select 1 from public.gb_sheets where comp_id = x.comp_id and status <> 'draft') then raise exception 'كشوف المادة مُرسلة أو معتمدة في سجل الدرجات. الحل: يعيدها المعتمِد، أو يعيد فتحها مدير الامتحانات أولاً'; end if;
  update public.ct_exams set posted_at = null, posted_by = null where id = p_exam;
  insert into public.ct_log(round_id, exam_id, event, new, reason, by_user) values (r.id, p_exam, 'post', 'إلغاء الترحيل', btrim(p_reason), auth.uid()); end $$;

create or replace function public.ct_history(p_round uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r public.ct_rounds := public.ct_need(p_round, array['head'], true, false); begin
  return (select coalesce(jsonb_agg(z order by z.id desc), '[]') from (select l.id, l.event, l.old, l.new, l.reason, l.bundle, l.at, s.full_name student, p.full_name by, b.name subject from public.ct_log l left join public.students s on s.id = l.student_id left join public.profiles p on p.id = l.by_user
    left join public.ct_exams x on x.id = l.exam_id left join public.gb_comps c on c.id = x.comp_id left join public.gb_subjects b on b.id = c.subject_id where l.round_id = p_round order by l.id desc limit 400) z); end $$;

-- لشاشة سجل الدرجات: أي هذه البنود يُرصد في الكنترول
create or replace function public.ct_flags(p_comps uuid[]) returns uuid[] language plpgsql stable security definer set search_path = public as $$
begin return (select coalesce(array_agg(x.comp_id), '{}') from public.ct_exams x join public.ct_rounds r on r.id = x.round_id where x.comp_id = any(p_comps) and public.account_live() and public.has_org_role(r.org_id)); end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'ct\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname not in ('ct_can','ct_need','ct_round_of','ct_sitters','ct_room_can','ct_digit','ct_papers','ct_ready','ct_log_lock','ct_guard_marks','ct_guard_sheet','ct_guard_comp') then execute format('grant execute on function %s to authenticated', f.sig); end if;
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;
