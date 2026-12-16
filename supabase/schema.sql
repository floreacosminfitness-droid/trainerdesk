-- TrainerDesk: schema v1
create extension if not exists pgcrypto;

-- Profilul antrenorului (1:1 cu auth.users)
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null default 'Antrenor',
  slug text unique not null,
  cancel_hours int not null default 12 check (cancel_hours between 0 and 72),
  capacity int not null default 2 check (capacity between 1 and 30),
  slot_min int not null default 60 check (slot_min in (30,45,60,90)),
  hours jsonb not null default '{"0":{"on":false,"r":[["09:00","13:00"]]},"1":{"on":true,"r":[["07:00","10:00"],["16:00","21:00"]]},"2":{"on":true,"r":[["07:00","10:00"],["16:00","21:00"]]},"3":{"on":true,"r":[["07:00","10:00"],["16:00","21:00"]]},"4":{"on":true,"r":[["07:00","10:00"],["16:00","21:00"]]},"5":{"on":true,"r":[["07:00","10:00"],["16:00","20:00"]]},"6":{"on":true,"r":[["09:00","13:00"]]}}',
  created_at timestamptz not null default now()
);

create table if not exists public.package_types (
  id uuid primary key default gen_random_uuid(),
  trainer_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  name text not null,
  sessions int not null check (sessions > 0),
  price numeric(10,2) not null default 0,
  days int not null default 45 check (days > 0),
  created_at timestamptz not null default now()
);

create table if not exists public.clients (
  id uuid primary key default gen_random_uuid(),
  trainer_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  name text not null,
  phone text not null default '',
  email text not null default '',
  note text not null default '',
  created_at timestamptz not null default now()
);
create index if not exists clients_trainer_idx on public.clients(trainer_id);
create unique index if not exists clients_trainer_phone_uq on public.clients(trainer_id, regexp_replace(phone,'\D','','g')) where phone <> '';

create table if not exists public.packs (
  id uuid primary key default gen_random_uuid(),
  trainer_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  client_id uuid not null references public.clients(id) on delete cascade,
  type_id uuid references public.package_types(id) on delete set null,
  name text not null,
  sessions int not null check (sessions > 0),
  price numeric(10,2) not null default 0,
  start_date date not null default current_date,
  expires date not null,
  due date not null default current_date,
  paid boolean not null default false,
  paid_at date,
  method text check (method in ('cash','transfer','card')),
  created_at timestamptz not null default now()
);
create index if not exists packs_trainer_idx on public.packs(trainer_id);
create index if not exists packs_client_idx on public.packs(client_id);

create table if not exists public.appts (
  id uuid primary key default gen_random_uuid(),
  trainer_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  client_id uuid not null references public.clients(id) on delete cascade,
  pack_id uuid references public.packs(id) on delete set null,
  date date not null,
  time text not null check (time ~ '^\d{2}:\d{2}$'),
  status text not null default 'programata' check (status in ('programata','confirmata','efectuata','anulata','anulata_tarziu','absent')),
  source text not null default 'antrenor' check (source in ('antrenor','link')),
  created_at timestamptz not null default now()
);
create index if not exists appts_trainer_date_idx on public.appts(trainer_id, date);

-- Abonamente pentru notificări push (antrenori acum, clienți mai târziu)
create table if not exists public.push_subs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  endpoint text unique not null,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);

-- RLS: fiecare antrenor vede și modifică doar datele lui
alter table public.profiles enable row level security;
alter table public.package_types enable row level security;
alter table public.clients enable row level security;
alter table public.packs enable row level security;
alter table public.appts enable row level security;
alter table public.push_subs enable row level security;

drop policy if exists own_profile on public.profiles;
create policy own_profile on public.profiles for all to authenticated using (id = auth.uid()) with check (id = auth.uid());
drop policy if exists own_types on public.package_types;
create policy own_types on public.package_types for all to authenticated using (trainer_id = auth.uid()) with check (trainer_id = auth.uid());
drop policy if exists own_clients on public.clients;
create policy own_clients on public.clients for all to authenticated using (trainer_id = auth.uid()) with check (trainer_id = auth.uid());
drop policy if exists own_packs on public.packs;
create policy own_packs on public.packs for all to authenticated using (trainer_id = auth.uid()) with check (trainer_id = auth.uid());
drop policy if exists own_appts on public.appts;
create policy own_appts on public.appts for all to authenticated using (trainer_id = auth.uid()) with check (trainer_id = auth.uid());
drop policy if exists own_push on public.push_subs;
create policy own_push on public.push_subs for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

revoke all on public.profiles, public.package_types, public.clients, public.packs, public.appts, public.push_subs from anon;

