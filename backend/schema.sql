-- =====================================================================
-- Ativa HUB · estrutura do banco (Supabase / PostgreSQL)
-- Rode este arquivo inteiro no Supabase: SQL Editor → New query → Run.
-- Pode rodar de novo sem problema: ele não apaga dados existentes.
-- =====================================================================

-- ---------- Exercícios (base padrão + criados pelo personal) ----------
create table if not exists public.exercises (
  id          text primary key,
  name        text not null check (length(trim(name)) > 0),
  grp         text not null,
  equip       text not null,
  custom      boolean not null default false,
  created_at  timestamptz not null default now()
);

-- ---------- Alunos ----------
create table if not exists public.students (
  id          text primary key,
  name        text not null check (length(trim(name)) > 0),
  slot        smallint not null check (slot between 0 and 23),       -- hora de início (ex.: 17 = 17h–18h)
  days        smallint[] not null default '{}',                       -- 0=dom … 6=sáb
  age         smallint check (age between 5 and 110),
  cm          text[] not null default '{}',                           -- comorbidades da lista
  cm_other    text not null default '',                               -- comorbidade "Outro"
  photo_path  text,                                                   -- caminho no Storage (bucket "fotos")
  last_ficha  char(1) check (last_ficha in ('A','B','C','D','E')),    -- última ficha concluída
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists students_name_idx on public.students (lower(name));
create index if not exists students_slot_idx on public.students (slot);

-- ---------- Histórico de peso (guardado por 12 meses) ----------
create table if not exists public.weights (
  student_id  text not null references public.students(id) on delete cascade,
  d           date not null,
  kg          numeric(5,1) not null check (kg > 0 and kg < 400),
  primary key (student_id, d)
);

-- ---------- Fichas de treino (A a E por aluno) ----------
-- items: [{"ex":"e12","sets":"3","reps":"12","obs":""}, ...]
create table if not exists public.fichas (
  student_id  text not null references public.students(id) on delete cascade,
  letter      char(1) not null check (letter in ('A','B','C','D','E')),
  name        text not null default '',
  items       jsonb not null default '[]'::jsonb check (jsonb_typeof(items) = 'array'),
  primary key (student_id, letter)
);

-- ---------- HUB: quem está na academia agora (máx. 15) ----------
create table if not exists public.hub (
  student_id   text primary key references public.students(id) on delete cascade,
  added_at     timestamptz not null default now(),
  ficha        char(1) check (ficha in ('A','B','C','D','E')),
  done         jsonb not null default '{}'::jsonb,   -- {"B":{"0":1,"2":1}}
  loads        jsonb not null default '{}'::jsonb,   -- {"B:0":"20"}
  ext          numeric(6,2) not null default 0,      -- blocos de +10 min
  finished_at  timestamptz
);

-- Limite de 15 pessoas no HUB, garantido pelo banco (vale para todos os tablets)
create or replace function public.hub_limit() returns trigger
language plpgsql as $$
begin
  if (select count(*) from public.hub where student_id <> new.student_id) >= 15 then
    raise exception 'HUB cheio (15/15)' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists hub_limit_trg on public.hub;
create trigger hub_limit_trg before insert on public.hub
  for each row execute function public.hub_limit();

-- updated_at automático
create or replace function public.touch() returns trigger
language plpgsql as $$ begin new.updated_at = now(); return new; end $$;
drop trigger if exists students_touch on public.students;
create trigger students_touch before update on public.students
  for each row execute function public.touch();

-- Apaga pesos com mais de 12 meses (o app chama ao salvar; pode rodar manualmente)
create or replace function public.prune_weights() returns void
language sql as $$ delete from public.weights where d < current_date - interval '365 days' $$;
-- (roda com as permissões de quem chama, então também respeita a RLS)

-- ---------- Equipe autorizada ----------
-- Só os e-mails desta tabela conseguem ver ou mudar dados, mesmo que alguém
-- crie uma conta por fora. Cadastre o e-mail da academia no final do arquivo.
create table if not exists public.equipe (
  email text primary key check (email = lower(email))
);
alter table public.equipe enable row level security;
drop policy if exists "equipe_ve_a_si" on public.equipe;
create policy "equipe_ve_a_si" on public.equipe for select to authenticated
  using (email = lower(coalesce(auth.jwt() ->> 'email', '')));

create or replace function public.is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.equipe
                 where email = lower(coalesce(auth.jwt() ->> 'email', '')))
$$;
grant execute on function public.is_staff() to authenticated;

-- ---------- Segurança (RLS): só a equipe autorizada acessa ----------
alter table public.exercises enable row level security;
alter table public.students  enable row level security;
alter table public.weights   enable row level security;
alter table public.fichas    enable row level security;
alter table public.hub       enable row level security;

do $$
declare t text;
begin
  foreach t in array array['exercises','students','weights','fichas','hub'] loop
    execute format('drop policy if exists "academia_acesso_total" on public.%I', t);
    execute format('create policy "academia_acesso_total" on public.%I for all to authenticated using (public.is_staff()) with check (public.is_staff())', t);
  end loop;
end $$;

grant execute on function public.prune_weights() to authenticated;

-- ---------- Tempo real: mudanças aparecem em todos os tablets ----------
do $$
declare t text;
begin
  foreach t in array array['exercises','students','weights','fichas','hub'] loop
    if not exists (select 1 from pg_publication_tables
                   where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- ---------- Fotos dos alunos (bucket privado) ----------
insert into storage.buckets (id, name, public)
values ('fotos', 'fotos', false)
on conflict (id) do nothing;

drop policy if exists "fotos_ler"     on storage.objects;
drop policy if exists "fotos_enviar"  on storage.objects;
drop policy if exists "fotos_trocar"  on storage.objects;
drop policy if exists "fotos_apagar"  on storage.objects;
create policy "fotos_ler"    on storage.objects for select to authenticated using (bucket_id = 'fotos' and public.is_staff());
create policy "fotos_enviar" on storage.objects for insert to authenticated with check (bucket_id = 'fotos' and public.is_staff());
create policy "fotos_trocar" on storage.objects for update to authenticated using (bucket_id = 'fotos' and public.is_staff());
create policy "fotos_apagar" on storage.objects for delete to authenticated using (bucket_id = 'fotos' and public.is_staff());

-- =====================================================================
-- ÚLTIMO PASSO: troque pelo e-mail da conta da academia e rode esta linha.
-- (Repita para cada e-mail que puder entrar no app.)
-- insert into public.equipe (email) values ('recepcao@ativastudio.com.br') on conflict do nothing;
-- =====================================================================
