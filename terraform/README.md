# Mincome platform Terraform

Two stacks:

| Directory | Applied by | What it creates |
|---|---|---|
| `bootstrap/` | You, **once**, with admin credentials (local state) | S3 state bucket, GitHub OIDC provider, the roles GitHub Actions assumes: `mincome-terraform`, `mincome-backend-deploy`, `mincome-ai-wrapper-deploy` |
| `.` (this one) | GitHub Actions (`.github/workflows/infra.yml`) or you | VPC (private subnets only, no NAT), RDS PostgreSQL + RDS Proxy, Cognito user pool/client/`premium` group, Secrets Manager secrets, Lambda VPC endpoint, AI Lambda execution role |

```
Front ──JWT──▶ API Gateway ──▶ backend Lambda (VPC) ──IAM token──▶ RDS Proxy ──▶ RDS PostgreSQL
                                     │
                                     └─ lambda:InvokeFunction via VPC endpoint ─▶ AI Lambda (no VPC)
                                                                                    │  OpenAI
                                                                                    └─ backend API with the user's JWT (MCP tools)
```

Tables are not managed here: the TypeORM migrations (`src/database/migrations`)
create them when the deploy invokes the backend Lambda with `{"job": "migrate"}`.

## 1. Bootstrap (once)

Needs AWS credentials with admin rights in your shell (`aws configure`, SSO or env vars).

```powershell
cd terraform/bootstrap
terraform init
terraform apply `
  -var="backend_repository=RaulHMV/mincome-backend" `
  -var="ai_wrapper_repository=RaulHMV/mincome-ai-wrapper"
terraform output
```

Use the repositories that will actually run the workflows (e.g. your fork), written exactly
as the prefix of their OIDC `sub` claim:

```powershell
gh api repos/<owner>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix
```

Repositories with GitHub's immutable subjects send `repo:owner@<ownerId>/name@<repoId>`; pass
`owner@<ownerId>/name@<repoId>` then (without `repo:`), or AWS rejects the login with
"Not authorized to perform sts:AssumeRoleWithWebIdentity". Older repositories use plain
`owner/name`. If the account already has the GitHub OIDC provider, add
`-var="create_github_oidc_provider=false"`. Keep `terraform.tfstate` of this
directory somewhere safe (it holds no secrets).

When workflows run from more than one repository (the team repo and a fork), list the
others in `backend_extra_repositories` / `ai_wrapper_extra_repositories` (same format).
List variables are easier to pass in a `*.tfvars.json` file than with `-var` in PowerShell.

## 2. GitHub configuration

Create an environment called **`production`** in both repositories. The backend reads its
values from [`deploy/production.env`](../deploy/production.env) (committed; none of them is
sensitive), so collaborators who cannot edit environment variables can still deploy. A
`production` **variable** with the same name overrides the file. The AI wrapper still reads
**variables** only:

`mincome-backend` (`deploy/production.env`)

| Key | Value |
|---|---|
| `AWS_REGION` | bootstrap `aws_region` |
| `TF_STATE_BUCKET` | bootstrap `terraform_state_bucket` |
| `AWS_TERRAFORM_ROLE_ARN` | bootstrap `terraform_role_arn` |
| `AWS_DEPLOY_ROLE_ARN` | bootstrap `backend_deploy_role_arn` |

`mincome-ai-wrapper`

| Variable | Value |
|---|---|
| `AWS_REGION` | bootstrap `aws_region` |
| `AWS_DEPLOY_ROLE_ARN` | bootstrap `ai_wrapper_deploy_role_arn` |

## 3. Platform

Run the **Infra** workflow (Actions → Infra → Run workflow) or locally:

```powershell
cd terraform
terraform init -backend-config="bucket=<terraform_state_bucket>" -backend-config="region=us-east-2"
terraform apply
terraform output
```

The first apply takes ~15 minutes (RDS + RDS Proxy). Then:

