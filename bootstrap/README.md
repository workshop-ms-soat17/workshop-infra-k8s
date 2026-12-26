# Bucket do state remoto (AWS Academy)

Este bucket guarda o state dos dois repositórios de infraestrutura, cada um na sua chave:

| Repositório | Chave |
|---|---|
| `workshop-infra-k8s` | `infra-k8s/terraform.tfstate` |
| `workshop-infra-db` | `infra-db/terraform.tfstate` |

O backend S3 usa `use_lockfile`: enquanto um `apply` roda, um objeto `.tflock` fica ao lado do state e impede uma
segunda execução de corromper o state.

## Por que não é Terraform

A SCP (Service Control Policy) da organização do Learner Lab nega `s3:GetBucketObjectLockConfiguration`. O recurso
`aws_s3_bucket` do provider `aws` faz essa leitura em todo `apply`, `plan` e refresh, então a stack falha logo depois
de criar o bucket e o deixa `tainted`. Esse erro não tem contorno no código. O backend S3 não faz essa leitura (ele só
lê e grava objetos), por isso o state remoto continua funcionando.

Desvio registrado na fase 2 (feature `kubernetes-infrastructure-delivery` do repositório da aplicação) e mantido na
fase 3 (feature `terraform-pipeline-delivery`, decisão D12).

## Criar (uma vez por conta do lab)

Use o **CloudShell** do lab, que já tem as credenciais da sessão. Antes, garanta a região
(`aws configure set region us-east-1`, porque o CloudShell do lab pode abrir sem região).

O sufixo aleatório é obrigatório, porque o nome de um bucket é único no mundo inteiro. Ele **não** é trocado pelo
número da conta: o nome do bucket fica numa *variable* da Organization, e variables aparecem sem máscara nos logs
públicos das pipelines.

```bash
bucket="workshop-tfstate-$(openssl rand -hex 4)"
aws s3api create-bucket --bucket "$bucket" --region us-east-1
aws s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
echo "$bucket"
```

Desde 2023, todo bucket novo já nasce com criptografia `AES256` e com o bloqueio de acesso público ativo. Confira os
três itens:

```bash
aws s3api get-bucket-versioning --bucket "$bucket"      # "Status": "Enabled"
aws s3api get-bucket-encryption --bucket "$bucket"      # "SSEAlgorithm": "AES256"
aws s3api get-public-access-block --bucket "$bucket"    # quatro valores true
```

Registre o nome impresso na Organization: **Settings → Secrets and variables → Actions → Variables → New organization
variable**, nome `TF_STATE_BUCKET`, *Repository access* = **Public repositories** (no plano Free da Organization,
variables não chegam a repositórios privados). As pipelines dos dois repositórios leem essa variable.

Para rodar o Terraform no PC (só em recuperação, como no `force-unlock`), use o mesmo nome:
`terraform init -backend-config="bucket=<nome>"`.

## Remover (só no fim de tudo, depois do destroy de `workshop-infra-db` e `workshop-infra-k8s`)

Com o versionamento ativo, cada `apply` deixou uma versão antiga do state. Para apagar, use o console: S3 → bucket →
**Empty** (apaga todas as versões) → **Delete**. O `aws s3 rb --force` não remove as versões e falha.
