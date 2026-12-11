# Mincome platform Terraform

Two stacks:

| Directory | Applied by | What it creates |
|---|---|---|
| `bootstrap/` | You, **once per account**, with admin credentials (local state) | S3 state bucket, GitHub OIDC provider, the roles GitHub Actions assumes: `mincome-terraform`, `mincome-backend-deploy`, `mincome-ai-wrapper-deploy`, `mincome-frontend-deploy` |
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

## 1. Bootstrap (once per AWS account)

Sign in to the AWS console of the account as an admin (root with MFA, or a user with
`AdministratorAccess`) and open **CloudShell** (`>_` in the top bar): it already has that
account's credentials, so there are no keys to create. Install Terraform there, clone the
repo and run:

```bash
cd mincome-backend/terraform/bootstrap
terraform init
terraform apply
terraform output
```

The defaults already point at the real repositories (with GitHub's immutable subject format,
`owner@<ownerId>/name@<repoId>`; check yours with
`gh api repos/<owner>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix`). Pass
`-var=backend_repository=...` / `-var=ai_wrapper_repository=...` only for other repos, and
`-var=create_github_oidc_provider=false` if the account already has the GitHub OIDC provider.
Keep `terraform.tfstate` of this directory somewhere safe (it holds no secrets).

When workflows run from more than one repository (the team repo and a fork), list the
others in `backend_extra_repositories` / `ai_wrapper_extra_repositories` (same format).

## 2. GitHub configuration

Create an environment called **`production`** in both repositories (ideally with required
reviewers, and only `main` allowed to deploy). Then put the 12-digit account id (the
`aws_account_id` output) in `AWS_ACCOUNT_ID` of [`deploy/production.env`](../deploy/production.env)
in **both** repositories, and the region if it is not `us-east-2`. That is the only value you
copy by hand: the role ARNs and the state bucket are derived from it, and the API URL that the
deploy smoke test needs is published by Terraform in SSM Parameter Store
(`/mincome/production/BACKEND_API_ENDPOINT`, `scripts/load-ssm-config.sh`). A `production`
**variable** with the same name as a key still wins over both.

## 3. Platform

Run the **Infra** workflow (Actions → Infra → Run workflow) or locally:

```powershell
cd terraform
terraform init -backend-config="bucket=<terraform_state_bucket>" -backend-config="region=us-east-2"
terraform apply
```

The first apply takes ~15 minutes (RDS + RDS Proxy). It also creates both Lambdas (with a
placeholder code that answers 503), the HTTP API, the daily job and the alarms, and then, in a
second pass of the same workflow run, connects the Cognito post-confirmation trigger to the
backend Lambda. Then put the real OpenAI key in its secret (it never goes through Terraform or
GitHub):

```bash
aws secretsmanager put-secret-value --secret-id mincome/ai-wrapper/openai \
  --secret-string '{"OPENAI_API_KEY":"sk-..."}'
```

Optionally set `WEB_APP_ORIGIN` (backend, the front's **https** origin, e.g.
`https://app.example.com`; empty uses `https://localhost:5173`; it cannot be
`https://localhost`, which is always allowed) and `ALARM_EMAIL` as `production` variables.

## 4. Deploy order

Nothing here uses CloudFormation or SAM: Terraform owns the Lambdas and the API, and the
Deploy workflows only upload code.

1. **Infra** (this repo). Creates everything above.
2. The OpenAI key (previous section).
3. **Deploy** (this repo). Uploads the backend code, runs the migrations with the new version
   and moves the `live` alias to it.
4. **Deploy** of `mincome-ai-wrapper`. It uploads the wrapper code, smoke-tests the new version
   and moves its `live` alias.
5. **Deploy** of `mincome-frontend`. It builds the Vite app with the API URL and the Cognito ids
   it reads from SSM, syncs it to the `mincome-frontend-<account>` bucket and invalidates
   CloudFront (only `/assets/*` is cached there). The app is at the `web_url` output (`https://<id>.cloudfront.net`), which is
   already allowed in the API's CORS.

The backend only invokes the AI at request time, so step 3 before 4 is fine. Configuration
changes (environment variables, memory) go through **Infra** and reach the Lambda with the next
Deploy.

## Design notes and trade-offs

| Topic | Decision |
|---|---|
| Master password | `manage_master_user_password`: RDS generates and rotates it in Secrets Manager. It is not in variables nor in the Terraform state, and applying needs no network path to the database (works from GitHub runners). |
| DB user | The backend connects as the master user through the proxy (IAM auth required, no password in the Lambda). A least-privilege app role would have to be created from inside the VPC. |
| No NAT | Private subnets only. The backend reaches the AI Lambda through a Lambda interface endpoint whose policy only allows invoking `mincome-ai-wrapper`. |
| Admin access to the DB | Never from the internet. `db-access.tf` adds an EC2 Instance Connect Endpoint and a `t4g.nano` bastion with no public IP: `scripts/db-tunnel.ps1` opens an IAM-authenticated SSH tunnel to RDS for DBeaver/psql ([docs/base-de-datos.md](../docs/base-de-datos.md)). EICE alone only allows ports 22/3389, hence the bastion. Turn it off with `enable_database_access_endpoint = false`. |
| Cognito auth flows | The web client allows `USER_SRP_AUTH` (frontend) and `USER_PASSWORD_AUTH` (one-call login for the Insomnia collection and scripts). A user who turned on MFA gets a `SOFTWARE_TOKEN_MFA` challenge in both. |
| MFA and devices | Optional TOTP MFA (authenticator app, no SMS cost), turned on by each user. Remembered devices are opt-in (`device_only_remembered_on_user_prompt`) and skip the MFA code. `GlobalSignOut` revokes every refresh token, but issued access/ID tokens stay valid until they expire (60 min): the API Gateway JWT authorizer does not ask Cognito. Cognito cannot sign out a single device. |
| No CloudFormation | Both Lambdas, the HTTP API, the scheduler and the alarms are Terraform (`backend.tf`, `ai-wrapper.tf`). Terraform creates each Lambda with placeholder code and ignores later code changes; the Deploy workflows upload the code (`update-function-code --publish`), run the migrations with the new version and move the `live` alias, so the deploy roles only need `lambda:*` on their own function. |
| Web app hosting | `frontend.tf`: private S3 bucket behind CloudFront with Origin Access Control, HTTPS on the default `*.cloudfront.net` certificate (a custom domain needs an ACM certificate in us-east-1). CloudFront only caches `/assets/*` (hashed by Vite); `/`, `index.html` and every route are always fresh. 403/404 return `index.html` so React Router can resolve deep links. The deploy role can only sync that bucket, create invalidations and read the APK signing key. |
| Android APK signing | `frontend.tf` generates an RSA key and a 30-year self-signed certificate (`hashicorp/tls`) and stores them in Secrets Manager (`mincome/frontend/android-signing`); the front's Deploy signs the APK with them. They must never change: Android only installs an update signed with the same certificate. The key is also in the Terraform state (encrypted S3 bucket). |
| Deletion | `database_deletion_protection` and `cognito_deletion_protection` default to `true`; set them to `false` before `terraform destroy`. |

Approximate monthly cost (us-east-2, on-demand, idle): RDS `db.t4g.micro` ~$12 +
20 GB gp3 ~$2.5, RDS Proxy ~$22 (minimum 2 vCPU-equivalent billing), Lambda VPC
endpoint ~$15 (2 AZ), Secrets Manager ~$1.2, DB bastion `t4g.nano` + 8 GB ~$4 (the EICE is free). Lambda, API Gateway and Cognito are
in free tier at low volume.
