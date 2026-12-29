# workshop-infra-k8s

Infraestrutura de rede e Kubernetes (EKS) do **Workshop Management System**, o sistema de gestão de oficina mecânica
do Tech Challenge FIAP (pós-graduação em Software Architecture, turma 17SOAT), na AWS Academy Learner Lab.

Este é um dos 4 repositórios do projeto (ADR-010):

| Repositório | Responsabilidade |
|---|---|
| [`workshop-management-system`](https://github.com/workshop-ms-soat17/workshop-management-system) | Aplicação (Java/Spring), manifestos Kubernetes e documentação de arquitetura |
| **`workshop-infra-k8s`** (este) | VPC, subnets, NAT Gateway, cluster EKS, node group, `metrics-server`, HTTP API (API Gateway) e o caminho dele até a aplicação (VPC Link e NLB interno) |
| [`workshop-infra-db`](https://github.com/workshop-ms-soat17/workshop-infra-db) | Banco RDS MySQL e o contrato de conexão publicado no cluster |
| [`workshop-auth-lambda`](https://github.com/workshop-ms-soat17/workshop-auth-lambda) | Autenticação de cliente por CPF (Lambda) |

## Tecnologias

- Terraform `1.16.6`, provider `hashicorp/aws` `~> 6.69.0` (versão exata e checksums em `.terraform.lock.hcl`);
- AWS: VPC, EKS `1.35`, node group gerenciado (`t3.medium`), NAT Gateway, add-on `metrics-server`, API Gateway
  HTTP API (stage `$default` com throttling e log de acesso), VPC Link e Network Load Balancer interno;
- state remoto em S3 com `use_lockfile` ([bootstrap/README.md](bootstrap/README.md));
- GitHub Actions ([.github/workflows/terraform.yml](.github/workflows/terraform.yml)).

## O que é criado

```mermaid
flowchart TB
    internet(["Internet"])
    subgraph repo["Criado por este repositório"]
        api["HTTP API workshop-hml<br/>rotas, limites e log de acesso"]
        eks["Control plane do EKS 1.35"]
        subgraph vpc["VPC 10.0.0.0/16 (use1-az1 e use1-az2)"]
            igw["Internet Gateway"]
            subgraph pub["Subnets públicas"]
                nat["NAT Gateway"]
            end
            subgraph priv["Subnets privadas"]
                link["VPC Link"]
                nlb["NLB interno, porta 80"]
                nodes["Node group: 2 × t3.medium<br/>+ metrics-server"]
            end
        end
    end
    lambda["Lambda de CPF<br/>(workshop-auth-lambda)"]
    app["Pods da aplicação<br/>(workshop-management-system)"]
    rds[("RDS MySQL<br/>(workshop-infra-db)")]

    internet -->|"HTTPS"| api
    api -->|"/api/** e /health"| link --> nlb -->|"porta 30080"| nodes
    api -->|"POST /auth/customer"| lambda
    nodes --- app
    app --> rds
    lambda --> rds
    eks -.->|"gerencia"| nodes
    nodes -.->|"saída"| nat -.-> igw
```

A Lambda e o RDS também ficam nas subnets privadas desta VPC, mas são criados pelos outros repositórios.

- As zonas são escolhidas pelo **ID** (`use1-az1`, `use1-az2`), não pelo nome: a AWS embaralha os nomes por conta, e o
  ID é igual para todo mundo. `use1-az3` não aceita EKS nem VPC Link (RFC-003 no repositório da aplicação).
- O Learner Lab não permite criar roles de IAM: o cluster e os nodes usam a `LabRole` já existente.
- **HTTP API `workshop-hml`** ([http_api.tf](http_api.tf)): porta de entrada pública do ambiente (ADR-009). Este
  repositório cria a API, o stage `$default` e as rotas da aplicação. O `workshop-auth-lambda` acrescenta a dele.
- **Caminho até a aplicação** ([app_routing.tf](app_routing.tf)): HTTP API → VPC Link → NLB interno (porta 80) → nodes
  (porta `30080`) → pod pronto. Cada security group só aceita o anterior, e nada disso tem endereço público. A porta
  `30080` é o contrato com o Service da aplicação (`k8s/overlays/aws`): mudar exige alterar os dois repositórios.
- **Log de acesso:** CloudWatch, grupo `/aws/apigateway/workshop-hml`, retenção de 3 dias, sem IP, parâmetros da URL,
  cabeçalhos ou corpo. O `requestId` é o mesmo do cabeçalho `apigw-requestid` da resposta, e chega à aplicação em
  `X-Request-Id`. Chamadas a caminhos não publicados não foram registradas no teste de 2026-12-19.
- Outputs publicados no state e lidos pelo `workshop-infra-db`: `region`, `cluster_name`, `cluster_endpoint`,
  `cluster_ca_certificate`, `cluster_security_group_id`, `vpc_id` e `private_subnet_ids`. Lidos pelo
  `workshop-auth-lambda`: `private_subnet_ids`, `vpc_id`, `http_api_id`, `http_api_execution_arn` e
  `http_api_endpoint`. Renomear um deles quebra quem o lê.

### Rotas publicadas

| Rota | Destino | Rajada | Req/s |
|---|---|---|---|
| `POST /auth/customer` (do `workshop-auth-lambda`) | Lambda | 10 | 5 |
| `POST /api/auth/login` | Aplicação | 10 | 5 |
| `ANY /api/{proxy+}` | Aplicação | 100 | 50 |
| `GET /health` | Aplicação, em `/actuator/health/readiness` | 10 | 5 |

Qualquer outro caminho responde `404` no Gateway. Os limites somam todos os clientes; não há limite por IP, porque o
HTTP API não aceita WAF. Rota sem limite próprio usa o padrão do stage (10 e 5). Até a aplicação ser implantada, as
rotas dela respondem `5xx`.

## APIs e endereço do ambiente

Este repositório cria a porta de entrada das APIs; os contratos são da aplicação e da Lambda.

- **Postman:** [collection completa](https://github.com/workshop-ms-soat17/workshop-management-system/blob/dev/docs/api/postman/workshop-management-system.postman_collection.json) e
  [roteiro de teste](https://github.com/workshop-ms-soat17/workshop-management-system/blob/dev/docs/api/manual-testing.md).
- **Swagger UI:** `/swagger-ui.html`, com a aplicação rodando localmente
  ([como subir](https://github.com/workshop-ms-soat17/workshop-management-system#início-rápido)). O API Gateway não publica o Swagger.
- **Endereço do deploy:** muda a cada criação do ambiente, porque o laboratório é destruído ao fim de cada sessão. O
  valor atual é o output `http_api_endpoint` do `workshop-infra-k8s`.

## Ordem de provisionamento

```
workshop-infra-k8s  →  workshop-infra-db  →  aplicação (cd-aws.yml)  →  workshop-auth-lambda
```

A destruição é na ordem inversa. O `destroy` deste repositório é **recusado** enquanto o `workshop-infra-db` tiver
recursos ou existir na VPC um load balancer que não seja o desta stack.

## Pipeline

| Evento | O que roda |
|---|---|
| Pull Request para `dev` ou `main` | `Terraform static checks` (`fmt`, `validate`, sem credenciais; check obrigatório) e `Terraform plan` |
| Push na `main` (merge de PR) | `apply` automático |
| **Run workflow** (`workflow_dispatch`) a partir de `dev` ou `main` | `apply` ou `destroy` |

- Com o lab desligado, o `plan` é **pulado** com um aviso no resumo da execução. O PR pode ser mergeado se o check
  obrigatório passar.
- Com o lab ligado, o resumo mostra a linha `Plan: X to add, ...`, e o plano completo fica no artefato
  `terraform-plan` por 7 dias, com o número da conta trocado por `<conta>`.
- `apply` e `destroy` usam o environment `hml`, que só aceita as branches `dev` e `main`, e nunca rodam ao mesmo tempo.

## Início de cada sessão do lab

1. **Start Lab** e espere o indicador ficar verde.
2. Em **AWS Details**, copie as três credenciais. **Nunca** cole credenciais em chat, issue ou commit.
3. Na Organization: **Settings → Secrets and variables → Actions → Secrets**, atualize `AWS_ACCESS_KEY_ID`,
   `AWS_SECRET_ACCESS_KEY` e `AWS_SESSION_TOKEN`. Uma atualização vale para os 4 repositórios. Ao criar um secret,
   escolha *Repository access* = **Public repositories**: no plano Free da Organization, secrets e variables não
   chegam a repositórios privados, e os 4 repositórios são públicos.
4. Na primeira sessão de uma conta de lab nova, crie o bucket do state ([bootstrap/README.md](bootstrap/README.md)) e
   registre o nome na variable `TF_STATE_BUCKET` da Organization (também com **Public repositories**). Confira a
   variable `AWS_REGION` (`us-east-1`).

Não crie secrets `AWS_*` no nível do repositório ou de um environment: eles **escondem** os da Organization, e uma
credencial vencida passa a ser usada sem aviso.

## Deploy

1. **Actions → Terraform → Run workflow**, branch `dev` (validação) ou `main`, `action` = `apply`.
2. Espere cerca de 17 minutos (medido em 26/12/2026). O resumo da execução mostra o nome do cluster.
3. Em seguida, aplique o `workshop-infra-db`.

O merge de um PR na `main` faz o mesmo automaticamente. Promova para a `main` só com o lab ligado; fora da sessão, o
`apply` falha por credencial vencida, não por erro de código.

Para usar `kubectl` no PC depois do deploy: `aws eks update-kubeconfig --region us-east-1 --name workshop`.

## Destroy (fim da sessão)

1. Destrua primeiro o `workshop-auth-lambda` e depois o `workshop-infra-db` (o `destroy` do banco recusa enquanto a
   Lambda existir). O banco remove o namespace `workshop` e a aplicação; o NLB interno sai com este repositório. A rota
   da Lambda precisa sair antes do HTTP API: apagada junto com a API, ela deixaria o state da Lambda apontando para o
   nada.
2. **Actions → Terraform → Run workflow**, `action` = `destroy`, `confirm` = `hml`.
3. Confira no console que EKS, NAT Gateway, Elastic IP e load balancers estão vazios.

Custo aproximado com cluster e banco ligados: **US$ 0,27/h** (RFC-003). Não deixe o ambiente ligado sem uso.

## Recuperação

**State travado** (uma execução cancelada ou com falha deixou o lock): a mensagem de erro do Terraform mostra o `ID`
do lock. No PC, com as credenciais da sessão em `~/.aws/credentials`:

```powershell
terraform init -backend-config="bucket=<valor de TF_STATE_BUCKET>"
terraform force-unlock <ID>
```

Só faça isso quando tiver certeza de que nenhuma execução está rodando (aba **Actions**).

**Destroy interrompido:** rode o `destroy` de novo. Se ainda sobrar algo, apague no console nesta ordem: load
balancer → NAT Gateway → Elastic IP → Internet Gateway → VPC.

## Documentação

A documentação transversal fica no repositório da aplicação (ADR-010, opção D2):

- [ADR-010: repositórios e CI/CD da fase 3](https://github.com/workshop-ms-soat17/workshop-management-system/blob/dev/docs/adr/ADR-010-repositorios-e-ci-cd-da-fase-3.md)
- [Arquitetura na nuvem e fluxos principais](https://github.com/workshop-ms-soat17/workshop-management-system/blob/dev/docs/architecture/cloud-architecture.md)
- [ADR-009: API Gateway e padrão de comunicação](https://github.com/workshop-ms-soat17/workshop-management-system/blob/dev/docs/adr/ADR-009-api-gateway-e-padrao-de-comunicacao.md)
- [RFC-003: nuvem e limitações do Learner Lab](https://github.com/workshop-ms-soat17/workshop-management-system/blob/dev/docs/rfc/RFC-003-nuvem-e-limitacoes-do-learner-lab.md)
- [Feature `terraform-pipeline-delivery`](https://github.com/workshop-ms-soat17/workshop-management-system/tree/dev/docs/features/platform/terraform-pipeline-delivery)
