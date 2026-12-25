-- المرحلة 7أ: إصلاحات الأمان والخصوصية والأداء (لا تغيّر أي بيانات قائمة)

-- 1) من هو «فريق المنصة»: حساب محاضر أو مدير معتمد (لا متدرّب ولا حساب بانتظار الموافقة)
create or replace function public.is_staff() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and approved) $$;
revoke all on function public.is_staff() from public, anon;
grant execute on function public.is_staff() to authenticated, service_role;

-- 2) الإعدادات: المتدرّب يرى ما تحتاجه صفحاته فقط، والمحاضر كل شيء عدا الإعدادات المالية والداخلية، والمدير كل شيء
create or replace function public.setting_visible(p_key text) returns boolean language sql stable security definer set search_path = public as $$
  select case
    when public.is_admin() then true
    when p_key in ('tr_texts','cme_texts','cert_template','trainee_link','tr_catalog','grade_policy','icon_lib','board_brand','motion_brand','m3d_lib','wb_hand','video_fx','call_cfg') then auth.uid() is not null
    when p_key in ('ai_credit','ai_budget','ai_prices','ai_free_state','cur_prompts','report_cfg','r2','heygen_cfg','veo_limits','hg_limits')
      or p_key like 'hg\_spend\_%' or p_key like 'hg\_look\_%' then false
    else public.is_staff() end $$;
revoke all on function public.setting_visible(text) from public, anon;
grant execute on function public.setting_visible(text) to authenticated, service_role;
alter policy app_settings_read on public.app_settings using (public.setting_visible(key));

-- المحاضر يحتاج معرفة: هل سمح المدير بعرض تكلفة المحاضرة؟ دون كشف الرصيد
create or replace function public.ai_cost_shown() returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin() or (public.is_staff() and coalesce((select value->>'show_trainers' from public.app_settings where key = 'ai_credit'), 'false') = 'true') $$;
revoke all on function public.ai_cost_shown() from public, anon;
grant execute on function public.ai_cost_shown() to authenticated, service_role;

-- 3) كتب المناهج وإعدادات القاعات: لفريق المنصة فقط
alter policy cur_books_read on public.cur_books using ((select public.is_staff()));
alter policy cur_units_read on public.cur_units using ((select public.is_staff()));
alter policy cur_lessons_read on public.cur_lessons using ((select public.is_staff()));
alter policy cur_pages_read on public.cur_pages using ((select public.is_staff()));
alter policy "live config read" on public.live_config using ((select public.is_staff()));

-- 4) إنشاء المحتوى (وما يستهلك الذكاء الاصطناعي) لفريق المنصة فقط: قيد إضافي فوق السياسات القائمة
do $$ declare t text; begin
  foreach t in array array['lessons','exams','kb_docs','kb_chunks','tool_outputs','cur_books','cur_packages','qgen_jobs','questions'] loop
    execute format('drop policy if exists staff_only_ins on public.%I', t);
    execute format('drop policy if exists staff_only_upd on public.%I', t);
    execute format('create policy staff_only_ins on public.%I as restrictive for insert to authenticated with check ((select public.is_staff()))', t);
    execute format('create policy staff_only_upd on public.%I as restrictive for update to authenticated using ((select public.is_staff()))', t);
  end loop;
end $$;

-- 5) مقارنة المالك كانت تُتجاوز حين تكون إحدى القيمتين فارغة (زائر بلا حساب أو سجل بلا مالك)
do $$ declare r record; d text; n text; begin
  for r in select p.oid, p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace
           and p.proname in ('lesson_ai_cost','grade_cancel','q_submit','q_revise','live_link_portal') loop
    d := pg_get_functiondef(r.oid); n := replace(d, '<> auth.uid()', 'is distinct from auth.uid()');
    if n <> d then execute n; end if;
  end loop;
end $$;