-- Profil + pachete implicite la înregistrare
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare base text; s text;
begin
  base := lower(regexp_replace(coalesce(split_part(new.email,'@',1),'antrenor'),'[^a-zA-Z0-9]+','-','g'));
  base := trim(both '-' from base);
  if base = '' then base := 'antrenor'; end if;
  s := base;
  while exists(select 1 from public.profiles where slug = s) loop
    s := base || '-' || substr(md5(random()::text),1,4);
  end loop;
  insert into public.profiles(id, name, slug) values (new.id, coalesce(new.raw_user_meta_data->>'name', initcap(replace(base,'-',' '))), s);
  insert into public.package_types(trainer_id,name,sessions,price,days) values
    (new.id,'Pachet 8 ședințe',8,650,45),(new.id,'Pachet 12 ședințe',12,900,60),(new.id,'Ședință individuală',1,90,14);
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

-- ===== Rezervare publică (fără cont), prin funcții sigure =====
create or replace function public.td_min(t text) returns int language sql immutable as $$
  select split_part(t,':',1)::int*60 + split_part(t,':',2)::int $$;

create or replace function public.public_trainer(p_slug text)
returns table(name text, capacity int, slot_min int, hours jsonb, cancel_hours int)
language sql stable security definer set search_path = public as $$
  select name, capacity, slot_min, hours, cancel_hours from public.profiles where slug = lower(p_slug) $$;

-- Ocupare pe zile, fără nume de clienți
create or replace function public.public_busy(p_slug text, p_from date, p_to date)
returns table(slot_date date, slot_time text)
language sql stable security definer set search_path = public as $$
  select a.date, a.time from public.appts a join public.profiles p on p.id = a.trainer_id
  where p.slug = lower(p_slug) and a.date between p_from and least(p_to, p_from + 31)
    and a.status not in ('anulata','anulata_tarziu') $$;

create or replace function public.public_book(p_slug text, p_name text, p_phone text, p_date date, p_time text)
returns text
language plpgsql security definer set search_path = public as $$
declare pr public.profiles; d jsonb; r jsonb; ok boolean := false; m int; n int; cid uuid; pid uuid; ph text;
begin
  select * into pr from public.profiles where slug = lower(p_slug);
  if pr.id is null then return 'antrenor_inexistent'; end if;
  ph := regexp_replace(coalesce(p_phone,''),'\D','','g');
  if length(trim(coalesce(p_name,''))) < 2 or length(ph) < 9 then return 'date_invalide'; end if;
  if p_time !~ '^\d{2}:\d{2}$' or p_date <= current_date or p_date > current_date + 60 then return 'ora_invalida'; end if;
  m := td_min(p_time);
  d := pr.hours -> (extract(dow from p_date)::int)::text;
  if d is null or not coalesce((d->>'on')::boolean,false) then return 'zi_libera'; end if;
  for r in select * from jsonb_array_elements(d->'r') loop
    if m >= td_min(r->>0) and m + pr.slot_min <= td_min(r->>1) and (m - td_min(r->>0)) % pr.slot_min = 0 then ok := true; end if;
  end loop;
  if not ok then return 'in_afara_programului'; end if;
  perform pg_advisory_xact_lock(hashtext(pr.id::text || p_date::text));
  select count(*) into n from public.appts a where a.trainer_id = pr.id and a.date = p_date
    and a.status not in ('anulata','anulata_tarziu') and abs(td_min(a.time) - m) < pr.slot_min;
  if n >= pr.capacity then return 'plin'; end if;
  select id into cid from public.clients where trainer_id = pr.id and regexp_replace(phone,'\D','','g') = ph limit 1;
  if cid is null then
    insert into public.clients(trainer_id,name,phone) values (pr.id, trim(p_name), trim(p_phone)) returning id into cid;
  end if;
  if exists(select 1 from public.appts a where a.client_id = cid and a.date = p_date and a.time = p_time and a.status not in ('anulata','anulata_tarziu')) then return 'deja_rezervat'; end if;
  select pk.id into pid from public.packs pk where pk.client_id = cid and pk.expires >= p_date
    and pk.sessions > (select count(*) from public.appts x where x.pack_id = pk.id and x.status in ('efectuata','anulata_tarziu','absent'))
    order by pk.start_date desc limit 1;
  insert into public.appts(trainer_id,client_id,pack_id,date,time,status,source) values (pr.id,cid,pid,p_date,p_time,'programata','link');
  return 'ok';
end $$;

revoke all on function public.public_trainer(text), public.public_busy(text,date,date), public.public_book(text,text,text,date,text) from public;
grant execute on function public.public_trainer(text), public.public_busy(text,date,date), public.public_book(text,text,text,date,text) to anon, authenticated;
grant execute on function public.td_min(text) to anon, authenticated;
