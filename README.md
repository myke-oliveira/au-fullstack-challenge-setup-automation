# AU Fullstack Challenge

Orquestrador para subir o desafio fullstack composto por dois projetos:

- **au-backend** — API NestJS + Prisma + PostgreSQL
  ([github.com/myke-oliveira/au-backend](https://github.com/myke-oliveira/au-backend))
- **au-frontend** — App Next.js (App Router) + React + Tailwind
  ([github.com/myke-oliveira/au-frontend](https://github.com/myke-oliveira/au-frontend))

O script [`setup-and-run.sh`](setup-and-run.sh) faz tudo de ponta a ponta: clona os repositórios, gera os arquivos `.env`, sobe o Postgres em Docker, instala dependências, aplica as migrações do Prisma, inicia backend e frontend em modo de desenvolvimento e abre o navegador.

## Pré-requisitos

- **Git**
- **Node.js 20+** e **npm**
- **Docker** (daemon em execução) — usado para o PostgreSQL
- **curl** (usado para os healthchecks)

## Como executar

Na raiz do repositório:

```bash
chmod +x setup-and-run.sh
./setup-and-run.sh
```

Ao final do processo, o frontend abre automaticamente em [http://localhost:3000](http://localhost:3000).

### Opções

| Flag         | Efeito                                                     |
|--------------|------------------------------------------------------------|
| `--keep-db`  | Mantém o container Postgres rodando ao encerrar o script.  |
| `--no-open`  | Não abre o navegador automaticamente.                      |
| `-h`, `--help` | Mostra a ajuda.                                          |

### O que o script faz

1. Verifica os pré-requisitos (`git`, `node`, `npm`, `docker`, `curl`) e a versão do Node.
2. Clona `au-backend` e `au-frontend` (apenas se ainda não existirem na raiz).
3. Gera `.env` em cada projeto, se ausentes, com valores compatíveis entre si.
4. Sobe o container Docker `au-postgres` (`postgres:16`) na porta `5432` e aguarda `pg_isready`.
5. Instala dependências (`npm ci` quando há `package-lock.json`, senão `npm install`) somente se `node_modules` estiver ausente.
6. Roda `npx prisma generate` e `npx prisma migrate deploy` no backend (com fallback para `prisma db push` se o `migrate deploy` falhar).
7. Inicia o backend com `npm run start:dev` (logs em `logs/backend.log`) e aguarda `GET /health`.
8. Inicia o frontend com `npm run dev` (logs em `logs/frontend.log`) e aguarda a home responder.
9. Abre o navegador em `http://localhost:3000`.
10. No `Ctrl+C`, encerra os processos filhos e para o container Postgres (a menos que `--keep-db` tenha sido informado).

### URLs

- Frontend: [http://localhost:3000](http://localhost:3000)
- Backend:  [http://localhost:3001](http://localhost:3001)
- Health:   [http://localhost:3001/health](http://localhost:3001/health)

## Como executar os testes

### Backend (`au-backend`)

```bash
cd au-backend

npm test            # testes unitários (Jest)
npm run test:watch  # modo watch
npm run test:cov    # cobertura
npm run test:e2e    # testes end-to-end
```

> Os testes unitários não dependem do Postgres em execução. Para os testes e2e, mantenha o container `au-postgres` ativo (use `--keep-db` ao rodar o orquestrador, ou suba manualmente com `docker start au-postgres`).

### Frontend (`au-frontend`)

O projeto não possui suíte de testes automatizados configurada. As verificações disponíveis são:

```bash
cd au-frontend

npm run lint        # ESLint
npm run build       # build de produção (valida tipos e bundle)
```

## Como parar

- Pressione `Ctrl+C` no terminal onde o script está rodando — o teardown derruba backend, frontend e o container Postgres.
- Para remover completamente o container:

```bash
docker rm -f au-postgres
```

## Solução de problemas

- **Porta 3000/3001/5432 ocupada:** finalize o processo que ocupa a porta ou ajuste as variáveis no topo do `setup-and-run.sh` (e os `.env` correspondentes).
- **Docker não disponível:** verifique se o daemon está rodando (`docker info`) e se seu usuário tem permissão para usar o Docker.
- **`prisma migrate deploy` falhou:** o script aplica `prisma db push` como fallback. Se ainda assim falhar, verifique a `DATABASE_URL` em `au-backend/.env` e se o container `au-postgres` está saudável (`docker logs au-postgres`).
- **Frontend não conecta na API:** confirme `NEXT_PUBLIC_API_URL` em `au-frontend/.env` (deve apontar para `http://localhost:3001`) e reinicie o script.
- **Logs:** consulte `logs/backend.log` e `logs/frontend.log` para detalhes.

## Estrutura

```
au-fullstack-challenge/
├── au-backend/         # clonado pelo script (se ausente)
├── au-frontend/        # clonado pelo script (se ausente)
├── logs/               # logs dos processos (gerado pelo script)
├── setup-and-run.sh    # orquestrador
└── README.md
```