-- 6) دوال لا يحتاجها الزائر، ودوال داخلية لا يحتاجها أي مستخدم
do $$ declare r record; begin
  for r in select p.oid::regprocedure::text s, p.prorettype = 'trigger'::regtype trg from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.prosecdef and has_function_privilege('anon', p.oid, 'execute')
      and (p.prorettype = 'trigger'::regtype or p.proname in ('ai_cost_summary','ana_decide','ana_flagged','ana_report','ana_units','ana_viewer','attempt_org',
        'cur_can_delete','cur_can_edit','cur_is_reviewer','grade_appeal_decide','grade_cancel','grade_change','grade_decide','grade_history','grade_inbox','grade_integrity',
        'grade_unlock_decide','grade_unlock_request','integrity_case_save','lesson_ai_cost'))
  loop
    execute format('revoke all on function %s from public, anon', r.s);
    execute format('grant execute on function %s to service_role', r.s);
    if r.trg then execute format('revoke all on function %s from authenticated', r.s);
    else execute format('grant execute on function %s to authenticated', r.s); end if;
  end loop;
end $$;
revoke all on function public.ai_alert(text, integer, text) from public, anon, authenticated;
revoke all on function public.ai_used(text, timestamptz) from public, anon, authenticated;
revoke all on function public.ai_month_spend() from public, anon, authenticated;

-- 7) مسار بحث ثابت
alter function public.full_name_ok(text) set search_path = public;
alter function public.exam_fair(jsonb, jsonb) set search_path = public;
alter function public.paper_rubrics_ok(jsonb) set search_path = public;
alter function public.lessons_keep_server_keys() set search_path = public;
alter function public.lp_arr(jsonb) set search_path = public;
alter function public.lp_in_scope(text, text, text, text[], text[], text[]) set search_path = public;

-- 8) حد لمحاولات رمز Alexa
create table if not exists public.alexa_pin_fails (id bigint generated always as identity primary key, alexa_user text not null, at timestamptz not null default now());
create index if not exists alexa_pin_fails_at on public.alexa_pin_fails(at);
alter table public.alexa_pin_fails enable row level security;
revoke all on public.alexa_pin_fails from anon, authenticated;
grant select, insert, delete on public.alexa_pin_fails to service_role;

-- 9) الأداء: التحقق من المستخدم مرة واحدة لكل استعلام بدل مرة لكل صف (المعنى نفسه)
do $$ declare p record; q text; c text; s text;
begin
  for p in select * from pg_policies where schemaname = 'public' loop
    q := p.qual; c := p.with_check;
    q := regexp_replace(q, '\( SELECT auth\.uid\(\) AS uid\)', '@@UID@@', 'g'); c := regexp_replace(c, '\( SELECT auth\.uid\(\) AS uid\)', '@@UID@@', 'g');
    q := regexp_replace(q, '\( SELECT is_admin\(\) AS is_admin\)', '@@ADM@@', 'g'); c := regexp_replace(c, '\( SELECT is_admin\(\) AS is_admin\)', '@@ADM@@', 'g');
    q := replace(replace(q, 'auth.uid()', '@@UID@@'), 'is_admin()', '@@ADM@@'); c := replace(replace(c, 'auth.uid()', '@@UID@@'), 'is_admin()', '@@ADM@@');
    q := replace(replace(q, '@@UID@@', '(select auth.uid())'), '@@ADM@@', '(select public.is_admin())');
    c := replace(replace(c, '@@UID@@', '(select auth.uid())'), '@@ADM@@', '(select public.is_admin())');
    s := format('alter policy %I on public.%I', p.policyname, p.tablename);
    if q is not null then s := s || format(' using (%s)', q); end if;
    if c is not null then s := s || format(' with check (%s)', c); end if;
    if position('(select ' in coalesce(q,'') || coalesce(c,'')) > 0 then execute s; end if;
  end loop;
end $$;

