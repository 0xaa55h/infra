# My Kubernetes infrastructure

## Setup

The setup uses modified k3s by default:

```shell
curl -sfL https://get.k3s.io | sh -s - --flannel-backend none --disable-network-policy --disable=traefik
```

Few notes:
- Default Traefik is disabled because we use our own
- Flannel is disabled as we use Calico CNI

After k3s is installed and service is running, prepare Bitwarden Secrets Manager (see [Secrets](#secrets)):
every secret listed there must exist and `bitwarden` in `services/external-secrets/values.yaml` must be filled in **before** bootstrapping,
otherwise the dependent apps stay unsynced. Then run the bootstrap script:

```shell
# EXPECTED_CONTEXT is a check variable which checks if kubectl is using correct context. Make sure you've setup your Kubeconfig correctly!
# BWS_ACCESS_TOKEN is optional; the script prompts for it (hidden input) when unset.
# VALUES_FILE is optional; see "Environment values" below.
EXPECTED_CONTEXT=<ctx> bootstrap/install.sh
```

### Environment values

Per-environment overrides that stay out of git (e.g. `values.prod.yaml` on the server, gitignored) are embedded into the
root Application as `spec.source.helm.values` and merged over `values.yaml`. Maps merge key by key; lists (e.g.
`rbac.users`) are replaced whole, so list every entry.

```shell
VALUES_FILE=values.prod.yaml EXPECTED_CONTEXT=<ctx> bootstrap/install.sh   # first install
VALUES_FILE=values.prod.yaml bootstrap/apply-root.sh                       # after editing the file
```

Run `apply-root.sh` with the same `VALUES_FILE` every time: without it, the embedded values are removed.

> [!NOTE]
> **What does the script do?**
> It essentially bootstraps the cluster and prepares it for ArgoCD. The flow is following:  
> 1) It first installs Calico CNI and Tigera Operator to have a working networking
> 2) Runs ArgoCD init, installs Helm chart to make sure CRDs exist
> 3) Stores the Bitwarden access token as Secret `external-secrets/bw-auth-token` (`bootstrap/bitwarden-token.sh`)
> 4) Applies root.yaml to register root helm chart as an Application. ArgoCD applies the root chart which then cascades to all other services

In some cases if you can't reach the web application, you should port forward ArgoCD to see the issues:

```shell
kubectl port-forward service/argocd-server -n argocd 8080:443
```

### Optional: trust the local certificate

Since in local setup it uses self-signed certificate, you might need to manually trust it:

```shell
kubectl -n networking get secret local-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > infra-localhost-ca.crt
sudo trust anchor infra-localhost-ca.crt
```

## Secrets

