-- Casa do Combo: banco de dados no Supabase
create schema if not exists privado;

create table public.administradores (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create table public.configuracoes (
  id int primary key check (id = 1),
  dados jsonb not null default '{}'::jsonb
);

create table public.produtos (
  id uuid primary key default gen_random_uuid(),
  nome text not null check (btrim(nome) <> ''),
  codigo text not null default '',
  categoria text not null default '',
  descricao text not null default '',
  cor text not null default '',
  tamanho text not null default '',
  preco_compra numeric(12,2) not null default 0 check (preco_compra >= 0),
  preco_venda numeric(12,2) not null default 0 check (preco_venda >= 0),
  preco_promo numeric(12,2) check (preco_promo >= 0),
  quantidade int not null default 0 check (quantidade >= 0),
  estoque_minimo int not null default 2 check (estoque_minimo >= 0),
  fornecedor text not null default '',
  data_cadastro date not null default ((now() at time zone 'America/Recife')::date),
  fotos jsonb not null default '[]'::jsonb check (jsonb_typeof(fotos) = 'array'),
  visivel boolean not null default true
);

create table public.movimentacoes (
  id uuid primary key default gen_random_uuid(),
  produto_id uuid references public.produtos(id) on delete set null,
  nome text not null,
  tipo text not null check (tipo in ('entrada','saida','ajuste','venda','estorno')),
  quantidade int not null,
  saldo int not null,
  observacao text not null default '',
  data timestamptz not null default now()
);
create index on public.movimentacoes (produto_id);
create index on public.movimentacoes (data desc);

create table public.vendas (
  id uuid primary key default gen_random_uuid(),
  data timestamptz not null default now(),
  pagamento text not null default 'Pix',
  desconto numeric(12,2) not null default 0 check (desconto >= 0),
  observacoes text not null default '',
  total numeric(12,2) not null check (total >= 0)
);

create table public.venda_itens (
  id uuid primary key default gen_random_uuid(),
  venda_id uuid not null references public.vendas(id) on delete cascade,
  produto_id uuid references public.produtos(id) on delete set null,
  nome text not null,
  quantidade int not null check (quantidade > 0),
  preco_unitario numeric(12,2) not null check (preco_unitario >= 0),
  preco_compra numeric(12,2) not null default 0
);
create index on public.venda_itens (venda_id);
create index on public.venda_itens (produto_id);

-- Quem é administrador (fica fora da API pública)
create function privado.is_admin() returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.administradores where user_id = (select auth.uid())) $$;
revoke all on function privado.is_admin() from public;
grant usage on schema privado to authenticated;
grant execute on function privado.is_admin() to authenticated;

-- Permissões: o cliente só lê a vitrine, sem preço de compra nem fornecedor
revoke all on public.administradores, public.configuracoes, public.produtos,
  public.movimentacoes, public.vendas, public.venda_itens from anon, authenticated;
grant select on public.administradores to authenticated;
grant select on public.configuracoes to anon, authenticated;
grant update on public.configuracoes to authenticated;
grant select (id,nome,codigo,categoria,descricao,cor,tamanho,preco_venda,preco_promo,quantidade,data_cadastro,fotos,visivel)
  on public.produtos to anon;
grant select, insert, update, delete on public.produtos to authenticated;
grant select, insert on public.movimentacoes to authenticated;
grant select, insert, update, delete on public.vendas to authenticated;
grant select, insert on public.venda_itens to authenticated;

alter table public.administradores enable row level security;
alter table public.configuracoes enable row level security;
alter table public.produtos enable row level security;
alter table public.movimentacoes enable row level security;
alter table public.vendas enable row level security;
alter table public.venda_itens enable row level security;

create policy ver_o_proprio on public.administradores for select to authenticated
  using (user_id = (select auth.uid()));
create policy ler_config on public.configuracoes for select to anon, authenticated using (true);
create policy admin_edita_config on public.configuracoes for update to authenticated
  using ((select privado.is_admin())) with check ((select privado.is_admin()));
-- produto desativado continua na vitrine, marcado como indisponível
create policy vitrine on public.produtos for select to anon using (true);
create policy admin_produtos on public.produtos for all to authenticated
  using ((select privado.is_admin())) with check ((select privado.is_admin()));
create policy admin_movimentacoes on public.movimentacoes for all to authenticated
  using ((select privado.is_admin())) with check ((select privado.is_admin()));
create policy admin_vendas on public.vendas for all to authenticated
  using ((select privado.is_admin())) with check ((select privado.is_admin()));
create policy admin_venda_itens on public.venda_itens for all to authenticated
  using ((select privado.is_admin())) with check ((select privado.is_admin()));