-- 10) الأداء: فهرس لكل مفتاح أجنبي بلا فهرس، وحذف فهرس مكرر
do $$ declare r record; begin
  for r in select c.conrelid::regclass t, c.conrelid, c.conkey, c.conname,
             (select string_agg(quote_ident(a.attname), ', ' order by k.o) from unnest(c.conkey) with ordinality k(n, o) join pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.n) cols
           from pg_constraint c where c.contype = 'f' and c.connamespace = 'public'::regnamespace
             and not exists (select 1 from pg_index i where i.indrelid = c.conrelid and i.indpred is null and (i.indkey::int2[])[0:cardinality(c.conkey)-1] @> c.conkey)
  loop
    execute format('create index if not exists %I on %s (%s)', left('fk_' || r.conname, 60), r.t, r.cols);
  end loop;
end $$;
drop index if exists public.live_sessions_owner_start;

-- 11) الأداء: التحليل يُحدَّث للامتحانات التي تغيّرت فقط، بدل فحص كل امتحانات الجهة عند كل فتح
create table if not exists public.ana_dirty (id bigint generated always as identity primary key, unit_id uuid not null, org_id uuid, at timestamptz not null default now());
create index if not exists ana_dirty_org on public.ana_dirty(org_id, unit_id);
alter table public.ana_dirty enable row level security;
revoke all on public.ana_dirty from anon, authenticated;

create or replace function public.ana_mark() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' and (new.score, new.pct, new.pending, new.voided, new.paper_id, new.exam_id, new.student_id, new.org_id, new.answers, new.grading)
     is not distinct from (old.score, old.pct, old.pending, old.voided, old.paper_id, old.exam_id, old.student_id, old.org_id, old.answers, old.grading) then return null; end if;
  -- إضافة فقط، بلا قيد تفرّد: لا ينتظر طالب طالباً آخر عند التسليم
  if tg_op <> 'DELETE' and coalesce(new.paper_id, new.exam_id) is not null then
    insert into public.ana_dirty(unit_id, org_id) values (coalesce(new.paper_id, new.exam_id), coalesce((select p.org_id from public.exam_papers p where p.id = new.paper_id), new.org_id)); end if;
  if tg_op <> 'INSERT' and coalesce(old.paper_id, old.exam_id) is not null and (tg_op = 'DELETE' or coalesce(old.paper_id, old.exam_id) is distinct from coalesce(new.paper_id, new.exam_id)) then
    insert into public.ana_dirty(unit_id, org_id) values (coalesce(old.paper_id, old.exam_id), coalesce((select p.org_id from public.exam_papers p where p.id = old.paper_id), old.org_id)); end if;
  return null;
end $$;
revoke all on function public.ana_mark() from public, anon, authenticated;
drop trigger if exists ana_mark_t on public.exam_attempts;
create trigger ana_mark_t after insert or update or delete on public.exam_attempts for each row execute function public.ana_mark();
insert into public.ana_dirty(unit_id, org_id)
  select distinct coalesce(x.paper_id, x.exam_id), coalesce(p.org_id, x.org_id) from public.exam_attempts x left join public.exam_papers p on p.id = x.paper_id where coalesce(x.paper_id, x.exam_id) is not null;

