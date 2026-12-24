-- المرحلة 6ب: الملف التعليمي للطالب، والتقييم العادل للمعلم والجهة، ولوحات الأدوار
-- يُبنى على 6أ: كل حساب لوحدة امتحان يحفظ أيضاً إجابة كل طالب على كل سؤال، ونتيجته منسوبة إلى زملائه في الامتحان نفسه

create table if not exists public.item_responses (
  unit_id uuid not null,
  attempt_id uuid not null,
  student_id uuid,
  org_id uuid,
  item_key text not null,
  qid uuid,
  objective_id uuid,
  bloom text,
  diff text,
  sc numeric not null,               -- درجة الطالب في السؤال
  pts numeric not null,              -- الدرجة الكاملة للسؤال
  at timestamptz,
  primary key (attempt_id, item_key)
);
create index if not exists item_responses_unit on public.item_responses(unit_id);
create index if not exists item_responses_student on public.item_responses(student_id, objective_id);
create index if not exists item_responses_org_obj on public.item_responses(org_id, objective_id);

create table if not exists public.unit_scores (
  attempt_id uuid primary key,
  unit_id uuid not null,
  student_id uuid,
  org_id uuid,
  grade text,
  subject text,
  title text,
  pct numeric,
  z numeric,                         -- بُعد الطالب عن متوسط زملائه في الامتحان نفسه بوحدات الانحراف المعياري
  passed boolean,
  at timestamptz
);
create index if not exists unit_scores_unit on public.unit_scores(unit_id);
create index if not exists unit_scores_student on public.unit_scores(student_id, at);
create index if not exists unit_scores_org on public.unit_scores(org_id, grade, subject);

alter table public.item_responses enable row level security;
alter table public.unit_scores enable row level security;
revoke all on public.item_responses, public.unit_scores from anon, authenticated;