-- Estoque e vendas
create function public.movimentar_estoque(p_produto uuid, p_tipo text, p_qtd int, p_obs text default '')
returns void language plpgsql security invoker set search_path = ''
as $$
declare p public.produtos%rowtype; novo int;
begin
  if not privado.is_admin() then raise exception 'Sem permissão. Entre novamente.'; end if;
  if p_tipo is null or p_tipo not in ('entrada','saida','ajuste') or p_qtd is null or p_qtd < 0 then
    raise exception 'Movimentação inválida.';
  end if;
  select * into p from public.produtos where id = p_produto for update;
  if not found then raise exception 'Produto não encontrado.'; end if;
  novo := case p_tipo when 'entrada' then p.quantidade + p_qtd when 'saida' then p.quantidade - p_qtd else p_qtd end;
  if novo < 0 then raise exception 'Estoque insuficiente: há %.', p.quantidade; end if;
  update public.produtos set quantidade = novo where id = p.id;
  insert into public.movimentacoes (produto_id, nome, tipo, quantidade, saldo, observacao)
  values (p.id, p.nome, p_tipo, novo - p.quantidade, novo, coalesce(p_obs, ''));
end $$;

create function public.registrar_venda(p_itens jsonb, p_desconto numeric, p_pagamento text, p_obs text, p_data timestamptz)
returns uuid language plpgsql security invoker set search_path = ''
as $$
declare v_id uuid := gen_random_uuid(); v_sub numeric; r record; p public.produtos%rowtype;
begin
  if not privado.is_admin() then raise exception 'Sem permissão. Entre novamente.'; end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Adicione pelo menos um produto.';
  end if;
  if exists (select 1 from jsonb_to_recordset(p_itens) as i(produto_id uuid, quantidade int, preco_unitario numeric)
             where i.produto_id is null or i.quantidade is null or i.quantidade < 1
                or i.preco_unitario is null or i.preco_unitario < 0) then
    raise exception 'Confira quantidades e preços.';
  end if;
  select sum(round(i.quantidade * i.preco_unitario, 2)) into v_sub
    from jsonb_to_recordset(p_itens) as i(quantidade int, preco_unitario numeric);
  if coalesce(p_desconto, 0) < 0 or coalesce(p_desconto, 0) > v_sub then
    raise exception 'O desconto não pode passar do valor da venda.';
  end if;
  insert into public.vendas (id, data, pagamento, desconto, observacoes, total)
  values (v_id, coalesce(p_data, now()), coalesce(p_pagamento, 'Pix'), coalesce(p_desconto, 0),
          coalesce(p_obs, ''), v_sub - coalesce(p_desconto, 0));
  for r in select i.produto_id, sum(i.quantidade)::int as qtd
             from jsonb_to_recordset(p_itens) as i(produto_id uuid, quantidade int)
            group by i.produto_id order by i.produto_id loop
    select * into p from public.produtos where id = r.produto_id for update;
    if not found then raise exception 'Produto não encontrado.'; end if;
    if r.qtd > p.quantidade then raise exception '%: só há % em estoque.', p.nome, p.quantidade; end if;
    update public.produtos set quantidade = p.quantidade - r.qtd where id = p.id;
    insert into public.movimentacoes (produto_id, nome, tipo, quantidade, saldo, observacao)
    values (p.id, p.nome, 'venda', -r.qtd, p.quantidade - r.qtd, 'Venda');
    insert into public.venda_itens (venda_id, produto_id, nome, quantidade, preco_unitario, preco_compra)
    select v_id, p.id, p.nome, i.quantidade, i.preco_unitario, p.preco_compra
      from jsonb_to_recordset(p_itens) as i(produto_id uuid, quantidade int, preco_unitario numeric)
     where i.produto_id = p.id;
  end loop;
  return v_id;
end $$;

create function public.estornar_venda(p_venda uuid)
returns void language plpgsql security invoker set search_path = ''
as $$
declare r record; p public.produtos%rowtype;
begin
  if not privado.is_admin() then raise exception 'Sem permissão. Entre novamente.'; end if;
  perform 1 from public.vendas where id = p_venda for update;
  if not found then return; end if;
  for r in select produto_id, sum(quantidade)::int as qtd from public.venda_itens
            where venda_id = p_venda and produto_id is not null group by produto_id order by produto_id loop
    select * into p from public.produtos where id = r.produto_id for update;
    if found then
      update public.produtos set quantidade = p.quantidade + r.qtd where id = p.id;
      insert into public.movimentacoes (produto_id, nome, tipo, quantidade, saldo, observacao)
      values (p.id, p.nome, 'estorno', r.qtd, p.quantidade + r.qtd, 'Venda estornada');
    end if;
  end loop;
  delete from public.vendas where id = p_venda;
end $$;

revoke all on function public.movimentar_estoque(uuid,text,int,text) from public, anon;
revoke all on function public.registrar_venda(jsonb,numeric,text,text,timestamptz) from public, anon;
revoke all on function public.estornar_venda(uuid) from public, anon;
grant execute on function public.movimentar_estoque(uuid,text,int,text) to authenticated;
grant execute on function public.registrar_venda(jsonb,numeric,text,text,timestamptz) to authenticated;
grant execute on function public.estornar_venda(uuid) to authenticated;