drop function if exists public.lp_refresh(uuid);
create or replace function public.lp_refresh(p_org uuid, p_bg boolean default false) returns int
language plpgsql security definer set search_path = public as $$
declare r record; c int := 0; t0 timestamptz := clock_timestamp();
begin
  for r in select d.unit_id, array_agg(d.id) ids from public.ana_dirty d where (p_bg or d.org_id = p_org) group by d.unit_id order by min(d.id) loop
    -- عند فتح اللوحة: 3 ثوانٍ على الأكثر، والباقي تكمله المهمة الخلفية كل دقيقة
    exit when clock_timestamp() - t0 > case when p_bg then interval '45 seconds' else interval '3 seconds' end;
    -- امتحان كبير جارٍ الآن: لا يُعاد حسابه أكثر من مرة كل نصف دقيقة
    continue when exists (select 1 from public.exam_reports e where e.unit_id = r.unit_id and e.n >= 200 and e.computed_at > now() - interval '30 seconds');
    -- الامتحانات الكبيرة جداً تُحسب في الخلفية فقط
    continue when not p_bg and (select count(*) from (select 1 from public.exam_attempts x where x.paper_id = r.unit_id or x.exam_id = r.unit_id limit 1501) z) > 1500;
    -- مستخدم آخر يحسبه في اللحظة نفسها
    continue when not pg_try_advisory_xact_lock(hashtextextended('ana:' || r.unit_id::text, 0));
    if exists (select 1 from public.exam_papers where id = r.unit_id) or exists (select 1 from public.exams where id = r.unit_id) then
      begin
        perform public.ana_compute_core(r.unit_id); c := c + 1;
      exception when others then -- امتحان واحد معطوب لا يوقف بقية الامتحانات
        if not exists (select 1 from public.system_errors where source = 'analytics' and context->>'unit' = r.unit_id::text and created_at > now() - interval '1 day') then
          insert into public.system_errors(owner, source, stage, reason, detail, context) values (null, 'analytics', 'تحليل الامتحانات',
            'تعذّر تحليل امتحان. الحل: افتح الامتحان وراجع أسئلته، ثم أعد فتح تحليله', left(sqlerrm, 500), jsonb_build_object('unit', r.unit_id));
        end if;
      end;
    else
      delete from public.unit_scores where unit_id = r.unit_id; delete from public.item_responses where unit_id = r.unit_id;
    end if;
    delete from public.ana_dirty where id = any(r.ids); -- ما أُضيف أثناء الحساب يبقى للمرة التالية
  end loop;
  return c;
end $$;
revoke all on function public.lp_refresh(uuid, boolean) from public, anon, authenticated;
select cron.unschedule(jobname) from cron.job where jobname = 'analytics-tick';
select cron.schedule('analytics-tick', '* * * * *', 'select public.lp_refresh(null, true) where exists (select 1 from public.ana_dirty)');

-- اللوحة تعرض عدد الامتحانات التي ما زالت تُحسب
do $$ declare d text; n text; begin
  d := pg_get_functiondef('public.lp_scope(uuid)'::regprocedure);
  if position('''pending''' in d) = 0 then
    n := replace(d, 'jsonb_build_object(''lead'', lead,', 'jsonb_build_object(''pending'', (select count(distinct x.unit_id) from public.ana_dirty x where x.org_id = p_org), ''lead'', lead,');
    if n = d then raise exception 'lp_scope: لم يُعثر على موضع التعديل'; end if;
    execute n;
  end if;
end $$;

-- 12) النسخ الاحتياطي: ترتيب ثابت لكل جدول، وكلمات المرور المشفّرة لمن يملك مفتاح الخدمة فقط
create or replace function public.backup_tables_pk() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_agg(jsonb_build_object('t', c.relname, 'pk', coalesce((select jsonb_agg(a.attname order by k.o) from pg_index i, unnest(i.indkey::int2[]) with ordinality k(n, o), pg_attribute a
      where i.indrelid = c.oid and i.indisprimary and a.attrelid = c.oid and a.attnum = k.n), '[]')) order by c.relname)
  from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname <> 'app_secrets' $$;
create or replace function public.backup_password_hashes() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(id, encrypted_password), '{}') from auth.users where encrypted_password is not null $$;
revoke all on function public.backup_tables_pk(), public.backup_password_hashes() from public, anon, authenticated;
grant execute on function public.backup_tables_pk(), public.backup_password_hashes() to service_role;

