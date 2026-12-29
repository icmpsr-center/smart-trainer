-- تُطبَّق قبل سجل الدرجات (8أ): إغلاق ثغرتين قائمتين تخصان أدوار الجهات وبيانات الطلاب
-- 1) الحساب الموقوف أو غير المعتمد يفقد صلاحيات أدواره في الجهات فوراً، ويستعيدها عند إعادة اعتماده
create or replace function public.account_live() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and (p.role = 'admin' or p.approved)) $$;
revoke all on function public.account_live() from public, anon, authenticated;
grant execute on function public.account_live() to authenticated, service_role;

create or replace function public.has_org_role(p_org uuid, p_roles text[] default null) returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin() or (public.account_live() and exists (
    select 1 from public.org_roles r
    where r.org_id = p_org and r.user_id = auth.uid() and r.active and (p_roles is null or r.role = any(p_roles)))) $$;
create or replace function public.has_perm(p_org uuid, p_perm text) returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin() or (public.account_live() and exists (
    select 1 from public.org_roles r
    where r.org_id = p_org and r.user_id = auth.uid() and r.active
      and coalesce((select o.allowed from public.org_perms o where o.org_id = p_org and o.role = r.role and o.perm = p_perm),
                   (select o.allowed from public.org_perms o where o.org_id is null and o.role = r.role and o.perm = p_perm), false))) $$;
-- كانت لا تفحص إيقاف الدور نفسه
create or replace function public.can_exam_admin() returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin() or (public.account_live() and exists (select 1 from public.org_roles where user_id = auth.uid() and active and role in ('academic_director','exam_manager','supervisor'))) $$;
create or replace function public.lp_my_scopes(p_org uuid) returns table(grades text[], sections text[], subjects text[]) language sql stable security definer set search_path = public as $$
  select public.lp_arr(r.scope->'grade'), public.lp_arr(r.scope->'section'), public.lp_arr(r.scope->'subject')
  from public.org_roles r where r.org_id = p_org and r.user_id = auth.uid() and r.active and r.role = 'teacher' and public.account_live()
    and (cardinality(public.lp_arr(r.scope->'grade')) > 0 or cardinality(public.lp_arr(r.scope->'subject')) > 0) $$;

-- 2) بصمة الوجه لا تُقرأ ولا تُكتب مباشرة من المتصفح؛ تعمل عليها دوال التحقق من الهوية وحدها
revoke all on public.students from anon, authenticated;
grant select (id, org_id, student_no, full_name, stage, grade, section, year, status, created_by, created_at, updated_at, trainee_id, photo_thumb, face_src, face_at) on public.students to authenticated;
grant insert (org_id, student_no, full_name, stage, grade, section, year, status, created_by) on public.students to authenticated;
grant update (student_no, full_name, stage, grade, section, year, status) on public.students to authenticated;
