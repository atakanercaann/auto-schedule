-- Auto Schedule: kişi bazında yetkiler (Ekip ve erişim).
-- Supabase > SQL Editor > New query > yapıştır > Run. Tekrar çalıştırmak güvenli.
--
-- Nasıl çalışır: uygulama veriyi artık doğrudan tablodan değil, bu dosyadaki iki
-- fonksiyondan okur ve yazar. state_load, kişinin göremeyeceği bölümleri (ücretler,
-- beceri puanları, müsaitlik, arşiv) daha sunucudayken veriden çıkarır; state_save,
-- kişinin sadece düzenleme yetkisi olan bölümlerini kaydeder, gerisini korur.
-- Bölümler ve seviyeler: none (görmez) · view (görür) · edit (düzenler)
-- Beceri puanlarında ayrıca 'overall': kişiye sadece her çalışanın overall puanı (ovr)
-- gönderilir; istasyon ve çalışma tarzı detayları sunucuda kalır. Program motoru o kişide
-- overall puanıyla çalışır. ovr'yi admin'in uygulaması her kayıtta günceller.
--   program  haftalık program          avail   müsaitlik
--   team     ekip bilgileri            skills  beceri puanları ve overall
--   pay      ücretler ve labour cost   rules   kurallar, şiftler, ayarlar
--   arch     arşiv
-- Admin her şeyi görür, düzenler ve Ekip ve erişim sayfasını yönetir.

-- 1. editors tablosuna rol ve yetkiler
alter table public.editors add column if not exists name     text;
alter table public.editors add column if not exists role     text;
alter table public.editors add column if not exists is_admin boolean not null default false;
alter table public.editors add column if not exists perms    jsonb   not null default '{}'::jsonb;

-- Henüz admin yoksa mevcut kişi(ler) admin olur (ilk kurulumda sadece sen varsın)
update public.editors set is_admin = true
 where not exists (select 1 from public.editors where is_admin);

-- 2. Yardımcılar
create or replace function public.me_editor()
returns public.editors language sql stable security definer set search_path = '' as $$
  select e.* from public.editors e
   where lower(e.email) = lower(coalesce(auth.jwt() ->> 'email', '')) limit 1
$$;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select e.is_admin from public.editors e
     where lower(e.email) = lower(coalesce(auth.jwt() ->> 'email', '')) limit 1), false)
$$;

-- Kişinin geçerli yetkileri: admin için hepsi edit; program en az view
create or replace function public.eff_perms(e public.editors)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare a text; r jsonb := '{}'::jsonb; v text;
begin
  foreach a in array array['program','avail','team','skills','pay','rules','arch'] loop
    if e.is_admin then v := 'edit';
    else
      v := coalesce(e.perms ->> a, 'none');
      if v not in ('none','overall','view','edit') then v := 'none'; end if;
      if v = 'overall' and a <> 'skills' then v := 'view'; end if;
      if a = 'program' and v = 'none' then v := 'view'; end if;
    end if;
    r := r || jsonb_build_object(a, v);
  end loop;
  return r;
end $$;

-- Göremeyeceği bölümleri veriden çıkar
create or replace function public.strip_state(d jsonb, p jsonb)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare s jsonb; staff jsonb := '[]'::jsonb;
begin
  if d is null then return null; end if;
  if p ->> 'pay' = 'none' then
    d := d - 'sales' - 'actual' - 'targetPct' - 'burdenPct' - 'includeSalary';
  end if;
  if p ->> 'avail' = 'none' then d := d - 'avail' - 'availTime' - 'availEnd'; end if;
  if p ->> 'arch'  = 'none' then d := d - 'history'; end if;
  if (p ->> 'pay' = 'none' or p ->> 'skills' in ('none','overall')) and jsonb_typeof(d -> 'staff') = 'array' then
    for s in select x from jsonb_array_elements(d -> 'staff') as t(x) loop
      if p ->> 'pay'    = 'none' then s := s - 'wage' - 'salary'; end if;
      if p ->> 'skills' = 'none'    then s := s - 'skills' - 'train' - 'ovr'; end if;
      if p ->> 'skills' = 'overall' then s := s - 'skills' - 'train'; end if;   -- overall puanı (ovr) kalır
      staff := staff || jsonb_build_array(s);
    end loop;
    d := jsonb_set(d, '{staff}', staff);
  end if;
  return d;
end $$;

-- Bir anahtarı kaynakta varsa hedefe kopyala
create or replace function public.take_key(dst jsonb, src jsonb, k text)
returns jsonb language sql immutable set search_path = '' as $$
  select case when src ? k then jsonb_set(dst, array[k], src -> k, true) else dst end
$$;

-- 3. Okuma
create or replace function public.state_load()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare me public.editors; p jsonb; v_data jsonb; v_ts timestamptz;
begin
  me := public.me_editor();
  if me.email is null then raise exception 'Bu e-postanın erişimi yok' using errcode = '42501'; end if;
  p := public.eff_perms(me);
  select a.data, a.updated_at into v_data, v_ts from public.app_state a where a.id = 'main';
  return jsonb_build_object(
    'data',       public.strip_state(v_data, p),
    'updated_at', v_ts,
    'me', jsonb_build_object('email', me.email, 'name', me.name, 'role', me.role,
                             'is_admin', me.is_admin, 'perms', p));