-- Fotos e vídeos
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('fotos', 'fotos', true, 52428800,
        array['image/jpeg','image/png','image/webp','video/mp4','video/webm','video/quicktime']);
create policy fotos_admin_envia on storage.objects for insert to authenticated
  with check (bucket_id = 'fotos' and (select privado.is_admin()));
create policy fotos_admin_ve on storage.objects for select to authenticated
  using (bucket_id = 'fotos' and (select privado.is_admin()));
create policy fotos_admin_apaga on storage.objects for delete to authenticated
  using (bucket_id = 'fotos' and (select privado.is_admin()));

-- Dados iniciais da loja (sem produtos)
insert into public.configuracoes (id, dados) values (1, jsonb_build_object(
  'nome', 'CASA DO COMBO', 'slogan', '', 'cor', '#6d28d9', 'banner', false,
  'bannerTitulo', '', 'bannerTexto', 'Escolha e peça pelo WhatsApp',
  'whatsapp', '81998128969', 'zapNome1', 'atendimento', 'saudacao', 'Olá! Quero comprar:',
  'mostrarQtd', true, 'diasNovo', 15, 'categorias', '[]'::jsonb, 'catLimpa', true));

-- Pedidos dos clientes (o cliente só envia; só o administrador lê e apaga)
create table public.pedidos (
  id uuid primary key default gen_random_uuid(),
  data timestamptz not null default now(),
  cliente text not null check (char_length(cliente) between 1 and 80),
  bairro text not null check (char_length(bairro) between 1 and 80),
  rua text not null check (char_length(rua) between 1 and 120),
  numero text not null check (char_length(numero) between 1 and 20),
  cidade text not null check (char_length(cidade) between 1 and 80),
  uf text not null check (uf ~ '^[A-Z]{2}$'),
  complemento text not null default '' check (char_length(complemento) <= 160),
  produto_id uuid references public.produtos(id) on delete set null,
  produto_nome text not null,
  quantidade int not null check (quantidade between 1 and 10000),
  total numeric(12,2) not null check (total >= 0)
);
create index on public.pedidos (data desc);
create index on public.pedidos (produto_id);

create function privado.preencher_pedido() returns trigger
language plpgsql security invoker set search_path = ''
as $$
declare p record;
begin
  select nome, preco_venda, preco_promo, quantidade, visivel into p
    from public.produtos where id = new.produto_id;
  if not found or not p.visivel or p.quantidade < 1 then raise exception 'Produto indisponível no momento.'; end if;
  if new.quantidade > p.quantidade then raise exception 'Escolha de 1 a %.', p.quantidade; end if;
  new.produto_nome := p.nome;
  new.total := new.quantidade * case when p.preco_promo > 0 and p.preco_promo < p.preco_venda then p.preco_promo else p.preco_venda end;
  return new;
end $$;
create trigger preencher_pedido before insert on public.pedidos
  for each row execute function privado.preencher_pedido();

revoke all on public.pedidos from anon, authenticated;
grant insert (cliente,bairro,rua,numero,cidade,uf,complemento,produto_id,quantidade) on public.pedidos to anon, authenticated;
grant select, delete on public.pedidos to authenticated;
alter table public.pedidos enable row level security;
create policy cliente_envia_pedido on public.pedidos for insert to anon
  with check (exists (select 1 from public.produtos p where p.id = produto_id and p.visivel));
create policy admin_pedidos on public.pedidos for all to authenticated
  using ((select privado.is_admin())) with check ((select privado.is_admin()));

-- Horário de venda por produto (horário de Brasília)
alter table public.produtos
  add column hora_inicio time,
  add column hora_fim time,
  add constraint produtos_horario check (
    (hora_inicio is null) = (hora_fim is null) and (hora_inicio is null or hora_inicio <> hora_fim));
grant select (hora_inicio, hora_fim) on public.produtos to anon;

create or replace function privado.preencher_pedido() returns trigger
language plpgsql security invoker set search_path = ''
as $$
declare p record; agora time := (now() at time zone 'America/Sao_Paulo')::time;
begin
  select nome, preco_venda, preco_promo, quantidade, visivel, hora_inicio, hora_fim into p
    from public.produtos where id = new.produto_id;
  if not found or not p.visivel or p.quantidade < 1 then raise exception 'Produto indisponível no momento.'; end if;
  if p.hora_inicio is not null and not (case
       when p.hora_inicio < p.hora_fim then agora >= p.hora_inicio and agora < p.hora_fim
       else agora >= p.hora_inicio or agora < p.hora_fim end) then
    raise exception 'Produto fora do horário de venda.';
  end if;
  if new.quantidade > p.quantidade then raise exception 'Escolha de 1 a %.', p.quantidade; end if;
  new.produto_nome := p.nome;
  new.total := new.quantidade * case when p.preco_promo > 0 and p.preco_promo < p.preco_venda then p.preco_promo else p.preco_venda end;
  return new;
end $$;
