-- المرحلة 6أ: تحليل الأسئلة بعد الامتحان، وتقرير الامتحان، وقرارات الموجّه في الأسئلة الضعيفة
-- وحدة التحليل: ورقة امتحان (exam_papers) تجمع محاولاتها الورقية والإلكترونية، أو امتحان إلكتروني مستقل (exams)

create table if not exists public.item_stats (
  unit_id uuid not null,
  unit_kind text not null check (unit_kind in ('paper','exam')),
  item_key text not null,            -- رقم السؤال في البنك، أو k:<الترتيب> لسؤال ليس من البنك
  org_id uuid,
  qid uuid,
  qver int,
  kind text,
  q text,
  n int not null default 0,          -- عدد من أجابوا
  points numeric,
  p numeric,                         -- معامل السهولة: متوسط الدرجة / الدرجة الكاملة
  p_up numeric, p_lo numeric,
  d numeric,                         -- معامل التمييز: الفئة العليا - الفئة الدنيا (27%)
  rpb numeric,                       -- الارتباط بين السؤال وبقية الامتحان
  dist jsonb not null default '[]',  -- توزيع البدائل: النص، العدد، العليا، الدنيا، هل هو المفتاح
  flags text[] not null default '{}',
  objective_id uuid,
  bloom text,
  computed_at timestamptz not null default now(),
  primary key (unit_id, item_key)
);
create index if not exists item_stats_qid on public.item_stats(qid);
create index if not exists item_stats_org on public.item_stats(org_id);

create table if not exists public.exam_reports (
  unit_id uuid primary key,
  unit_kind text not null check (unit_kind in ('paper','exam')),
  org_id uuid,
  title text,
  n int not null default 0,
  items int not null default 0,
  mean numeric, sd numeric, median numeric, min_pct numeric, max_pct numeric,
  pass_mark numeric, pass_rate numeric,
  alpha numeric,                     -- ثبات الامتحان (KR-20 / ألفا كرونباخ)
  sem numeric,                       -- الخطأ المعياري للقياس بالنسبة المئوية
  hist jsonb not null default '[]',
  by_form jsonb not null default '[]',
  by_section jsonb not null default '[]',
  by_committee jsonb not null default '[]',
  by_objective jsonb not null default '[]',
  by_bloom jsonb not null default '[]',
  flagged int not null default 0,
  pending_essays int not null default 0,
  sig text,                          -- بصمة المحاولات: يُعاد الحساب تلقائياً إذا تغيّرت
  computed_at timestamptz not null default now(),
  computed_by uuid
);
create index if not exists exam_reports_org on public.exam_reports(org_id);