end $$;

-- 4. Yazma: sadece düzenleme yetkisi olan bölümler kaydedilir
create or replace function public.state_save(p_data jsonb)
returns timestamptz language plpgsql volatile security definer set search_path = '' as $$
declare me public.editors; p jsonb; cur jsonb; res jsonb; k text; ts timestamptz := now();
        s jsonb; o jsonb; staff jsonb := '[]'::jsonb;
begin
  me := public.me_editor();
  if me.email is null then raise exception 'Bu e-postanın erişimi yok' using errcode = '42501'; end if;
  p := public.eff_perms(me);
  select a.data into cur from public.app_state a where a.id = 'main' for update;

  if me.is_admin then
    insert into public.app_state(id, data, updated_at, updated_by) values ('main', p_data, ts, me.email)
      on conflict (id) do update set data = excluded.data, updated_at = ts, updated_by = me.email;
    return ts;
  end if;
  if cur is null then raise exception 'Henüz veri yok — önce admin yüklemeli' using errcode = '42501'; end if;

  res := cur;
  if p ->> 'program' = 'edit' then
    foreach k in array array['schedule','week','diag','tolerate','otWeek','backupSlots','fill'] loop
      res := public.take_key(res, p_data, k); end loop;
  end if;
  if p ->> 'avail' = 'edit' then
    foreach k in array array['avail','availTime','availEnd'] loop res := public.take_key(res, p_data, k); end loop;
  end if;
  if p ->> 'rules' = 'edit' then
    foreach k in array array['directives','shifts','req','kitchen','dish','rotation','closeGroup','skillWeights','softShare'] loop
      res := public.take_key(res, p_data, k); end loop;
  end if;
  if p ->> 'pay' = 'edit' then
    foreach k in array array['sales','actual','targetPct','burdenPct','includeSalary'] loop
      res := public.take_key(res, p_data, k); end loop;
  end if;
  if p ->> 'arch' = 'edit' then res := public.take_key(res, p_data, 'history'); end if;
  foreach k in array array['fixes','rulesVersion'] loop res := public.take_key(res, p_data, k); end loop;

  -- Ekip: kişi listesi ve alanlar yetkiye göre birleştirilir
  if jsonb_typeof(p_data -> 'staff') = 'array' and jsonb_typeof(cur -> 'staff') = 'array' then
    if p ->> 'team' = 'edit' then
      for s in select x from jsonb_array_elements(p_data -> 'staff') as t(x) loop
        select x into o from jsonb_array_elements(cur -> 'staff') as t(x) where x ->> 'id' = s ->> 'id' limit 1;
        if p ->> 'pay' <> 'edit' then
          s := (s - 'wage' - 'salary') || coalesce(jsonb_strip_nulls(jsonb_build_object('wage', o -> 'wage', 'salary', o -> 'salary')), '{}'::jsonb);
        end if;
        if p ->> 'skills' <> 'edit' then
          s := (s - 'skills' - 'train' - 'ovr') || coalesce(jsonb_strip_nulls(jsonb_build_object('skills', o -> 'skills', 'train', o -> 'train', 'ovr', o -> 'ovr')), '{}'::jsonb);
        end if;
        staff := staff || jsonb_build_array(s);
      end loop;
    else
      for o in select x from jsonb_array_elements(cur -> 'staff') as t(x) loop
        select x into s from jsonb_array_elements(p_data -> 'staff') as t(x) where x ->> 'id' = o ->> 'id' limit 1;
        if s is not null then
          if p ->> 'pay' = 'edit' then
            o := o || jsonb_strip_nulls(jsonb_build_object('wage', s -> 'wage', 'salary', s -> 'salary'));
          end if;
          if p ->> 'skills' = 'edit' then
            o := o || jsonb_strip_nulls(jsonb_build_object('skills', s -> 'skills', 'train', s -> 'train', 'ovr', s -> 'ovr'));
          end if;
        end if;
        staff := staff || jsonb_build_array(o);
        s := null;
      end loop;
    end if;
    res := jsonb_set(res, '{staff}', staff);
  end if;

  update public.app_state set data = res, updated_at = ts, updated_by = me.email where id = 'main';
  return ts;
end $$;

revoke all on function public.me_editor(), public.is_admin(), public.state_load(), public.state_save(jsonb) from public, anon;
grant execute on function public.me_editor(), public.is_admin(), public.state_load(), public.state_save(jsonb) to authenticated;

-- 5. Tablo erişimi: veri sadece fonksiyonlar üzerinden; editors'ı sadece admin yönetir
drop policy if exists "editors read"   on public.app_state;
drop policy if exists "editors insert" on public.app_state;
drop policy if exists "editors update" on public.app_state;
drop policy if exists "admin all"      on public.app_state;
create policy "admin all" on public.app_state for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists "editors read history" on public.app_state_history;
drop policy if exists "admin read history"   on public.app_state_history;
create policy "admin read history" on public.app_state_history for select to authenticated using (public.is_admin());

drop policy if exists "admin manage editors" on public.editors;
create policy "admin manage editors" on public.editors for all to authenticated
  using (public.is_admin()) with check (public.is_admin());
grant select, insert, update, delete on public.editors to authenticated;
