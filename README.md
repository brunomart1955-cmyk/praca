# Praça — rede social + marketplace do bairro

Site estático (HTML/CSS/JS puro) com backend no **Supabase** (login, banco Postgres e atualização ao vivo).

## Modos
- **Demo** (`config.js` vazio): tudo fica no navegador, com personagens fictícios. Contas: `cliente@praca.com` / `lojista@praca.com`, senha `123456`. `?reset` reinicia.
- **Nuvem** (`config.js` preenchido): contas reais, feed, mensagens, lojas e pedidos compartilhados entre todos, ao vivo.

## Ligar o backend (uma vez)
1. Crie um projeto grátis em https://supabase.com (ex.: nome `praca`).
2. **SQL Editor → New query** → cole todo o `supabase.sql` → **Run**.
3. **Project Settings → API**: copie a *Project URL* e a chave *anon / publishable* para o `config.js`.
4. **Authentication → URL Configuration**: em *Site URL* coloque o endereço do site no GitHub Pages.
5. Commit + push. Pronto.

## Segurança
- Todas as regras estão no `supabase.sql` (RLS): só o dono mexe na loja e nos produtos; mensagens só são lidas por quem está na conversa; pedidos só pelo comprador e pela loja.
- O preço do pedido é calculado **no servidor** (`place_order`), e o status só avança pela função `set_order_status` (dono da loja).
- Nunca coloque a chave `service_role` no site.

## Ainda é protótipo
Pagamento é só a escolha da forma (Pix/Cartão/Na entrega); não há cobrança real.