-- كل يوم: إن مضى 6.5 أيام على آخر نسخة ناجحة تُعاد المحاولة، وإن تجاوزت 8 أيام يظهر تنبيه للمدير
create or replace function public.backup_watch() returns text language plpgsql security definer set search_path = public as $$
declare last_ok timestamptz; k text; adm record;
begin
  select max(created_at) into last_ok from public.notify_log where kind = 'backup' and ok;
  if last_ok > now() - interval '156 hours' then return 'fresh'; end if;
  select value into k from public.app_secrets where key = 'cron_key';
  perform net.http_post(url := 'https://xrjzmnnonrlpejyxlkat.supabase.co/functions/v1/backup', body := jsonb_build_object('key', k),
    headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 120000);
  if last_ok is null or last_ok < now() - interval '8 days' then
    if not exists (select 1 from public.system_errors where source = 'backup_watch' and created_at > now() - interval '20 hours') then
      insert into public.system_errors(owner, source, stage, reason, detail, context) values (null, 'backup_watch', 'النسخ الاحتياطي',
        'لا توجد نسخة احتياطية ناجحة منذ ' || coalesce(to_char(last_ok, 'YYYY-MM-DD'), 'إنشاء المنصة') || '. الحل: افتح إدارة المنصة ← النسخ الاحتياطي واضغط «نسخة احتياطية الآن»، وتأكد أن Supabase غير موقوف وأن ربط Google Drive يعمل', '', '{}');
    end if;
    return 'overdue';
  end if;
  return 'retry';
end $$;
revoke all on function public.backup_watch() from public, anon, authenticated;
select cron.unschedule(jobname) from cron.job where jobname = 'weekly-backup';
select cron.schedule('weekly-backup', '13 1 * * *', 'select public.backup_watch()');

-- 13) رفع ملفات الكتب لفريق المنصة فقط
do $$ begin
  if to_regclass('storage.objects') is not null then
    drop policy if exists curbooks_staff_ins on storage.objects;
    create policy curbooks_staff_ins on storage.objects as restrictive for insert to authenticated with check (bucket_id <> 'curbooks' or (select public.is_staff()));
  end if;
end $$;

-- 14) المتدرّب يرى ما هو مشترك فيه فقط. الكتالوج مخفي ما لم يفعّله المدير (app_settings.tr_catalog)
create or replace function public.tr_catalog_on() returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select (value->>'on')::boolean from public.app_settings where key = 'tr_catalog'), false) $$;
create or replace function public.tr_sees(p_course uuid) returns boolean language sql stable security definer set search_path = public as $$
  select auth.uid() is null or public.is_staff() or public.tr_is_enrolled(p_course) or public.tr_catalog_on() $$;
revoke all on function public.tr_catalog_on(), public.tr_sees(uuid) from public;
grant execute on function public.tr_catalog_on(), public.tr_sees(uuid) to anon, authenticated, service_role;

alter policy "courses read" on public.tr_courses using ((published and public.tr_sees(id)) or public.tr_can_manage(id));
alter policy "chapters read" on public.tr_chapters using (exists (select 1 from public.tr_courses c where c.id = tr_chapters.course_id and ((c.published and public.tr_sees(c.id)) or public.tr_can_manage(c.id))));
alter policy "items read" on public.tr_items using (exists (select 1 from public.tr_courses c where c.id = tr_items.course_id and ((c.published and public.tr_sees(c.id)) or public.tr_can_manage(c.id))));
alter policy "content read" on public.tr_item_content using (exists (select 1 from public.tr_items i where i.id = tr_item_content.item_id
  and (public.tr_can_manage(i.course_id) or public.tr_is_enrolled(i.course_id) or (i.free_preview and public.tr_sees(i.course_id)))));
alter policy "reviews read" on public.tr_reviews using (public.tr_sees(course_id));
drop policy if exists orders_catalog_only on public.tr_orders;
create policy orders_catalog_only on public.tr_orders as restrictive for insert to authenticated with check ((select public.tr_catalog_on()));