create table if not exists public.item_decisions (
  id bigint generated always as identity primary key,
  org_id uuid,
  qid uuid not null,
  unit_id uuid,
  decision text not null check (decision in ('keep','revise','retire')),
  note text,
  flags text[] not null default '{}',
  stats jsonb,
  actor uuid not null default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists item_decisions_qid on public.item_decisions(qid, created_at desc);

-- السجل يُضاف إليه فقط
create or replace function public.item_decisions_lock() returns trigger language plpgsql as $$
begin raise exception 'سجل قرارات الأسئلة لا يُعدَّل ولا يُحذف'; end $$;
drop trigger if exists item_decisions_lock_t on public.item_decisions;
create trigger item_decisions_lock_t before update or delete on public.item_decisions for each row execute function public.item_decisions_lock();

alter table public.item_stats enable row level security;
alter table public.exam_reports enable row level security;
alter table public.item_decisions enable row level security;
-- القراءة والكتابة عبر الدوال فقط (security definer)؛ لا سياسات مباشرة
revoke all on public.item_stats, public.exam_reports, public.item_decisions from anon, authenticated;

create or replace function public.ana_viewer(p_org uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin() or (p_org is not null and public.has_org_role(p_org, array['exam_manager','academic_director','supervisor','institution_head','ministry_supervisor','grade_approver']));
$$;

-- تحديد الوحدة وجهتها وصلاحية الاطلاع
create or replace function public.ana_unit(p_unit uuid, out kind text, out org uuid, out title text, out ok boolean)
language plpgsql stable security definer set search_path = public as $$
declare pp public.exam_papers; e public.exams;
begin
  select * into pp from public.exam_papers where id = p_unit;
  if pp.id is not null then
    kind := 'paper'; org := pp.org_id;
    title := concat_ws(' — ', (select b.title from public.exam_batches b where b.id = pp.batch_id), pp.grade, pp.subject);
  else
    select * into e from public.exams where id = p_unit;
    if e.id is null then raise exception 'الامتحان غير موجود. الحل: حدّث الصفحة واختره من القائمة من جديد'; end if;
    kind := 'exam'; org := coalesce(public.pex_exam_org2(e.id), (select a.org_id from public.exam_attempts a where a.exam_id = e.id and a.org_id is not null limit 1));
    title := e.title;
  end if;
  ok := public.ana_viewer(org) or (kind = 'exam' and org is null and e.owner = auth.uid());
end $$;

-- الحساب الكامل لوحدة واحدة
create or replace function public.ana_compute(p_unit uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare u record; pp public.exam_papers; a public.exam_attempts; e public.exams; fm jsonb; s jsonb; it jsonb; q jsonb; v jsonb;
  ni int; mk numeric; vsc numeric; g text; gi int; qi int; k int; qidx jsonb; ikey text; kd text; opts jsonb; ans text; pend int := 0;
  pass numeric; na int; sig text; res jsonb; auto boolean;
begin
  select * into u from public.ana_unit(p_unit);
  if not u.ok then raise exception 'لا تملك صلاحية الاطلاع على تحليل هذا الامتحان. الحل: اطلب من مدير المنصة دور مدير الامتحانات أو الموجّه أو المدير الأكاديمي في الجهة'; end if;
  if u.kind = 'paper' then select * into pp from public.exam_papers where id = p_unit; end if;

  create temp table if not exists _r (att uuid, key text, sc numeric, pts numeric, opt text, ok boolean) on commit drop;
  create temp table if not exists _k (key text primary key, qid uuid, qver int, kind text, q text, pts numeric, opts jsonb, ans text) on commit drop;
  create temp table if not exists _a (att uuid primary key, pct numeric, form text, student uuid, exam uuid) on commit drop;
  truncate _r; truncate _k; truncate _a;

  for a in select * from public.exam_attempts x
           where not coalesce(x.voided,false) and (case when u.kind = 'paper' then x.paper_id = p_unit else x.exam_id = p_unit and x.paper_id is null end)
  loop
    auto := coalesce((a.grading->>'auto')::boolean, false);
    if coalesce((a.grading->>'paper')::boolean, false) then
      -- ورقة: ترتيب البنود في نموذج الطالب
      select f into fm from jsonb_array_elements(pp.forms) f where f->>'label' = a.grading->>'form' limit 1;
      if fm is null then continue; end if;
      insert into _a values (a.id, coalesce(a.pct, case when a.total > 0 then round(a.score/a.total*100,1) end), fm->>'label', a.student_id, a.exam_id);
      ni := 0;
      for s in select value from jsonb_array_elements(fm->'sections') loop
        mk := coalesce((s->>'marks')::numeric, 1);
        for it in select value from jsonb_array_elements(coalesce(s->'items','[]'::jsonb)) loop
          ikey := coalesce(it->>'id', 'k:'||ni); kd := coalesce(it->>'t', s->>'type', 'mcq');
          insert into _k values (ikey, nullif(it->>'id','')::uuid, nullif(it->>'v','')::int, kd, left(coalesce(it->>'q',''),400), mk,
                                 case when kd = 'essay' then null else it->'options' end,
                                 case when kd = 'essay' then null else it->'options'->>coalesce(nullif(it->>'answer','')::int,-1) end) on conflict (key) do nothing;
          if kd = 'essay' then
            v := a.grading->'essays'->(ni::text);
            vsc := nullif(v->>'final','')::numeric;
            if vsc is null then pend := pend + 1; else insert into _r values (a.id, ikey, vsc, mk, null, null); end if;
          else
            g := case when jsonb_typeof(a.answers->ni) = 'number' then a.answers->>ni end;
            insert into _r values (a.id, ikey, case when g is not null and g::int = coalesce(nullif(it->>'answer','')::int,-1) then mk else 0 end, mk,
                                   case when g is null then null else it->'options'->>g::int end,
                                   g is not null and g::int = coalesce(nullif(it->>'answer','')::int,-1));
          end if;
          ni := ni + 1;
        end loop;
      end loop;
    else
      -- إلكتروني: الإجابات بترتيب الجلسة، وqidx يردّها إلى ترتيب أسئلة الامتحان
      select * into e from public.exams where id = a.exam_id;
      if e.id is null then continue; end if;
      insert into _a values (a.id, coalesce(a.pct, case when a.total > 0 then round(a.score/a.total*100,1) end), e.settings->>'form', a.student_id, a.exam_id);
      qidx := a.grading->'qidx';
      for k in 0 .. coalesce(jsonb_array_length(a.answers),0) - 1 loop
        qi := coalesce((qidx->>k)::int, k); q := e.questions->qi;
        if q is null then continue; end if;
        ikey := coalesce(nullif(q->>'qid',''), 'k:'||qi); kd := coalesce(q->>'t','mcq');
        insert into _k values (ikey, nullif(q->>'qid','')::uuid, nullif(q->>'v','')::int, kd, left(coalesce(q->>'q',''),400),
                               coalesce(nullif(q->>'points','')::numeric, case when kd = 'essay' then 5 else 1 end),
                               case when kd = 'essay' then null else q->'options' end,
                               case when kd = 'essay' then null else q->'options'->>coalesce(nullif(q->>'answer','')::int,-1) end) on conflict (key) do nothing;
        if kd = 'essay' then
          v := a.grading->'essays'->(k::text);
          mk := coalesce(nullif(v->>'points','')::numeric, nullif(q->>'points','')::numeric, 5);
          vsc := coalesce(nullif(v->>'final','')::numeric, case when auto then nullif(v->>'score','')::numeric end);
          if vsc is null then pend := pend + 1; else insert into _r values (a.id, ikey, vsc, mk, null, null); end if;
        else
          mk := coalesce(nullif(q->>'points','')::numeric, 1);
          g := case when jsonb_typeof(a.answers->k) = 'number' then a.answers->>k end;
          gi := case when g is null then null else g::int end;
          insert into _r values (a.id, ikey, case when gi is not null and gi = coalesce(nullif(q->>'answer','')::int,-1) then mk else 0 end, mk,
                                 case when gi is null then null else q->'options'->>gi end,
                                 gi is not null and gi = coalesce(nullif(q->>'answer','')::int,-1));
        end if;
      end loop;
    end if;
  end loop;

  select count(*) into na from _a;
  sig := md5(coalesce((select string_agg(x.id::text||':'||coalesce(x.score,0)||':'||coalesce(x.pending,0)||':'||coalesce(x.voided,false), ',' order by x.id)
         from public.exam_attempts x where (case when u.kind = 'paper' then x.paper_id = p_unit else x.exam_id = p_unit and x.paper_id is null end)), ''));

  -- النتيجة النسبية لكل طالب، والفئتان العليا والدنيا 27%
  create temp table if not exists _t (att uuid primary key, tot numeric, tpts numeric, frac numeric, grp text) on commit drop;
  truncate _t;
  insert into _t select att, sum(sc), sum(pts), case when sum(pts) > 0 then sum(sc)/sum(pts) end, null from _r group by att;
  update _t set grp = case when rn <= gsz then 'up' when rn > cnt - gsz then 'lo' end
  from (select att a2, row_number() over (order by frac desc, att) rn, count(*) over () cnt, greatest(1, ceil(count(*) over () * 0.27))::int gsz from _t) z
  where z.a2 = _t.att and z.cnt >= 4;

  delete from public.item_stats where unit_id = p_unit;
  insert into public.item_stats (unit_id, unit_kind, item_key, org_id, qid, qver, kind, q, n, points, p, p_up, p_lo, d, rpb, dist, flags, objective_id, bloom)
  select p_unit, u.kind, kk.key, u.org, kk.qid, kk.qver, kk.kind, kk.q, st.n, kk.pts, round(st.p,3), round(st.pu,3), round(st.pl,3),
         round(st.pu - st.pl, 3), round(st.rpb::numeric, 3), coalesce(ds.dist, '[]'::jsonb),
         array_remove(array[
           case when st.n < 10 then 'small' end,
           case when st.n >= 10 and st.p >= 0.9 then 'too_easy' end,
           case when st.n >= 10 and st.p <= 0.2 then 'too_hard' end,
           case when st.n >= 10 and (st.pu - st.pl < 0 or st.rpb < 0) then 'negative' end,
           case when st.n >= 10 and st.pu - st.pl >= 0 and st.pu - st.pl < 0.2 and not coalesce(st.rpb < 0, false) then 'low_disc' end,
           case when st.n >= 20 and ds.dead > 0 then 'dead_option' end,
           case when st.n >= 10 and ds.suspect then 'key_suspect' end], null),
         qq.objective_id, qq.bloom
  from _k kk
  join lateral (
    select count(*) n, avg(r.sc/nullif(r.pts,0)) p,
           avg(r.sc/nullif(r.pts,0)) filter (where t.grp = 'up') pu, avg(r.sc/nullif(r.pts,0)) filter (where t.grp = 'lo') pl,
           corr((r.sc/nullif(r.pts,0))::float8, ((t.tot - r.sc)/nullif(t.tpts - r.pts,0))::float8) rpb
    from _r r join _t t on t.att = r.att where r.key = kk.key) st on true
  left join lateral (
    select jsonb_agg(jsonb_build_object('o', o.txt, 'i', o.i, 'n', o.n, 'up', o.up, 'lo', o.lo, 'key', o.txt = kk.ans) order by o.i) dist,
           count(*) filter (where o.n = 0 and o.txt is distinct from kk.ans) dead,
           coalesce(bool_or(o.txt is distinct from kk.ans and o.up > (select count(*) from _r r2 join _t t2 on t2.att = r2.att where r2.key = kk.key and r2.ok and t2.grp = 'up')), false) suspect
    from (select ov.txt, ov.i, count(r.att) n, count(r.att) filter (where t.grp = 'up') up, count(r.att) filter (where t.grp = 'lo') lo
          from (select x #>> '{}' txt, (ord - 1)::int i from jsonb_array_elements(coalesce(kk.opts,'[]'::jsonb)) with ordinality o(x, ord)) ov
          left join _r r on r.key = kk.key and r.opt = ov.txt left join _t t on t.att = r.att
          group by ov.txt, ov.i) o
    where kk.kind <> 'essay') ds on true
  left join public.questions qq on qq.id = kk.qid
  where st.n > 0;

  -- الصعوبة الفعلية في البنك: بعد 30 إجابة على الأقل من كل الامتحانات
  update public.questions qq set diff_actual = z.p
  from (select qid, round(sum(p * n) / sum(n), 3) p from public.item_stats where qid is not null group by qid having sum(n) >= 30) z
  where qq.id = z.qid and qq.id in (select qid from _k where qid is not null) and qq.diff_actual is distinct from z.p;

  pass := coalesce(
    (select nullif(public.exam_fair(x.settings, x.questions)->>'pass','')::numeric from public.exams x where x.id = coalesce(pp.exam_id, case when u.kind = 'exam' then p_unit end)),
    (select nullif(o.grade_policy->>'pass','')::numeric from public.orgs o where o.id = u.org), 50);

  insert into public.exam_reports as rp (unit_id, unit_kind, org_id, title, n, items, mean, sd, median, min_pct, max_pct, pass_mark, pass_rate, alpha, sem,
         hist, by_form, by_section, by_committee, by_objective, by_bloom, flagged, pending_essays, sig, computed_at, computed_by)
  select p_unit, u.kind, u.org, u.title, na, (select count(*) from _k),
    round(avg(pct),1), round(stddev_samp(pct),1), round((percentile_cont(0.5) within group (order by pct))::numeric,1), min(pct), max(pct),
    pass, round(100.0 * count(*) filter (where pct >= pass) / nullif(count(*),0), 1),
    al.alpha, case when al.alpha is not null and al.alpha < 1 then round(stddev_samp(pct) * sqrt(1 - greatest(al.alpha,0)), 1) end,
    (select coalesce(jsonb_agg(jsonb_build_object('b', b*10, 'n', c) order by b), '[]') from (select b, count(x.att) c from generate_series(0,9) b left join _a x on least(9, floor(coalesce(x.pct,0)/10))::int = b group by b) h),
    (select coalesce(jsonb_agg(jsonb_build_object('form', form, 'n', c, 'mean', m) order by form), '[]') from (select form, count(*) c, round(avg(pct),1) m from _a where form is not null group by form) f),
    (select coalesce(jsonb_agg(jsonb_build_object('section', sec, 'n', c, 'mean', m) order by sec), '[]') from (select coalesce(st.section,'—') sec, count(*) c, round(avg(x.pct),1) m from _a x left join public.students st on st.id = x.student group by 1) f),
    (select coalesce(jsonb_agg(jsonb_build_object('committee', nm, 'n', c, 'mean', m) order by nm), '[]') from (
       select coalesce(cm.name, 'لجنة '||cm.no) nm, count(*) c, round(avg(x.pct),1) m from _a x
       join public.pex_committee_students cs on cs.student_id = x.student and cs.exam_id = x.exam join public.pex_committees cm on cm.id = cs.committee_id group by 1) f),
    (select coalesce(jsonb_agg(jsonb_build_object('code', ob.code, 'text', left(ob.text,200), 'items', z.c, 'n', z.n, 'p', z.p) order by z.p), '[]') from (
       select s2.objective_id, count(*) c, sum(s2.n) n, round(sum(s2.p*s2.n)/nullif(sum(s2.n),0),3) p from public.item_stats s2 where s2.unit_id = p_unit and s2.objective_id is not null group by 1) z
       join public.objectives ob on ob.id = z.objective_id),
    (select coalesce(jsonb_agg(jsonb_build_object('bloom', bloom, 'items', c, 'p', pp2) order by array_position(array['remember','understand','apply','analyze','evaluate','create'], bloom)), '[]') from (
       select s2.bloom, count(*) c, round(sum(s2.p*s2.n)/nullif(sum(s2.n),0),3) pp2 from public.item_stats s2 where s2.unit_id = p_unit and s2.bloom is not null group by 1) z),
    (select count(*) from public.item_stats s2 where s2.unit_id = p_unit and s2.flags && array['too_easy','too_hard','negative','low_disc','dead_option','key_suspect']),
    pend, sig, now(), auth.uid()
  from _a
  cross join lateral (
    -- ألفا كرونباخ على البنود التي أجاب عنها كل الطلاب (تساوي KR-20 حين تكون كل البنود صح/خطأ)
    select case when kc >= 2 and vt > 0 then round((kc / (kc - 1.0)) * (1 - sv / vt), 3) end alpha from (
      select (select count(*) from (select key from _r group by key having count(*) = (select count(*) from _t)) z1) kc,
             (select sum(vi) from (select var_samp(sc) vi from _r where key in (select key from _r group by key having count(*) = (select count(*) from _t)) group by key) z2) sv,
             (select var_samp(ts) from (select att, sum(sc) ts from _r where key in (select key from _r group by key having count(*) = (select count(*) from _t)) group by att) z3) vt) z) al
  group by al.alpha
  on conflict (unit_id) do update set unit_kind = excluded.unit_kind, org_id = excluded.org_id, title = excluded.title, n = excluded.n, items = excluded.items,
    mean = excluded.mean, sd = excluded.sd, median = excluded.median, min_pct = excluded.min_pct, max_pct = excluded.max_pct, pass_mark = excluded.pass_mark,
    pass_rate = excluded.pass_rate, alpha = excluded.alpha, sem = excluded.sem, hist = excluded.hist, by_form = excluded.by_form, by_section = excluded.by_section,
    by_committee = excluded.by_committee, by_objective = excluded.by_objective, by_bloom = excluded.by_bloom, flagged = excluded.flagged,
    pending_essays = excluded.pending_essays, sig = excluded.sig, computed_at = excluded.computed_at, computed_by = excluded.computed_by;

  if na = 0 then
    insert into public.exam_reports (unit_id, unit_kind, org_id, title, n, sig, computed_by) values (p_unit, u.kind, u.org, u.title, 0, sig, auth.uid())
    on conflict (unit_id) do update set n = 0, items = 0, sig = excluded.sig, computed_at = now(), flagged = 0;
  end if;
  return jsonb_build_object('attempts', na, 'items', (select count(*) from _k), 'pending_essays', pend);
end $$;

-- التقرير: يُحسب تلقائياً أول مرة، وكلما تغيّرت المحاولات أو درجاتها
create or replace function public.ana_report(p_unit uuid, p_force boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u record; r public.exam_reports; sig text;
begin
  select * into u from public.ana_unit(p_unit);
  if not u.ok then raise exception 'لا تملك صلاحية الاطلاع على تحليل هذا الامتحان. الحل: اطلب من مدير المنصة دور مدير الامتحانات أو الموجّه أو المدير الأكاديمي في الجهة'; end if;
  sig := md5(coalesce((select string_agg(x.id::text||':'||coalesce(x.score,0)||':'||coalesce(x.pending,0)||':'||coalesce(x.voided,false), ',' order by x.id)
         from public.exam_attempts x where (case when u.kind = 'paper' then x.paper_id = p_unit else x.exam_id = p_unit and x.paper_id is null end)), ''));
  select * into r from public.exam_reports where unit_id = p_unit;
  if p_force or r.unit_id is null or r.sig is distinct from sig then perform public.ana_compute(p_unit); select * into r from public.exam_reports where unit_id = p_unit; end if;
  return jsonb_build_object('report', to_jsonb(r) - 'sig',
    'can_decide', public.has_org_role(u.org, array['supervisor','academic_director']),
    'items', (select coalesce(jsonb_agg(to_jsonb(s) - 'unit_id' - 'unit_kind' - 'org_id' || jsonb_build_object(
        'objective', (select ob.code from public.objectives ob where ob.id = s.objective_id),
        'status', (select qq.status from public.questions qq where qq.id = s.qid),
        'diff_actual', (select qq.diff_actual from public.questions qq where qq.id = s.qid),
        'decision', (select jsonb_build_object('d', dd.decision, 'note', dd.note, 'at', dd.created_at, 'by', coalesce(pr.full_name,'')) from public.item_decisions dd left join public.profiles pr on pr.id = dd.actor
                     where dd.qid = s.qid order by dd.created_at desc limit 1))
      order by cardinality(s.flags) desc, s.d nulls first), '[]') from public.item_stats s where s.unit_id = p_unit));
end $$;

-- الامتحانات التي لها محاولات في الجهة
create or replace function public.ana_units(p_org uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.ana_viewer(p_org) then raise exception 'لا تملك صلاحية الاطلاع على التحليلات في هذه الجهة. الحل: اطلب من مدير المنصة دور مدير الامتحانات أو الموجّه أو المدير الأكاديمي في الجهة'; end if;
  return (select coalesce(jsonb_agg(z order by z.last desc), '[]') from (
    select x.paper_id unit, 'paper' kind, concat_ws(' — ', b.title, p.grade, p.subject) title, count(*) n, max(x.created_at) last,
           r.computed_at, r.flagged, r.mean, r.alpha
    from public.exam_attempts x join public.exam_papers p on p.id = x.paper_id left join public.exam_batches b on b.id = p.batch_id
    left join public.exam_reports r on r.unit_id = x.paper_id
    where p.org_id = p_org and not coalesce(x.voided,false) group by x.paper_id, b.title, p.grade, p.subject, r.computed_at, r.flagged, r.mean, r.alpha
    union all
    select x.exam_id, 'exam', e.title, count(*), max(x.created_at), r.computed_at, r.flagged, r.mean, r.alpha
    from public.exam_attempts x join public.exams e on e.id = x.exam_id left join public.exam_reports r on r.unit_id = x.exam_id
    where x.org_id = p_org and x.paper_id is null and not coalesce(x.voided,false) group by x.exam_id, e.title, r.computed_at, r.flagged, r.mean, r.alpha) z);
end $$;

-- طابور الموجّه: أسئلة البنك المعلَّمة التي لم يُتخذ فيها قرار بعد آخر تحليل
create or replace function public.ana_flagged(p_org uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.ana_viewer(p_org) then raise exception 'لا تملك صلاحية الاطلاع على التحليلات في هذه الجهة. الحل: اطلب من مدير المنصة دور مدير الامتحانات أو الموجّه أو المدير الأكاديمي في الجهة'; end if;
  return (select coalesce(jsonb_agg(z order by z.sev desc, z.computed_at desc), '[]') from (
    select distinct on (s.qid) s.qid, s.unit_id, r.title, s.q, s.kind, s.n, s.p, s.d, s.rpb, s.flags, s.dist, s.computed_at, qq.status, qq.subject, qq.grade,
           (case when 'key_suspect' = any(s.flags) or 'negative' = any(s.flags) then 2 else 1 end) sev
    from public.item_stats s join public.questions qq on qq.id = s.qid left join public.exam_reports r on r.unit_id = s.unit_id
    where s.org_id = p_org and s.qid is not null and qq.status <> 'retired'
      and s.flags && array['too_easy','too_hard','negative','low_disc','dead_option','key_suspect']
      and not exists (select 1 from public.item_decisions dd where dd.qid = s.qid and dd.created_at > s.computed_at)
    order by s.qid, s.computed_at desc) z);
end $$;

-- قرار الموجّه في سؤال ضعيف: إبقاء، أو إعادة للتعديل (نسخة جديدة)، أو إيقاف وأرشفة
create or replace function public.ana_decide(p_qid uuid, p_unit uuid, p_decision text, p_note text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare qq public.questions; st public.item_stats; who uuid := auth.uid();
begin
  select * into qq from public.questions where id = p_qid for update;
  if qq.id is null then raise exception 'السؤال غير موجود في البنك. الحل: حدّث الصفحة، فربما حُذف أو نُقل'; end if;
  if not public.has_org_role(qq.org_id, array['supervisor','academic_director']) then raise exception 'القرار في الأسئلة للموجّه أو المدير الأكاديمي في الجهة. الحل: اطلب من أحدهما مراجعة السؤال'; end if;
  if p_decision not in ('keep','revise','retire') then raise exception 'قرار غير معروف'; end if;
  if p_decision <> 'keep' and length(btrim(coalesce(p_note,''))) < 5 then raise exception 'اكتب سبب القرار (خمسة أحرف على الأقل)'; end if;
  select * into st from public.item_stats where qid = p_qid and (p_unit is null or unit_id = p_unit) order by computed_at desc limit 1;
  insert into public.item_decisions (org_id, qid, unit_id, decision, note, flags, stats, actor)
    values (qq.org_id, p_qid, coalesce(p_unit, st.unit_id), p_decision, nullif(btrim(coalesce(p_note,'')),''), coalesce(st.flags,'{}'),
            case when st.qid is null then null else jsonb_build_object('n', st.n, 'p', st.p, 'd', st.d, 'rpb', st.rpb) end, who);
  if p_decision = 'retire' then
    update public.questions set status = 'retired' where id = p_qid;
    insert into public.question_reviews (question_id, version, actor, decision, note) values (p_qid, qq.version, who, 'retired', 'تحليل الامتحان: '||btrim(p_note));
  elsif p_decision = 'revise' then
    update public.questions set status = 'returned' where id = p_qid;
    insert into public.question_reviews (question_id, version, actor, decision, note) values (p_qid, qq.version, who, 'returned', 'تحليل الامتحان: '||btrim(p_note));
  end if;
  return jsonb_build_object('ok', true, 'status', (select status from public.questions where id = p_qid));
end $$;

revoke all on function public.ana_compute(uuid) from public, anon;
revoke all on function public.ana_unit(uuid) from public, anon;
grant execute on function public.ana_report(uuid, boolean), public.ana_units(uuid), public.ana_flagged(uuid), public.ana_decide(uuid, uuid, text, text) to authenticated;
revoke all on function public.ana_report(uuid, boolean), public.ana_units(uuid), public.ana_flagged(uuid), public.ana_decide(uuid, uuid, text, text) from anon;
