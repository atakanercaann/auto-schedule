-- Auto Schedule: bulut kaydı, erişim kuralları ve otomatik yedek.
-- Supabase > SQL Editor > New query > yapıştır > EN ALTTAKİ e-postayı kendininkiyle değiştir > Run.
-- Tekrar çalıştırmak güvenli: eksikleri oluşturur, kuralları yeniler, veriye dokunmaz.

-- 1. Uygulamanın tüm verisi tek satırda (id = 'main')
create table if not exists public.app_state (
  id         text primary key,
  data       jsonb not null,
  updated_at timestamptz not null default now(),
  updated_by text
);

-- 2. Uygulamayı kullanabilecek kişiler (e-posta listesi)
create table if not exists public.editors (
  email text primary key
);

-- 3. Otomatik yedek: her kayıtta, son yedek 1 saatten eskiyse önceki hali saklanır (60 gün tutulur)
create table if not exists public.app_state_history (
  id         bigserial primary key,
  state_id   text not null,
  data       jsonb not null,
  saved_at   timestamptz not null default now(),
  updated_by text
);

create or replace function public.app_state_snapshot()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if not exists (
    select 1 from public.app_state_history h
     where h.state_id = old.id and h.saved_at > now() - interval '1 hour'
  ) then
    insert into public.app_state_history(state_id, data, updated_by)
    values (old.id, old.data, old.updated_by);
    delete from public.app_state_history where saved_at < now() - interval '60 days';
  end if;
  return new;
end $$;

drop trigger if exists app_state_snapshot on public.app_state;
create trigger app_state_snapshot before update on public.app_state
  for each row execute function public.app_state_snapshot();

-- 4. Erişim: sadece giriş yapmış ve editors listesinde olanlar
create or replace function public.is_editor()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.editors e
     where lower(e.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  )
$$;
revoke all on function public.is_editor() from public, anon;
grant execute on function public.is_editor() to authenticated, service_role;

alter table public.app_state         enable row level security;
alter table public.editors           enable row level security;
alter table public.app_state_history enable row level security;

drop policy if exists "editors read"   on public.app_state;
drop policy if exists "editors insert" on public.app_state;
drop policy if exists "editors update" on public.app_state;
create policy "editors read"   on public.app_state for select to authenticated using (public.is_editor());
create policy "editors insert" on public.app_state for insert to authenticated with check (public.is_editor());
create policy "editors update" on public.app_state for update to authenticated
  using (public.is_editor()) with check (public.is_editor());

drop policy if exists "editors read history" on public.app_state_history;
create policy "editors read history" on public.app_state_history for select to authenticated using (public.is_editor());
-- editors tablosuna uygulamadan erişim yok; listeyi sadece Supabase panelinden değiştirirsin.

revoke all on public.app_state, public.editors, public.app_state_history from anon;

-- 5. Kendi e-postanı yaz (başkasını eklemek için satırı çoğalt)
insert into public.editors(email) values ('BURAYA-EPOSTAN@ornek.com') on conflict do nothing;
