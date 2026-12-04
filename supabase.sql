-- =====================================================================
-- PRAÇA — backend no Supabase (Auth + Postgres + Realtime)
-- Como usar: Supabase → SQL Editor → New query → cole TUDO → Run.
-- Pode rodar de novo sem problema (é idempotente).
-- Segurança: toda regra fica aqui (RLS). A chave "anon/publishable" do
-- config.js pode ficar pública; NUNCA coloque a service_role no site.
-- =====================================================================
create extension if not exists pgcrypto;

-- ---------- TABELAS ----------
create table if not exists public.profiles(
  id uuid primary key references auth.users on delete cascade,
  name text not null default 'Morador' check (char_length(name) between 1 and 60),
  color text not null default '#4F6BD8' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  addr text check (char_length(addr) <= 160),
  created_at timestamptz not null default now()
);

create table if not exists public.stores(
  id uuid primary key default gen_random_uuid(),
  owner uuid not null unique references public.profiles on delete cascade,
  name text not null check (char_length(name) between 1 and 40),
  cat text not null default 'Outros' check (char_length(cat) <= 20),
  e text not null default '🛒' check (char_length(e) <= 8),
  color text not null default '#1A4FB8' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  fee numeric(8,2) not null default 0 check (fee >= 0 and fee < 1000),
  eta text not null default '30–45 min' check (char_length(eta) <= 20),
  descr text not null default '' check (char_length(descr) <= 140),
  rating numeric(2,1) not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.products(
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores on delete cascade,
  n text not null check (char_length(n) between 1 and 50),
  u text not null default 'unidade' check (char_length(u) <= 25),
  e text not null default '🛒' check (char_length(e) <= 8),
  price numeric(10,2) not null check (price > 0 and price < 1000000),
  old numeric(10,2) check (old is null or old > price),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.posts(
  id uuid primary key default gen_random_uuid(),
  author uuid not null references public.profiles on delete cascade,
  by_id uuid not null,               -- quem aparece no post: a pessoa ou a loja dela
  text text not null default '' check (char_length(text) <= 1000),
  product_id uuid references public.products on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.likes(
  post_id uuid not null references public.posts on delete cascade,
  user_id uuid not null references public.profiles on delete cascade,
  primary key (post_id, user_id)
);

create table if not exists public.comments(
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts on delete cascade,
  author uuid not null references public.profiles on delete cascade,
  text text not null check (char_length(text) between 1 and 500),
  created_at timestamptz not null default now()
);

create table if not exists public.messages(
  id uuid primary key default gen_random_uuid(),
  from_id uuid not null,             -- pessoa ou loja
  to_id uuid not null,
  text text not null check (char_length(text) between 1 and 2000),
  read boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists messages_to_idx on public.messages(to_id);
create index if not exists messages_from_idx on public.messages(from_id);

create table if not exists public.orders(
  id uuid primary key default gen_random_uuid(),
  n int not null,
  store_id uuid not null references public.stores on delete cascade,
  buyer uuid not null references public.profiles on delete cascade,
  items jsonb not null,
  status text not null default 'novo' check (status in ('novo','preparando','saiu','entregue','cancelado')),
  pay text not null check (pay in ('Pix','Cartão','Na entrega')),
  addr text not null default '—',
  fee numeric(8,2) not null default 0,
  total numeric(12,2) not null,
  created_at timestamptz not null default now()
);

-- ---------- FUNÇÕES AUXILIARES ----------
create or replace function public.owns_store(s uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from stores where id = s and owner = auth.uid())
$$;

create or replace function public.is_me_or_my_store(x uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select x = auth.uid() or exists(select 1 from stores where id = x and owner = auth.uid())
$$;

-- perfil criado automaticamente no cadastro
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles(id, name, color) values (
    new.id,
    left(coalesce(nullif(trim(new.raw_user_meta_data->>'name'), ''), split_part(new.email, '@', 1), 'Morador'), 60),
    (array['#4F6BD8','#E57373','#4DB6AC','#BA68C8','#FFB74D','#64B5F6','#F28B6C'])[1 + floor(random() * 7)::int]
  ) on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- pedido: preço calculado NO SERVIDOR a partir dos produtos (cliente não manda preço)
create or replace function public.place_order(p_store uuid, p_items jsonb, p_pay text, p_addr text) returns uuid
language plpgsql security definer set search_path = public as $$
declare s stores; it jsonb; pr products; q int; lines jsonb := '[]'::jsonb; sub numeric := 0; oid uuid; num int;
begin
  if auth.uid() is null then raise exception 'Faça login para comprar'; end if;
  select * into s from stores where id = p_store;
  if not found then raise exception 'Loja não encontrada'; end if;
  if p_pay not in ('Pix','Cartão','Na entrega') then raise exception 'Forma de pagamento inválida'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'Itens inválidos';
  end if;
  for it in select * from jsonb_array_elements(p_items) loop
    q := (it->>'q')::int;
    if q is null or q < 1 or q > 99 then raise exception 'Quantidade inválida'; end if;
    select * into pr from products where id = (it->>'p')::uuid and store_id = p_store and active;
    if not found then raise exception 'Um produto ficou indisponível — confira o carrinho'; end if;
    lines := lines || jsonb_build_object('n', pr.n, 'e', pr.e, 'price', pr.price, 'q', q);
    sub := sub + pr.price * q;
  end loop;
  num := 1000 + floor(random() * 9000)::int;
  insert into orders(n, store_id, buyer, items, status, pay, addr, fee, total)
    values (num, p_store, auth.uid(), lines, 'novo', p_pay,
            left(coalesce(nullif(trim(p_addr), ''), '—'), 160), s.fee, sub + s.fee)
    returning id into oid;
  insert into messages(from_id, to_id, text) values (p_store, auth.uid(),
    format(E'Oi! Recebemos seu pedido #%s 🎉\n%s\nPagamento: %s. Previsão: %s 🛵', num,
      (select string_agg((x->>'q') || 'x ' || (x->>'n'), ', ') from jsonb_array_elements(lines) x),
      p_pay, s.eta));
  return oid;
end $$;

-- lojista avança o status; o cliente recebe mensagem automática
create or replace function public.set_order_status(p_order uuid, p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare o orders; nxt text; msg text;
begin
  select * into o from orders where id = p_order for update;
  if not found or not owns_store(o.store_id) then raise exception 'Sem permissão'; end if;
  nxt := case o.status when 'novo' then 'preparando' when 'preparando' then 'saiu' when 'saiu' then 'entregue' end;
  if not (p_status = nxt or (p_status = 'cancelado' and o.status = 'novo')) then
    raise exception 'Mudança de status inválida';
  end if;
  update orders set status = p_status where id = p_order;
  msg := case p_status
    when 'preparando' then 'Seu pedido #{n} foi aceito e já está sendo preparado 👩‍🍳'
    when 'saiu'       then 'Seu pedido #{n} saiu para entrega! 🛵'
    when 'entregue'   then 'Pedido #{n} entregue. Bom proveito! Avalia a gente depois 💛'
    when 'cancelado'  then 'Infelizmente precisamos cancelar o pedido #{n}. Desculpe 🙏' end;
  insert into messages(from_id, to_id, text) values (o.store_id, o.buyer, replace(msg, '{n}', o.n::text));
end $$;

-- marca como lidas as mensagens de uma conversa (como pessoa ou como loja)
create or replace function public.mark_read(p_actor uuid, p_other uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_me_or_my_store(p_actor) then raise exception 'Sem permissão'; end if;
  update messages set read = true where to_id = p_actor and from_id = p_other and not read;
end $$;

revoke execute on function public.handle_new_user() from public, anon, authenticated;
revoke execute on function public.place_order(uuid, jsonb, text, text) from public, anon;
revoke execute on function public.set_order_status(uuid, text) from public, anon;
revoke execute on function public.mark_read(uuid, uuid) from public, anon;
grant execute on function public.place_order(uuid, jsonb, text, text) to authenticated;
grant execute on function public.set_order_status(uuid, text) to authenticated;
grant execute on function public.mark_read(uuid, uuid) to authenticated;

-- ---------- PERMISSÕES (RLS) ----------
alter table public.profiles enable row level security;
alter table public.stores   enable row level security;
alter table public.products enable row level security;
alter table public.posts    enable row level security;
alter table public.likes    enable row level security;
alter table public.comments enable row level security;
alter table public.messages enable row level security;
alter table public.orders   enable row level security;

-- visitantes sem login não leem nada; colunas sensíveis só via funções acima
revoke all on public.profiles, public.stores, public.products, public.posts,
              public.likes, public.comments, public.messages, public.orders from anon;
revoke insert, update, delete on public.messages, public.orders from authenticated;
grant insert on public.messages to authenticated;
revoke update on public.profiles, public.stores, public.products from authenticated;
grant update (name, color, addr) on public.profiles to authenticated;
grant update (name, cat, e, color, fee, eta, descr) on public.stores to authenticated;
grant update (n, u, e, price, old, active) on public.products to authenticated;

do $$ declare t text; begin
  foreach t in array array['profiles','stores','products','posts','likes','comments','messages','orders'] loop
    execute format('drop policy if exists "ler" on public.%I', t);
  end loop;
end $$;

create policy "ler" on public.profiles for select to authenticated using (true);
drop policy if exists "criar o meu" on public.profiles;
create policy "criar o meu" on public.profiles for insert to authenticated with check (id = auth.uid());
drop policy if exists "editar o meu" on public.profiles;
create policy "editar o meu" on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

create policy "ler" on public.stores for select to authenticated using (true);
drop policy if exists "abrir a minha" on public.stores;
create policy "abrir a minha" on public.stores for insert to authenticated with check (owner = auth.uid());
drop policy if exists "editar a minha" on public.stores;
create policy "editar a minha" on public.stores for update to authenticated using (owner = auth.uid()) with check (owner = auth.uid());
drop policy if exists "fechar a minha" on public.stores;
create policy "fechar a minha" on public.stores for delete to authenticated using (owner = auth.uid());

create policy "ler" on public.products for select to authenticated using (true);
drop policy if exists "dono gerencia" on public.products;
create policy "dono gerencia" on public.products for all to authenticated
  using (public.owns_store(store_id)) with check (public.owns_store(store_id));

create policy "ler" on public.posts for select to authenticated using (true);
drop policy if exists "postar" on public.posts;
create policy "postar" on public.posts for insert to authenticated
  with check (author = auth.uid() and public.is_me_or_my_store(by_id));
drop policy if exists "apagar o meu" on public.posts;
create policy "apagar o meu" on public.posts for delete to authenticated using (author = auth.uid());

create policy "ler" on public.likes for select to authenticated using (true);
drop policy if exists "curtir" on public.likes;
create policy "curtir" on public.likes for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "descurtir" on public.likes;
create policy "descurtir" on public.likes for delete to authenticated using (user_id = auth.uid());

create policy "ler" on public.comments for select to authenticated using (true);
drop policy if exists "comentar" on public.comments;
create policy "comentar" on public.comments for insert to authenticated with check (author = auth.uid());
drop policy if exists "apagar o meu" on public.comments;
create policy "apagar o meu" on public.comments for delete to authenticated using (author = auth.uid());

-- mensagens: só quem está na conversa (a pessoa ou o dono da loja) lê
create policy "ler" on public.messages for select to authenticated
  using (public.is_me_or_my_store(from_id) or public.is_me_or_my_store(to_id));
drop policy if exists "enviar" on public.messages;
create policy "enviar" on public.messages for insert to authenticated
  with check (public.is_me_or_my_store(from_id) and from_id <> to_id and read = false
    and (exists(select 1 from public.profiles where id = to_id) or exists(select 1 from public.stores where id = to_id)));

-- pedidos: comprador e lojista leem; criar/alterar só pelas funções
create policy "ler" on public.orders for select to authenticated
  using (buyer = auth.uid() or public.owns_store(store_id));

-- ---------- TEMPO REAL ----------
do $$ declare t text; begin
  foreach t in array array['profiles','stores','products','posts','likes','comments','messages','orders'] loop
    if not exists (select 1 from pg_publication_tables
                   where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;
