# Security (Staging Tier)

What the staging tier enforces at each stage of the deployment cycle, from a commit to a running pod, and what it deliberately doesn't yet. Each control names the file that implements it. The AWS resources themselves are described in `docs/staging/aws.md`; the pod hardening details are in `docs/helm.md`.

```
commit → CI (build, publish) → pin bump → Terraform (infra) → deploy (helm) → runtime (cluster, pods, ALB)
```

## 1. CI: build and publish

| Control | Where |
|---|---|
| Every workflow defaults to a read-only token (`permissions: contents: read`); only the publish jobs add `packages: write`, and only `bump-pin.yml` gets `contents: write` | `.github/workflows/*.yml` |
| Images are published only from `main`, and only after the test jobs pass (`needs:` chain plus `if: github.ref == 'refs/heads/main'`) | `ci-api.yml`, `ci-client.yml` publish jobs |
| GHCR login uses the run's own `GITHUB_TOKEN`; no personal access token is stored | same |

## 2. Images

| Control | Where |
|---|---|
| Production build targets only: `csat-php` installs with `composer install --no-dev` and has no xdebug; the dev stage is never published | `docker/php/Dockerfile` (`prod` stage) |
| Both nginx images run unprivileged: `nginxinc/nginx-unprivileged`, UID 101, listening on 8080; temp and PID files under `/tmp` | `docker/nginx/Dockerfile`, `docker/web-user/Dockerfile` |
| The build context excludes local env files, `vendor/` and `node_modules/` | `.dockerignore` |
| Every image is tagged with the commit SHA it was built from, so a deployed tag traces back to exact source | publish jobs |

## 3. Promotion: pinning an image

| Control | Where |
|---|---|
| Staging deploys a fixed 40-character SHA tag per image, never `latest` | `kubernetes/chart/values-staging.yaml` |
| Pinning and deploying are separate, manual steps: a pin bump changes git only; nothing reaches the cluster until a deploy runs | `bump-pin.yml`, `deploy-staging.yml` |

## 4. Infrastructure: Terraform

| Control | Where |
|---|---|
| Worker nodes run in private subnets with no public IPs; outbound traffic goes through one NAT Gateway | `terraform/staging/main.tf` (`aws_subnet.private`, node group `subnet_ids`) |
| No hand-written Security Group rules; EKS manages the control-plane ↔ node group | `main.tf` |
| `upgrade_policy { support_type = "STANDARD" }`: the cluster always runs a Kubernetes version that still gets security patches; EKS upgrades it when standard support ends instead of leaving it on an older version | `aws_eks_cluster.this` |
| Cluster access is granted through EKS access entries, not by editing `aws-auth`: the applying identity gets `AmazonEKSClusterAdminPolicy`, keyed off `data.aws_caller_identity.current` | `aws_eks_access_entry` / `aws_eks_access_policy_association` |
| The node role carries only the three standard managed policies (worker, ECR read-only, CNI) | `aws_iam_role.node` attachments |
| Secrets (`terraform.tfvars`, state files, kubeconfigs) are gitignored | `.gitignore` |

## 5. Deploy

**From GitHub Actions** (`deploy-staging.yml`):

| Control | Where |
|---|---|
| No stored AWS keys: the job gets short-lived credentials through GitHub OIDC (`id-token: write`) | `deploy-staging.yml` |
| The role trusts only tokens with `aud = sts.amazonaws.com` and `sub = repo:<repo>:environment:staging`, so only a job that targets the `staging` GitHub Environment in this repo can assume it | `aws_iam_role.github_actions_deploy` |
| The role's IAM permission is `eks:DescribeCluster` on this one cluster, nothing else in AWS | `aws_iam_role_policy.github_actions_deploy` |
| Inside the cluster it gets `AmazonEKSEditPolicy` scoped to the `csat` namespace: it can't touch `kube-system`, cluster-scoped objects or RBAC | access entry + policy association |
| Manual trigger only (`workflow_dispatch`): a push to `main` never deploys by itself | `deploy-staging.yml` |

**By hand** (`run.sh`): uses the operator's own AWS identity and the cluster-admin access entry above.

## 6. Runtime: cluster

| Control | Where |
|---|---|
| IRSA for the two add-ons that call AWS: the EBS CSI driver and the AWS Load Balancer Controller each assume their own role, trusted only for their exact ServiceAccount (`sub`) and `aud`. Pods don't inherit AWS permissions from the node | `aws_iam_role.ebs_csi`, `aws_iam_role.alb_controller` |
| The ALB Controller's IAM policy is vendored from its v3.6.0 release and the Helm chart is pinned to 3.6.0, so the running controller and its permissions match and don't change without a reviewed commit | `iam/alb-controller-policy.json`, `run.sh` |

