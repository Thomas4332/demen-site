-- DE men — migração de segurança (2026-12-07)
-- COMO APLICAR: rodar UMA VEZ no SQL Editor do Supabase (projeto demen-loja).
-- Não é aplicada sozinha pelo deploy do site: o arquivo é só o registro versionado.
-- Tudo aqui usa IF NOT EXISTS / DROP TRIGGER IF EXISTS, então rodar de novo não duplica nada.
--
-- O que esta migração faz:
--   1. Cria a tabela `newsletter` (o site já insere nela, mas ela não estava definida
--      em supabase_setup.sql) com RLS e política só de inclusão — ninguém lê a lista.
--   2. Limite de abuso no SAC (`chamados`): no máximo 5 chamados por contato em 24h.
--   3. Limite de abuso no "Avise-me" (`avisos`): 15 por contato/dia e 500/dia no total
--      (o gatilho `limitar_avisos` era citado num comentário de supabase_setup.sql,
--      mas a função não existia no arquivo).
--   4. NÃO muda a tabela `pedidos`: ela tem RLS ligado e nenhuma política — ou seja,
--      negar tudo por padrão. Isso é intencional: só a Edge Function "pagamento",
--      com a chave service_role, grava nela. Não crie política de leitura nela.
--
-- Depois de rodar: testar SAC, newsletter e "Avise-me" no site e conferir no
-- painel do Supabase (Table Editor) que as linhas entraram.

-- ===== 1. Newsletter: só inclusão, ninguém lê a lista =====
create table if not exists public.newsletter (
  id bigint generated always as identity primary key,
  email text not null check (char_length(email) between 5 and 160),
  nome text check (char_length(nome) <= 80),
  origem text not null default 'site' check (char_length(origem) <= 20),
  consentimento boolean not null default false,
  criado_em timestamptz not null default now(),
  unique (email)
);

alter table public.newsletter enable row level security;

drop policy if exists "newsletter - inscrever" on public.newsletter;
create policy "newsletter - inscrever" on public.newsletter for insert
  to anon, authenticated
  with check (consentimento is true);
-- Sem política de SELECT: nem anon nem authenticated leem a lista.
-- A loja exporta os e-mails pelo painel do Supabase (service_role).

-- ===== 2. Limite de SAC por contato =====
create or replace function public.limitar_chamados() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  n int;
begin
  select count(*) into n from public.chamados
    where contato = new.contato and criado_em > now() - interval '24 hours';
  if n >= 5 then
    raise exception 'limite de atendimentos por dia atingido';
  end if;
  return new;
end $$;
revoke execute on function public.limitar_chamados() from public, anon, authenticated;

drop trigger if exists limitar_chamados on public.chamados;
create trigger limitar_chamados before insert on public.chamados
  for each row execute function public.limitar_chamados();

-- ===== 3. Limite do "Avise-me quando chegar" =====
create or replace function public.limitar_avisos() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  por_contato int;
  total_dia int;
begin
  select count(*) into por_contato from public.avisos
    where contato = new.contato and criado_em > now() - interval '24 hours';
  if por_contato >= 15 then
    raise exception 'limite de avisos por dia atingido';
  end if;
  select count(*) into total_dia from public.avisos
    where criado_em > now() - interval '24 hours';
  if total_dia >= 500 then
    raise exception 'limite de avisos por dia atingido';
  end if;
  return new;
end $$;
revoke execute on function public.limitar_avisos() from public, anon, authenticated;

drop trigger if exists limitar_avisos on public.avisos;
create trigger limitar_avisos before insert on public.avisos
  for each row execute function public.limitar_avisos();