-- إعلانات المحاضرين وصلاحيات الأدوار ليست للمتدرّب
alter policy ann_trainers_read on public.announcements using ((select public.is_staff()) and published and audience = any (array['trainers','both']) and (expires_on is null or expires_on >= current_date));
alter policy org_perms_read on public.org_perms to authenticated using ((org_id is null and (select public.is_staff())) or public.has_org_role(org_id));

do $$ declare d text; n text; begin
  d := pg_get_functiondef('public.tr_exam_list()'::regprocedure);
  if position('tr_sees' in d) = 0 then n := replace(d, 'where e.published and c.published', 'where e.published and c.published and public.tr_sees(c.id)');
    if n = d then raise exception 'tr_exam_list: لم يُعثر على موضع التعديل'; end if; execute n; end if;
  d := pg_get_functiondef('public.tr_enroll_free(uuid)'::regprocedure);
  if position('tr_catalog_on' in d) = 0 then n := replace(d, 'if not exists(select 1 from tr_courses where id = c and published and price = 0)',
      'if not public.tr_catalog_on() then raise exception ''التسجيل الذاتي في الدورات مغلق. الحل: تواصل مع إدارة المركز لإضافتك إلى الدورة''; end if;' || chr(10) || '  if not exists(select 1 from tr_courses where id = c and published and price = 0)');
    if n = d then raise exception 'tr_enroll_free: لم يُعثر على موضع التعديل'; end if; execute n; end if;
end $$;

-- المدير يضيف متدرّباً إلى دورة مباشرة
create or replace function public.tr_admin_find(p_course uuid, p_q text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare k text := btrim(coalesce(p_q, ''));
begin
  if not public.is_admin() then raise exception 'إضافة المتدرّبين إلى الدورات لمدير المنصة فقط. الحل: اطلب من المدير إضافة المتدرّب'; end if;
  k := replace(replace(replace(k, '\', '\\'), '%', '\%'), '_', '\_');
  return coalesce((select jsonb_agg(z) from (select t.id, t.full_name name, t.email, t.phone, exists (select 1 from public.tr_enrollments e where e.trainee = t.id and e.course_id = p_course) enrolled
    from public.trainees t where t.active and (k = '' or t.full_name ilike '%' || k || '%' or t.email ilike '%' || k || '%' or t.phone ilike '%' || k || '%') order by t.full_name limit 30) z), '[]');
end $$;
create or replace function public.tr_admin_enroll(p_course uuid, p_trainee uuid) returns boolean language plpgsql security definer set search_path = public as $$
declare c public.tr_courses; n int;
begin
  if not public.is_admin() then raise exception 'إضافة المتدرّبين إلى الدورات لمدير المنصة فقط. الحل: اطلب من المدير إضافة المتدرّب'; end if;
  select * into c from public.tr_courses where id = p_course;
  if c.id is null then raise exception 'الدورة غير موجودة. الحل: حدّث الصفحة ثم اختر الدورة من جديد'; end if;
  if not exists (select 1 from public.trainees where id = p_trainee and active) then raise exception 'حساب المتدرّب غير موجود أو موقوف. الحل: ابحث عنه من جديد'; end if;
  insert into public.tr_enrollments(trainee, course_id, source) values (p_trainee, p_course, 'admin') on conflict do nothing;
  get diagnostics n = row_count;
  if n > 0 then
    delete from public.tr_wishlist where trainee = p_trainee and course_id = p_course;
    perform public.tr_notify(p_trainee, 'أُضيفت دورة إلى حسابك', 'أضافك المركز إلى دورة «' || c.title || '».', '#my');
  end if;
  return n > 0;
end $$;
revoke all on function public.tr_admin_find(uuid, text), public.tr_admin_enroll(uuid, uuid) from public, anon;
grant execute on function public.tr_admin_find(uuid, text), public.tr_admin_enroll(uuid, uuid) to authenticated, service_role;