## 7. Runtime: workloads

| Control | Where |
|---|---|
| Every container runs non-root with a fixed UID (php/migrate 33, mysql 999, nginx and web-user 101), `allowPrivilegeEscalation: false`, all capabilities dropped, and a read-only root filesystem; writable paths are `emptyDir`s | `csat.restrictedSecurityContext` in `_helpers.tpl`, each template |
| Pod-level `seccompProfile: RuntimeDefault` on every pod | each template |
| The pods meet the `restricted` Pod Security Standard (checked with a server-side dry run of the namespace label) | see `docs/helm.md` |
| `automountServiceAccountToken: false`: no Kubernetes API token is mounted in any app pod | each template |
| The database password reaches php through a `secretKeyRef`, not a plain env value; `mysql.existingSecret` lets a real environment supply its own Secret so nothing sensitive is in git | `backend/deployment.yaml`, `secret.yaml` |
| MySQL is a `ClusterIP` Service, never exposed outside the cluster | `mysql/service.yaml` |
| The API's real responses allow only the staging app's origin (`CORS_ALLOW_ORIGIN = http://app.csat-staging.internal`) | `values-staging.yaml`, `CorsMiddleware.php` |

## 8. Runtime: edge (ALB)

| Control | Where |
|---|---|
| The ALB is the only internet-facing entry point: nodes have no public IPs and every Service is `ClusterIP`, so the only reachable paths are the two Ingress hosts on port 80 | `values-staging.yaml` `ingress`, chart Services |

## Not in place yet

Known gaps, in rough order of impact. None is an oversight; each is a later step for this tier or for production.

| Gap | Effect | Fix |
|---|---|---|
| HTTP only, no TLS, no real DNS | Traffic between the client and the ALB is plaintext | Route 53 record + ACM certificate on an HTTPS listener (needs DNS first) |
| NetworkPolicies not enforced | The policies render, but any pod can reach any other | Managed `vpc-cni` add-on with `enableNetworkPolicy: "true"` |
| `restricted` PSS met but not enforced | Nothing stops a future privileged pod being admitted | Label the `csat` namespace `pod-security.kubernetes.io/enforce=restricted` |
| `staging` GitHub Environment rules can't be seen from the repo | The OIDC trust is per Environment, not per branch: if the Environment has no branch restriction or reviewers, a `workflow_dispatch` from any branch can deploy | In the repo settings, restrict the `staging` Environment to `main` and optionally require a reviewer |
| Public EKS API endpoint open to `0.0.0.0/0` | Anyone can reach the API server (not use it: IAM and access entries still apply) | Kept open on purpose for GitHub-hosted runners; see `docs/staging/aws.md` |
| No image scanning, SBOM or signing | A vulnerable or tampered image isn't caught before deploy | Trivy/Grype in the publish jobs; cosign signatures verified at admission |
| Image tags, not digests; floating base images (`php:8.2-fpm`, `mysql:8.0`, `node:20-alpine`) | A tag can be re-pushed; rebuilds aren't byte-for-byte reproducible | Pin by `@sha256:` digest; let a bot (Dependabot/Renovate) raise base-image bumps |
| Third-party actions pinned to major tags (`@v4`), not commit SHAs | A compromised action release would run in CI | Pin each `uses:` to a full commit SHA |
| No control-plane audit logging, no customer-managed KMS key for Secrets | No record of who changed what in the cluster; Secrets encryption relies on AWS defaults | `enabled_cluster_log_types = ["audit", ...]`; `encryption_config` with a KMS key |
| Local Terraform state | State (which can hold sensitive values) lives on one machine, with no locking | S3 backend with locking, encrypted |
| Throwaway database credentials in `values-staging.yaml` | Anyone with repo access knows the staging DB password | `mysql.existingSecret` backed by AWS Secrets Manager (External Secrets Operator) |
| The API nginx answers every CORS preflight with the request's own `Origin` | Preflight is permissive; the real response still carries the fixed origin, so browsers still block other sites | Template the allowed origin into the nginx config per environment |
| No WAF in front of the ALB | No rate limiting or managed rule sets at the edge | AWS WAF web ACL on the ALB (once HTTPS is in place) |