1. Put the real OpenAI key in its secret (it never goes through Terraform or GitHub):

   ```powershell
   aws secretsmanager put-secret-value --secret-id mincome/ai-wrapper/openai `
     --secret-string '{\"OPENAI_API_KEY\":\"sk-...\"}'
   ```

2. Copy the outputs to `deploy/production.env` (backend) and the `production` variables
   (AI wrapper):

   | Output | `mincome-backend` key | `mincome-ai-wrapper` variable |
   |---|---|---|
   | `private_subnet_ids` | `PRIVATE_SUBNET_IDS` | |
   | `backend_lambda_security_group_id` | `LAMBDA_SECURITY_GROUP_ID` | |
   | `database_proxy_endpoint` | `DATABASE_PROXY_ENDPOINT` | |
   | `database_proxy_resource_id` | `DATABASE_PROXY_RESOURCE_ID` | |
   | `database_user` | `DATABASE_USER` | |
   | `cognito_user_pool_id` | `COGNITO_USER_POOL_ID` | `COGNITO_USER_POOL_ID` |
   | `cognito_client_ids` | `COGNITO_CLIENT_IDS` | `COGNITO_CLIENT_IDS` |
   | `idempotency_keys_secret_arn` | `IDEMPOTENCY_KEYS_SECRET_ARN` | |
   | `ai_wrapper_role_arn` | `AI_WRAPPER_ROLE_ARN` | `LAMBDA_ROLE_ARN` |
   | `ai_function_arn` | `AI_FUNCTION_ARN` | |
   | `openai_secret_arn` | | `OPENAI_SECRET_ARN` |

   Plus `WEB_APP_ORIGIN` (backend, the front's **https** origin, e.g. `https://app.example.com`;
   empty uses `https://localhost:5173`; it cannot be `https://localhost`, which is always allowed;
   set it as a `production` variable) and optionally `ALARM_EMAIL` (both, as variables).

## 4. Deploy order

1. **Backend** (`mincome-backend` → Deploy). Note its `ApiUrl` output (without `/api/v1`):
   it is `BACKEND_API_URL` of the AI wrapper.
2. **Cognito trigger**: set the backend output `BackendFunctionAliasArn` as the
   `POST_CONFIRMATION_LAMBDA_ARN` variable (backend repo) and re-run **Infra**. Without it,
   sign-ups never create the `usuarios` row.
3. **AI wrapper** (`mincome-ai-wrapper` → Deploy). The OpenAI key is resolved at deploy
   time, so redeploy the wrapper after changing the secret.

The backend only invokes the AI at request time, so deploying it first is fine.

## Design notes and trade-offs

| Topic | Decision |
|---|---|
| Master password | `manage_master_user_password`: RDS generates and rotates it in Secrets Manager. It is not in variables nor in the Terraform state, and applying needs no network path to the database (works from GitHub runners). |
| DB user | The backend connects as the master user through the proxy (IAM auth required, no password in the Lambda). A least-privilege app role would have to be created from inside the VPC. |
| No NAT | Private subnets only. The backend reaches the AI Lambda through a Lambda interface endpoint whose policy only allows invoking `mincome-ai-wrapper`. |
| Admin access to the DB | Never from the internet. `db-access.tf` adds an EC2 Instance Connect Endpoint and a `t4g.nano` bastion with no public IP: `scripts/db-tunnel.ps1` opens an IAM-authenticated SSH tunnel to RDS for DBeaver/psql ([docs/base-de-datos.md](../docs/base-de-datos.md)). EICE alone only allows ports 22/3389, hence the bastion. Turn it off with `enable_database_access_endpoint = false`. |
| Cognito auth flows | The web client allows `USER_SRP_AUTH` (frontend) and `USER_PASSWORD_AUTH` (one-call login for the Insomnia collection and scripts). |
| Deletion | `database_deletion_protection` and `cognito_deletion_protection` default to `true`; set them to `false` before `terraform destroy`. |

Approximate monthly cost (us-east-2, on-demand, idle): RDS `db.t4g.micro` ~$12 +
20 GB gp3 ~$2.5, RDS Proxy ~$22 (minimum 2 vCPU-equivalent billing), Lambda VPC
endpoint ~$15 (2 AZ), Secrets Manager ~$1.2, DB bastion `t4g.nano` + 8 GB ~$4 (the EICE is free). Lambda, API Gateway and Cognito are
in free tier at low volume.