-- الحساب الكامل لوحدة واحدة
create or replace function public.ana_compute_core(p_unit uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare u record; pp public.exam_papers; a public.exam_attempts; e public.exams; fm jsonb; s jsonb; it jsonb; q jsonb; v jsonb;
  ni int; mk numeric; vsc numeric; g text; gi int; qi int; k int; qidx jsonb; ikey text; kd text; opts jsonb; ans text; pend int := 0;
  pass numeric; na int; sig text; res jsonb; auto boolean; vmean numeric; vsd numeric;
begin
  select * into u from public.ana_unit(p_unit);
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

  -- إجابات كل طالب على كل سؤال (أساس الملف التعليمي وإتقان الأهداف)
  delete from public.item_responses where unit_id = p_unit;
  insert into public.item_responses (unit_id, attempt_id, student_id, org_id, item_key, qid, objective_id, bloom, diff, sc, pts, at)
  select p_unit, r.att, aa.student, u.org, r.key, kk.qid, qq.objective_id, qq.bloom, coalesce(qq.diff_expert, qq.diff_ai), r.sc, r.pts, ea.created_at
  from _r r join _a aa on aa.att = r.att join _k kk on kk.key = r.key join public.exam_attempts ea on ea.id = r.att
  left join public.questions qq on qq.id = kk.qid
  on conflict do nothing;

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

  -- نتيجة كل طالب منسوبة إلى زملائه في الامتحان نفسه (لإلغاء أثر صعوبة الامتحان عند قياس النمو)
  select r2.mean, r2.sd into vmean, vsd from public.exam_reports r2 where r2.unit_id = p_unit;
  delete from public.unit_scores where unit_id = p_unit;
  insert into public.unit_scores (unit_id, attempt_id, student_id, org_id, grade, subject, title, pct, z, passed, at)
  select p_unit, aa.att, aa.student, u.org, coalesce(nullif(pp.grade,''), nullif(ex.settings->>'grade',''), stu.grade), coalesce(nullif(pp.subject,''), nullif(ex.settings->>'subject',''), nullif(ex.settings->>'topic','')), u.title,
         aa.pct, case when coalesce(vsd,0) > 0 then round((aa.pct - vmean) / vsd, 3) else 0 end, aa.pct >= pass, ea.created_at
  from _a aa join public.exam_attempts ea on ea.id = aa.att left join public.students stu on stu.id = aa.student left join public.exams ex on ex.id = aa.exam;

  if na = 0 then
    insert into public.exam_reports (unit_id, unit_kind, org_id, title, n, sig, computed_by) values (p_unit, u.kind, u.org, u.title, 0, sig, auth.uid())
    on conflict (unit_id) do update set n = 0, items = 0, sig = excluded.sig, computed_at = now(), flagged = 0;
  end if;
  return jsonb_build_object('attempts', na, 'items', (select count(*) from _k), 'pending_essays', pend);
end $$;


-- الحساب بصلاحية: يبقى كما كان لمن يفتح تقرير الامتحان
create or replace function public.ana_compute(p_unit uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u record;
begin
  select * into u from public.ana_unit(p_unit);
  if not u.ok then raise exception 'لا تملك صلاحية الاطلاع على تحليل هذا الامتحان. الحل: اطلب من مدير المنصة دور مدير الامتحانات أو الموجّه أو المدير الأكاديمي في الجهة'; end if;
  return public.ana_compute_core(p_unit);
end $$;

create or replace function public.ana_sig(p_unit uuid, p_kind text) returns text language sql stable security definer set search_path = public as $$
  select md5(coalesce((select string_agg(x.id::text||':'||coalesce(x.score,0)||':'||coalesce(x.pending,0)||':'||coalesce(x.voided,false), ',' order by x.id)
         from public.exam_attempts x where (case when p_kind = 'paper' then x.paper_id = p_unit else x.exam_id = p_unit and x.paper_id is null end)), ''));
$$;

-- تحديث كل امتحانات الجهة التي تغيّرت محاولاتها منذ آخر حساب
create or replace function public.lp_refresh(p_org uuid) returns int
language plpgsql security definer set search_path = public as $$
declare r record; c int := 0;
begin
  for r in
    select z.unit, z.kind from (
      select distinct x.paper_id unit, 'paper'::text kind from public.exam_attempts x join public.exam_papers p on p.id = x.paper_id where p.org_id = p_org
      union
      select distinct x.exam_id, 'exam' from public.exam_attempts x where x.org_id = p_org and x.paper_id is null) z
    left join public.exam_reports rp on rp.unit_id = z.unit
    where rp.unit_id is null or rp.sig is distinct from public.ana_sig(z.unit, z.kind)
       or not exists (select 1 from public.unit_scores us where us.unit_id = z.unit)
  loop
    perform public.ana_compute_core(r.unit); c := c + 1;
  end loop;
  return c;
end $$;

-- نص أو قائمة في نطاق الدور ← مصفوفة نصوص
create or replace function public.lp_arr(j jsonb) returns text[] language sql immutable as $$
  select case when j is null or jsonb_typeof(j) = 'null' then '{}'::text[]
    when jsonb_typeof(j) = 'array' then coalesce((select array_agg(btrim(x)) from jsonb_array_elements_text(j) x where btrim(x) <> ''), '{}')
    else coalesce((select array_agg(btrim(x)) from unnest(string_to_array(j #>> '{}', ',')) x where btrim(x) <> ''), '{}') end;
$$;

-- سياسة الإتقان في الجهة (قابلة للتخصيص من grade_policy.mastery)
create or replace function public.lp_policy(p_org uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('mastered', 80, 'developing', 60, 'min_opps', 3, 'min_growth', 10, 'min_class', 5)
         || coalesce((select o.grade_policy->'mastery' from public.orgs o where o.id = p_org and jsonb_typeof(o.grade_policy->'mastery') = 'object'), '{}');
$$;

create or replace function public.lp_lead(p_org uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.has_org_role(p_org, array['exam_manager','academic_director','supervisor','institution_head','ministry_supervisor','grade_approver']);
$$;
create or replace function public.lp_teval(p_org uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.has_org_role(p_org, array['academic_director','supervisor','institution_head','ministry_supervisor']);
$$;

-- نطاقات المعلم الحالي في الجهة
create or replace function public.lp_my_scopes(p_org uuid) returns table(grades text[], sections text[], subjects text[])
language sql stable security definer set search_path = public as $$
  select public.lp_arr(r.scope->'grade'), public.lp_arr(r.scope->'section'), public.lp_arr(r.scope->'subject')
  from public.org_roles r where r.org_id = p_org and r.user_id = auth.uid() and r.active and r.role = 'teacher'
    and (cardinality(public.lp_arr(r.scope->'grade')) > 0 or cardinality(public.lp_arr(r.scope->'subject')) > 0);
$$;

create or replace function public.lp_in_scope(p_grade text, p_section text, p_subject text, g text[], s text[], su text[]) returns boolean
language sql immutable as $$
  select (cardinality(g) = 0 or p_grade = any(g)) and (cardinality(s) = 0 or p_section = any(s)) and (cardinality(su) = 0 or p_subject is null or p_subject = any(su));
$$;

create or replace function public.lp_can_student(p_student uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.students st where st.id = p_student and (public.lp_lead(st.org_id)
    or exists (select 1 from public.lp_my_scopes(st.org_id) m where public.lp_in_scope(st.grade, st.section, null, m.grades, m.sections, '{}'))));
$$;

-- ما يراه المستخدم في الجهة، وقوائم التصفية
create or replace function public.lp_scope(p_org uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare lead boolean := public.lp_lead(p_org); te boolean := public.lp_teval(p_org); sc jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('grades', m.grades, 'sections', m.sections, 'subjects', m.subjects)), '[]') into sc from public.lp_my_scopes(p_org) m;
  if not lead and jsonb_array_length(sc) = 0 then
    raise exception 'لا تملك صلاحية الاطلاع على الملفات التعليمية في هذه الجهة. الحل: اطلب من مدير المنصة دوراً قيادياً، أو أن يحدّد لك نطاق تدريسك (الصف والشعبة والمادة) في دور المعلم';
  end if;
  perform public.lp_refresh(p_org);
  return jsonb_build_object('lead', lead, 'teval', te, 'scopes', sc, 'policy', public.lp_policy(p_org),
    'grades', (select coalesce(jsonb_agg(distinct us.grade) filter (where us.grade is not null), '[]') from public.unit_scores us where us.org_id = p_org),
    'subjects', (select coalesce(jsonb_agg(distinct us.subject) filter (where us.subject is not null), '[]') from public.unit_scores us where us.org_id = p_org),
    'sections', (select coalesce(jsonb_agg(distinct st.section) filter (where st.section is not null), '[]') from public.students st where st.org_id = p_org),
    'students', (select count(distinct us.student_id) from public.unit_scores us where us.org_id = p_org));
end $$;

-- الملف التعليمي لطالب واحد
create or replace function public.lp_student(p_student uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare st public.students; pol jsonb; mo numeric; md numeric; mn int;
begin
  select * into st from public.students where id = p_student;
  if st.id is null then raise exception 'الطالب غير موجود. الحل: حدّث الصفحة وابحث عنه من جديد'; end if;
  if not public.lp_can_student(p_student) then raise exception 'لا تملك صلاحية الاطلاع على ملف هذا الطالب. الحل: الملف متاح لقيادة الجهة، ولمعلم الطالب إذا حُدّد نطاق تدريسه'; end if;
  perform public.lp_refresh(st.org_id);
  pol := public.lp_policy(st.org_id); mo := (pol->>'mastered')::numeric; md := (pol->>'developing')::numeric; mn := (pol->>'min_opps')::int;
  return jsonb_build_object(
    'student', jsonb_build_object('id', st.id, 'name', st.full_name, 'no', st.student_no, 'stage', st.stage, 'grade', st.grade, 'section', st.section, 'year', st.year),
    'policy', pol,
    'exams', (select coalesce(jsonb_agg(jsonb_build_object('unit', us.unit_id, 'title', us.title, 'subject', us.subject, 'at', us.at, 'pct', us.pct, 'z', us.z, 'passed', us.passed) order by us.at), '[]')
              from public.unit_scores us where us.student_id = p_student),
    'by_subject', (select coalesce(jsonb_agg(z order by z.subject), '[]') from (
              select us.subject, count(*) n, round(avg(us.pct),1) mean, round(avg(us.z),2) rel,
                     (array_agg(us.pct order by us.at))[1] first_pct, (array_agg(us.pct order by us.at desc))[1] last_pct
              from public.unit_scores us where us.student_id = p_student group by us.subject) z),
    'objectives', (select coalesce(jsonb_agg(z order by z.ord, z.m), '[]') from (
              select ob.id, ob.code, left(ob.text, 300) text, ob.bloom, x.n, round(100 * x.m, 1) m, round(100 * x.mr, 1) recent,
                     case when x.n < mn then 'insufficient' when 100 * x.m >= mo then 'mastered' when 100 * x.m >= md then 'developing' else 'gap' end status,
                     case when x.n < mn then 3 when 100 * x.m < md then 0 when 100 * x.m < mo then 1 else 2 end ord,
                     cl.title lesson, cl.page_from, cl.page_to, cu.title unit_title, cb.title book,
                     (select count(*) from public.questions qq where qq.objective_id = ob.id and qq.status = 'approved') practice
              from (select r.objective_id, count(*) n, sum(r.sc) / nullif(sum(r.pts), 0) m,
                           (select sum(r3.sc) / nullif(sum(r3.pts), 0) from (select r2.sc, r2.pts from public.item_responses r2 where r2.student_id = p_student and r2.objective_id = r.objective_id order by r2.at desc limit 3) r3) mr
                    from public.item_responses r where r.student_id = p_student and r.objective_id is not null group by r.objective_id) x
              join public.objectives ob on ob.id = x.objective_id
              left join public.cur_lessons cl on cl.id = ob.lesson_id left join public.cur_units cu on cu.id = cl.unit_id left join public.cur_books cb on cb.id = cl.book_id) z),
    'bloom', (select coalesce(jsonb_agg(z order by array_position(array['remember','understand','apply','analyze','evaluate','create'], z.bloom)), '[]') from (
              select r.bloom, count(*) n, round(100 * sum(r.sc) / nullif(sum(r.pts), 0), 1) m from public.item_responses r
              where r.student_id = p_student and r.bloom is not null group by r.bloom) z),
    'untagged', (select count(*) from public.item_responses r where r.student_id = p_student and r.objective_id is null));
end $$;

-- صف أو شعبة: الطلاب وخريطة إتقان الأهداف
create or replace function public.lp_class(p_org uuid, p_grade text, p_section text, p_subject text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pol jsonb; mo numeric; md numeric; mn int; ok boolean;
begin
  ok := public.lp_lead(p_org) or exists (select 1 from public.lp_my_scopes(p_org) m where (cardinality(m.grades) = 0 or nullif(p_grade,'') = any(m.grades))
          and (cardinality(m.sections) = 0 or nullif(p_section,'') = any(m.sections)) and (cardinality(m.subjects) = 0 or nullif(p_subject,'') = any(m.subjects)));
  if not ok then raise exception 'هذا الصف أو الشعبة أو المادة خارج نطاق تدريسك. الحل: اختر الصف والشعبة والمادة المحددة لك، أو اطلب من مدير المنصة تعديل نطاقك'; end if;
  perform public.lp_refresh(p_org);
  pol := public.lp_policy(p_org); mo := (pol->>'mastered')::numeric; md := (pol->>'developing')::numeric; mn := (pol->>'min_opps')::int;
  create temp table if not exists _cs (id uuid primary key) on commit drop; truncate _cs;
  insert into _cs select st.id from public.students st where st.org_id = p_org and (nullif(p_grade,'') is null or st.grade = p_grade) and (nullif(p_section,'') is null or st.section = p_section);
  create temp table if not exists _cm (sid uuid, oid uuid, n int, m numeric) on commit drop; truncate _cm;
  insert into _cm select r.student_id, r.objective_id, count(*), 100 * sum(r.sc) / nullif(sum(r.pts), 0)
    from public.item_responses r join _cs on _cs.id = r.student_id join public.unit_scores us on us.attempt_id = r.attempt_id
    where r.objective_id is not null and (nullif(p_subject,'') is null or us.subject = p_subject) group by 1, 2;
  return jsonb_build_object('policy', pol,
    'students', (select coalesce(jsonb_agg(z order by z.mean nulls last), '[]') from (
       select st.id, st.full_name name, st.student_no no, st.section, count(us.attempt_id) n, round(avg(us.pct),1) mean, round(avg(us.z),2) rel,
              (array_agg(us.pct order by us.at desc) filter (where us.attempt_id is not null))[1] last_pct,
              (select count(*) from _cm where _cm.sid = st.id and _cm.n >= mn and _cm.m < md) gaps,
              (select count(*) from _cm where _cm.sid = st.id and _cm.n >= mn and _cm.m >= mo) mastered
       from public.students st join _cs on _cs.id = st.id
       left join public.unit_scores us on us.student_id = st.id and (nullif(p_subject,'') is null or us.subject = p_subject)
       group by st.id, st.full_name, st.student_no, st.section having count(us.attempt_id) > 0) z),
    'objectives', (select coalesce(jsonb_agg(z order by z.gap_pct desc nulls last, z.mean), '[]') from (
       select ob.id, ob.code, left(ob.text, 300) text, count(*) filter (where c.n >= mn) students, count(*) filter (where c.n < mn) thin,
              round(avg(c.m) filter (where c.n >= mn), 1) mean,
              round(100.0 * count(*) filter (where c.n >= mn and c.m >= mo) / nullif(count(*) filter (where c.n >= mn), 0), 1) mastered_pct,
              round(100.0 * count(*) filter (where c.n >= mn and c.m < md) / nullif(count(*) filter (where c.n >= mn), 0), 1) gap_pct,
              cl.title lesson, cl.page_from, cl.page_to
       from _cm c join public.objectives ob on ob.id = c.oid left join public.cur_lessons cl on cl.id = ob.lesson_id
       group by ob.id, ob.code, ob.text, cl.title, cl.page_from, cl.page_to) z),
    'exams', (select coalesce(jsonb_agg(z order by z.at), '[]') from (
       select us.unit_id unit, max(us.title) title, max(us.subject) subject, min(us.at) at, count(*) n, round(avg(us.pct),1) mean, round(avg(us.z),2) rel,
              round(100.0 * count(*) filter (where us.passed) / count(*), 1) pass_rate
       from public.unit_scores us join _cs on _cs.id = us.student_id where (nullif(p_subject,'') is null or us.subject = p_subject) group by us.unit_id) z));
end $$;

-- تقييم المعلمين: النمو النسبي لطلابهم مقارنةً بزملائهم في الامتحانات نفسها، مع حد أدنى للعينة
create or replace function public.lp_teachers(p_org uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare te boolean := public.lp_teval(p_org); pol jsonb; mg int; mc int;
begin
  if not te and not exists (select 1 from public.org_roles r where r.org_id = p_org and r.user_id = auth.uid() and r.active and r.role = 'teacher') then
    raise exception 'تقييم المعلمين للمدير الأكاديمي والموجّه ورئيس المؤسسة ومشرف الوزارة. الحل: اطلب من مدير المنصة أحد هذه الأدوار';
  end if;
  perform public.lp_refresh(p_org);
  pol := public.lp_policy(p_org); mg := (pol->>'min_growth')::int; mc := (pol->>'min_class')::int;
  create temp table if not exists _tr (uid uuid primary key, name text, g text[], s text[], su text[]) on commit drop; truncate _tr;
  insert into _tr select r.user_id, coalesce(max(pr.full_name), ''), public.lp_arr((array_agg(r.scope->'grade'))[1]), public.lp_arr((array_agg(r.scope->'section'))[1]), public.lp_arr((array_agg(r.scope->'subject'))[1])
    from public.org_roles r left join public.profiles pr on pr.id = r.user_id
    where r.org_id = p_org and r.active and r.role = 'teacher' and (te or r.user_id = auth.uid()) group by r.user_id;
  create temp table if not exists _tx (uid uuid, sid uuid, unit uuid, subject text, pct numeric, z numeric, passed boolean, at timestamptz) on commit drop; truncate _tx;
  insert into _tx select t.uid, us.student_id, us.unit_id, us.subject, us.pct, us.z, us.passed, us.at
    from _tr t join public.unit_scores us on us.org_id = p_org join public.students st on st.id = us.student_id
    where (cardinality(t.g) > 0 or cardinality(t.su) > 0) and public.lp_in_scope(coalesce(us.grade, st.grade), st.section, us.subject, t.g, t.s, t.su);
  return jsonb_build_object('policy', pol, 'teachers', (select coalesce(jsonb_agg(z order by z.name), '[]') from (
    select t.uid id, t.name, t.g grades, t.s sections, t.su subjects, a.students, a.scores, a.mean, a.level, a.pass_rate, a.share, gr.n growth_n, gr.growth, gr.se growth_se,
           case when cardinality(t.g) = 0 and cardinality(t.su) = 0 then 'no_scope'
                when coalesce(a.students, 0) < mc then 'small'
                when coalesce(gr.n, 0) < mg then 'no_growth'
                when a.share >= 90 then 'whole_cohort'
                when gr.growth - 1.96 * gr.se > 0 then 'above'
                when gr.growth + 1.96 * gr.se < 0 then 'below'
                else 'expected' end verdict
    from _tr t
    left join lateral (select count(distinct x.sid) students, count(*) scores, round(avg(x.pct), 1) mean, round(avg(x.z), 2) level,
                              round(100.0 * count(*) filter (where x.passed) / nullif(count(*), 0), 1) pass_rate,
                              round(100.0 * count(*) / nullif((select count(*) from public.unit_scores u3 where u3.unit_id in (select distinct x2.unit from _tx x2 where x2.uid = t.uid)), 0), 1) share
                       from _tx x where x.uid = t.uid) a on true
    left join lateral (select count(*) n, round(avg(d), 3) growth, round(coalesce(stddev_samp(d), 0) / sqrt(greatest(count(*), 1))::numeric, 3) se from (
                         select (array_agg(x.z order by x.at desc))[1] - (array_agg(x.z order by x.at))[1] d
                         from _tx x where x.uid = t.uid group by x.sid, x.subject having count(*) >= 2) gg) gr on true) z));
end $$;

-- نظرة الجهة: التطور عبر الزمن، والصفوف والمواد، وأكثر الأهداف فجوةً
create or replace function public.lp_org(p_org uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pol jsonb; mo numeric; md numeric; mn int;
begin
  if not public.lp_lead(p_org) then raise exception 'نظرة الجهة لقيادتها (مدير الامتحانات، المدير الأكاديمي، الموجّه، رئيس المؤسسة، مشرف الوزارة). الحل: اطلب من مدير المنصة أحد هذه الأدوار'; end if;
  perform public.lp_refresh(p_org);
  pol := public.lp_policy(p_org); mo := (pol->>'mastered')::numeric; md := (pol->>'developing')::numeric; mn := (pol->>'min_opps')::int;
  create temp table if not exists _om (sid uuid, oid uuid, n int, m numeric) on commit drop; truncate _om;
  insert into _om select r.student_id, r.objective_id, count(*), 100 * sum(r.sc) / nullif(sum(r.pts), 0) from public.item_responses r
    where r.org_id = p_org and r.objective_id is not null and r.student_id is not null group by 1, 2;
  return jsonb_build_object('policy', pol,
    'summary', (select jsonb_build_object('students', count(distinct us.student_id), 'units', count(distinct us.unit_id), 'scores', count(*), 'mean', round(avg(us.pct),1),
                  'pass_rate', round(100.0 * count(*) filter (where us.passed) / nullif(count(*),0), 1),
                  'mastered_pct', (select round(100.0 * count(*) filter (where m >= mo) / nullif(count(*),0), 1) from _om where n >= mn),
                  'gap_pct', (select round(100.0 * count(*) filter (where m < md) / nullif(count(*),0), 1) from _om where n >= mn),
                  'thin', (select count(*) from _om where n < mn)) from public.unit_scores us where us.org_id = p_org),
    'trend', (select coalesce(jsonb_agg(z order by z.mon), '[]') from (
       select to_char(date_trunc('month', us.at), 'YYYY-MM') mon, count(*) n, round(avg(us.pct),1) mean, round(100.0 * count(*) filter (where us.passed) / count(*), 1) pass_rate
       from public.unit_scores us where us.org_id = p_org group by 1) z),
    'cells', (select coalesce(jsonb_agg(z order by z.grade, z.subject), '[]') from (
       select coalesce(us.grade, '—') grade, coalesce(us.subject, '—') subject, count(distinct us.student_id) students, count(distinct us.unit_id) units, round(avg(us.pct),1) mean,
              round(100.0 * count(*) filter (where us.passed) / count(*), 1) pass_rate
       from public.unit_scores us where us.org_id = p_org group by 1, 2) z),
    'sections', (select coalesce(jsonb_agg(z order by z.grade, z.section), '[]') from (
       select coalesce(st.grade, '—') grade, coalesce(st.section, '—') section, count(distinct us.student_id) students, round(avg(us.pct),1) mean, round(avg(us.z),2) level,
              round(100.0 * count(*) filter (where us.passed) / count(*), 1) pass_rate
       from public.unit_scores us join public.students st on st.id = us.student_id where us.org_id = p_org group by 1, 2) z),
    'gaps', (select coalesce(jsonb_agg(z order by z.gap_pct desc, z.students desc), '[]') from (
       select ob.id, ob.code, left(ob.text, 300) text, count(*) students, round(avg(o.m), 1) mean,
              round(100.0 * count(*) filter (where o.m < md) / count(*), 1) gap_pct, cl.title lesson, cl.page_from, cl.page_to
       from _om o join public.objectives ob on ob.id = o.oid left join public.cur_lessons cl on cl.id = ob.lesson_id
       where o.n >= mn group by ob.id, ob.code, ob.text, cl.title, cl.page_from, cl.page_to having count(*) >= 3 order by 6 desc limit 30) z));
end $$;

-- بحث عن طالب لفتح ملفه
create or replace function public.lp_find(p_org uuid, p_q text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.lp_lead(p_org) and not exists (select 1 from public.lp_my_scopes(p_org)) then
    raise exception 'لا تملك صلاحية البحث عن الطلاب في هذه الجهة. الحل: اطلب من مدير المنصة دوراً قيادياً أو تحديد نطاق تدريسك';
  end if;
  return (select coalesce(jsonb_agg(z), '[]') from (
    select st.id, st.full_name name, st.student_no no, st.grade, st.section, (select count(*) from public.unit_scores us where us.student_id = st.id) n
    from public.students st where st.org_id = p_org
      and (st.full_name ilike '%'||btrim(p_q)||'%' or st.student_no = btrim(p_q))
      and (public.lp_lead(p_org) or exists (select 1 from public.lp_my_scopes(p_org) m where public.lp_in_scope(st.grade, st.section, null, m.grades, m.sections, '{}')))
    order by st.full_name limit 30) z);
end $$;

revoke all on function public.ana_compute_core(uuid), public.lp_refresh(uuid), public.ana_sig(uuid, text) from public, anon, authenticated;
revoke all on function public.lp_scope(uuid), public.lp_student(uuid), public.lp_class(uuid, text, text, text), public.lp_teachers(uuid), public.lp_org(uuid), public.lp_find(uuid, text) from public, anon;
grant execute on function public.lp_scope(uuid), public.lp_student(uuid), public.lp_class(uuid, text, text, text), public.lp_teachers(uuid), public.lp_org(uuid), public.lp_find(uuid, text) to authenticated;
