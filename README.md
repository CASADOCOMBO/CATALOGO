# Casa do Combo

Site: https://casadocombo.github.io/CATALOGO/

## Onde as alterações ficam salvas

- **Produtos, preços, estoque, vendas, fotos e configurações:** no Supabase, na hora em que você toca em salvar. Não precisa baixar nem enviar arquivo.
- **Visual e funções do app:** no `index.html` (a imagem de fundo é o `fundo.jpg`). Tudo que entrar na branch `main` é publicado sozinho pelo GitHub Pages, em poucos minutos.

## Entrar no painel

Toque 8 vezes seguidas na logo e digite a senha. Para trocar a senha: Menu > Configurações > Segurança.

## Banco de dados

`banco/supabase.sql` é a cópia da estrutura do banco. Ela já foi aplicada; não precisa rodar de novo.

## Cloudflare

- Link principal: https://seupedido.pages.dev (Cloudflare Pages, projeto `seupedido`).
- Ele tem a própria cópia de `index.html` e `fundo.jpg`: mudança no GitHub NÃO aparece nele sozinha, é preciso publicar de novo no Cloudflare.
- Cópia deste repositório no Cloudflare Artifacts: `casadocombo/catalogo` (também não se atualiza sozinha).
