-- Auto Schedule: beceri puanları için 'Sadece overall' seviyesi.
-- 02_access.sql'i daha önce çalıştırdıysan bunu da bir kez çalıştır (Run). Tekrar çalıştırmak güvenli.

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