Secrets live in [Bitwarden Secrets Manager](https://bitwarden.com/products/secrets-manager/) and are synced into Kubernetes
by [External Secrets](https://external-secrets.io/latest/provider/bitwarden-secrets-manager/) through one
`ClusterSecretStore` named `bitwarden`. External Secrets reaches Bitwarden via `bitwarden-sdk-server`, whose TLS
certificate is issued by cert-manager from a private CA. All of it is in `services/external-secrets/values.yaml`.

### 1. Prepare Bitwarden

1. In Secrets Manager create a project (e.g. `infra`) and add the secrets from the table below to it, **named exactly** as
   in the first column. Names must be unique within the project.
2. Create a machine account, give it **read** access to that project and generate an **access token**. This token is the
   only secret that never lives in Bitwarden: `bootstrap/install.sh` stores it as Secret `external-secrets/bw-auth-token`
   (key `token`). Keep a copy in your Bitwarden password vault.
3. Fill `bitwarden` in `services/external-secrets/values.yaml`:
   - `organizationId` and `projectId` - both visible in the Secrets Manager URL / project settings. Not sensitive, meant to be committed.
   - `apiURL` / `identityURL` - defaults are the US cloud; for EU use `https://api.bitwarden.eu` / `https://identity.bitwarden.eu`,
     for self-hosted your server's `/api` and `/identity` URLs.

### 2. Required secrets

| Bitwarden secret name | Synced to (namespace/Secret key) | Required | Value |
|---|---|---|---|
| `cloudflare-api-token` | `networking/cloudflare-api-token-secret` `api-token` | production only (`global.environment` ≠ `local`) | Cloudflare API token with Zone:DNS:Edit + Zone:Zone:Read, used by cert-manager for DNS-01. |
| `authentik-secret-key` | `authentik/authentik-secrets` `secret-key` | yes | Authentik secret key (signs cookies/tokens). `openssl rand -base64 60 \| tr -d '\n'`. Changing it logs everyone out. |
| `authentik-bootstrap-token` | `authentik/authentik-secrets` `bootstrap-token` | yes | API token authentik creates for `akadmin` (`AUTHENTIK_BOOTSTRAP_TOKEN`); used by the PostSync Terraform job that manages users/groups from `values.yaml` `rbac`. `openssl rand -hex 32`. |
| `authentik-github-client-id` / `authentik-github-client-secret` | `authentik/authentik-oauth-sources` `github-client-id` / `github-client-secret` | only if `github` is in `sso.sources` | GitHub OAuth app credentials, see [Login with GitHub / Google](#login-with-github--google). |
| `authentik-google-client-id` / `authentik-google-client-secret` | `authentik/authentik-oauth-sources` `google-client-id` / `google-client-secret` | only if `google` is in `sso.sources` | Google OAuth client credentials, see [Login with GitHub / Google](#login-with-github--google). |

Not in Bitwarden:
- **Bitwarden access token** - bootstrap secret, see step 1.2.
- **Authentik PostgreSQL password** - generated by CloudNativePG into `authentik/authentik-postgresql-app`.

To check sync status: `kubectl get clustersecretstore bitwarden` (should be `Valid`) and `kubectl get externalsecret -A`.

### Rotating the access token

Generate a new token for the machine account, then:

```shell
BWS_ACCESS_TOKEN=<new token> bootstrap/bitwarden-token.sh
```

Revoke the old token in Bitwarden afterwards.

## Login with GitHub / Google

Authentik can offer GitHub and Google as login sources. Users link them to their existing (Terraform-managed) account under
**User settings → Connected services**, after which the button on the login page signs them in. Unlinked GitHub/Google
accounts are rejected: there is no enrollment flow and accounts are never matched by email or username.

1. Create the OAuth app with callback URL `https://<sso.host>/source/oauth/callback/<source>/`:
   - GitHub: *Settings → Developer settings → OAuth Apps*, callback `.../callback/github/`.
   - Google: *Google Cloud console → APIs & Services → Credentials → OAuth client ID* (type *Web application*), redirect URI `.../callback/google/`.
2. Add `authentik-<source>-client-id` and `authentik-<source>-client-secret` to Bitwarden (see [Secrets](#2-required-secrets)).
3. Enable it in the root `values.yaml`:

   ```yaml
   sso:
     sources: [github, google]
   ```

## Kubernetes OIDC client

Authentik has an OIDC application `kubernetes` (public client, for [kubelogin](https://github.com/int128/kubelogin)) with issuer
`https://<sso.host>/application/o/kubernetes/`. Its tokens carry `preferred_username` and `groups`, which
`services/cluster-rbac` binds as `oidc:<name>`.


## Protecting apps with authentik (forward auth)

Domain-mode forward auth: one authentik proxy provider (`forward-auth`, attached to the embedded outpost) covers every
host under `sso.forwardAuth.cookieDomain` (default `<baseDomain>`). Unauthenticated requests are redirected to
`sso.host` (default `id.<baseDomain>`) and sent back to the original URL after login.

Add `lib/authentik-forward-auth` as a dependency of the app chart. It creates a Traefik `Middleware` named
`<release>-authentik` in the release namespace (Gateway API `ExtensionRef` filters can't cross namespaces):

```yaml
# apps/<app>/Chart.yaml
dependencies:
  - name: authentik-forward-auth
    version: 0.1.0
    repository: file://../../lib/authentik-forward-auth
```

```yaml
# HTTPRoute rule
filters:
  {{- include "authentik-forward-auth.filters" . | nindent 4 }}
```

Only routes with the filter are protected; the same app can have public routes without it. Apps reading
`X-authentik-*` headers must only be reachable through protected routes: a public route to the same backend would
let clients send those headers themselves.

By default any authentik user passes. Restrict all protected apps to groups from `rbac.groups`:

```yaml
sso:
  forwardAuth:
    allowedGroups: [admins]
```

Others get "access denied" from authentik. The list applies to every protected app; per-app groups would need a
separate single-app provider.

To protect an upstream-chart service in `values.yaml`, set `forwardAuth: true` on it (creates `<service>-authentik`
in its namespace) and add the `ExtensionRef` filter to its HTTPRoute, as done for Longhorn and the Traefik dashboard.

## Argo CD SSO

Argo CD logs in through authentik's OIDC application `argocd` (public client with PKCE, so there is no client secret).
Roles come from authentik groups:

```yaml
sso:
  argocd:
    adminGroups: [admins]      # role:admin
    readonlyGroups: [devs]     # role:readonly
```

Anyone else can log in but sees nothing (`policy.default` is empty). CLI: `argocd login argocd.<baseDomain> --sso`.
The local `admin` account stays enabled as break-glass (`argocd-initial-admin-secret`).

`argocd-server` fetches `https://<sso.host>/application/o/argocd/.well-known/openid-configuration` from inside the
cluster, so that host must resolve from pods and serve a trusted certificate. With the local `infra.localhost` setup it
does neither, so SSO only works in production; use the admin account locally.

