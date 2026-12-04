-- Auto Schedule: kim çevrimiçi, en son ne zaman girdi.
-- Supabase > SQL Editor > New snippet > yapıştır > Run. Tekrar çalıştırmak güvenli.
-- Uygulama açıkken her kişi ~45 saniyede bir "buradayım" der; admin Erişim sayfasında
-- ve başlıkta kimin çevrimiçi olduğunu, hangi sekmede olduğunu ve son görülmesini görür.

alter table public.editors add column if not exists last_seen timestamptz;
alter table public.editors add column if not exists last_tab  text;

create or replace function public.touch_me(p_tab text default null)
returns void language sql volatile security definer set search_path = '' as $$
  update public.editors
     set last_seen = now(), last_tab = coalesce(p_tab, last_tab)
   where lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
$$;

revoke all on function public.touch_me(text) from public, anon;
grant execute on function public.touch_me(text) to authenticated;
