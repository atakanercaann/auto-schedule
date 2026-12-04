-- Auto Schedule: uygulama içi mesajlaşma (admin ↔ ekip).
-- Supabase > SQL Editor > New snippet > yapıştır > Run. Tekrar çalıştırmak güvenli.
-- Admin erişim verdiği herkesle yazışır; diğerleri sadece admin(ler)le yazışır.
-- Mesajlar sadece bu fonksiyonlardan geçer; tabloya doğrudan erişim yoktur.

alter table public.editors add column if not exists last_seen timestamptz;

create table if not exists public.messages (
  id         bigserial primary key,
  from_email text not null,
  to_email   text not null,
  body       text not null check (char_length(body) between 1 and 4000),
  created_at timestamptz not null default now(),
  read_at    timestamptz
);
create index if not exists messages_to_from on public.messages (lower(to_email), lower(from_email), created_at desc);
alter table public.messages enable row level security;
revoke all on public.messages from anon, authenticated;

create or replace function public.my_email()
returns text language sql stable set search_path = '' as $$
  select lower(coalesce(auth.jwt() ->> 'email', ''))
$$;

-- İki kişi yazışabilir mi: ikisi de listede, biri admin, kendisi değil
create or replace function public.chat_allowed(p_other text)
returns boolean language sql stable security definer set search_path = '' as $$
  select lower(p_other) <> public.my_email()
     and exists (select 1 from public.editors a where lower(a.email) = public.my_email())
     and exists (select 1 from public.editors b where lower(b.email) = lower(p_other))
     and ( (select a.is_admin from public.editors a where lower(a.email) = public.my_email())
        or (select b.is_admin from public.editors b where lower(b.email) = lower(p_other)) )
$$;

-- Yazışabileceğim kişiler: isim, çevrimiçi bilgisi, okunmamış sayısı, son mesaj
create or replace function public.chat_contacts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare me text := public.my_email(); r jsonb;
begin
  if not exists (select 1 from public.editors e where lower(e.email) = me) then
    raise exception 'Bu e-postanın erişimi yok' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(x order by x->>'last_at' desc nulls last, x->>'name'), '[]'::jsonb) into r from (
    select jsonb_build_object(
      'email', lower(e.email), 'name', coalesce(e.name, e.email), 'is_admin', e.is_admin, 'last_seen', e.last_seen,
      'unread', (select count(*) from public.messages m
                  where lower(m.to_email) = me and lower(m.from_email) = lower(e.email) and m.read_at is null),
      'last_body', lm.body, 'last_at', lm.created_at, 'last_mine', lower(lm.from_email) = me) as x
    from public.editors e
    left join lateral (
      select m.body, m.created_at, m.from_email from public.messages m
       where (lower(m.from_email) = me and lower(m.to_email) = lower(e.email))
          or (lower(m.to_email) = me and lower(m.from_email) = lower(e.email))
       order by m.created_at desc limit 1) lm on true
    where public.chat_allowed(e.email)
  ) q;
  return r;
end $$;

-- Bir kişiyle yazışma (son 200 mesaj); açınca gelenler okundu olur
create or replace function public.chat_thread(p_with text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare me text := public.my_email(); r jsonb;
begin
  if not public.chat_allowed(p_with) then raise exception 'Bu kişiyle yazışamazsın' using errcode = '42501'; end if;
  update public.messages set read_at = now()
   where lower(to_email) = me and lower(from_email) = lower(p_with) and read_at is null;
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'mine', lower(from_email) = me, 'body', body,
           'at', created_at, 'read', read_at is not null) order by created_at), '[]'::jsonb) into r
    from (select * from public.messages m
           where (lower(m.from_email) = me and lower(m.to_email) = lower(p_with))
              or (lower(m.to_email) = me and lower(m.from_email) = lower(p_with))
           order by m.created_at desc limit 200) t;
  return r;
end $$;

create or replace function public.chat_send(p_to text, p_body text)
returns bigint language plpgsql volatile security definer set search_path = '' as $$
declare v_id bigint; b text := btrim(coalesce(p_body, ''));
begin
  if not public.chat_allowed(p_to) then raise exception 'Bu kişiye yazamazsın' using errcode = '42501'; end if;
  if b = '' then raise exception 'Boş mesaj' using errcode = '22023'; end if;
  insert into public.messages(from_email, to_email, body) values (public.my_email(), lower(p_to), left(b, 4000))
    returning id into v_id;
  return v_id;
end $$;

revoke all on function public.chat_allowed(text), public.chat_contacts(), public.chat_thread(text), public.chat_send(text, text) from public, anon;
grant execute on function public.chat_contacts(), public.chat_thread(text), public.chat_send(text, text) to authenticated;
