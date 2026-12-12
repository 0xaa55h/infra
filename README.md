# My Kubernetes infrastructure

## Setup

The setup uses modified k3s by default:

```shell
curl -sfL https://get.k3s.io | sh -s - --flannel-backend none --disable-network-policy --disable=traefik
```

Few notes:
- Default Traefik is disabled because we use our own
- Flannel is disabled as we use Calico CNI

After k3s is installed and service is running, we can run the bootstrap script:

```shell
# EXPECTED_CONTEXT is a check variable which checks if kubectl is using correct context. Make sure you've setup your Kubeconfig correctly!
EXPECTED_CONTEXT=<ctx> bootstrap/install.sh
```

> [!NOTE]
> **What does the script do?**
> It essentially bootstraps the cluster and prepares it for ArgoCD. The flow is following:  
> 1) It first installs Calico CNI and Tigera Operator to have a working networking
> 2) Runs ArgoCD init, installs Helm chart to make sure CRDs exist
> 3) Applies root.yaml to register root helm chart as an Application. ArgoCD applies the root chart which then cascades to all other services

In some cases if you can't reach the web application, you should port forward ArgoCD to see the issues:

```shell
kubectl port-forward service/argocd-server -n argocd 8080:443
```

### Post-setup steps: OpenBao unseal

It is necessary to unseal OpenBao if using any of the secrets (e.g. the Cloudflare token). Until this is done
nothing is reachable through the gateway, so everything below goes through `kubectl`.

1. Initialize and unseal. Keep the provided secrets somewhere safe outside of this cluster.

   ```shell
   kubectl -n openbao exec -ti openbao-0 -- bao operator init # Spits out root key + N unseal keys
   kubectl -n openbao exec -ti openbao-0 -- bao operator unseal   # repeat with each of the unseal keys
   ```

2. Configure KV, Kubernetes auth and the external-secrets role:

   ```shell
   kubectl -n openbao exec -ti openbao-0 -- sh
   export BAO_TOKEN=<root token>

   bao secrets enable -path=secret kv-v2
   bao auth enable kubernetes
   bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc:443

   bao policy write external-secrets - <<'EOF'
   path "secret/data/*"     { capabilities = ["read"] }
   path "secret/metadata/*" { capabilities = ["read", "list"] }
   EOF

   bao write auth/kubernetes/role/external-secrets \
     bound_service_account_names=external-secrets \
     bound_service_account_namespaces=external-secrets \
     policies=external-secrets ttl=1h
   ```

3. Store the Cloudflare API token (prod; token needs Zone:DNS:Edit + Zone:Zone:Read):

   ```shell
   bao kv put secret/cloudflare api-token=<token>
   ```

Within a minute or so, External Secrets creates `networking/cloudflare-api-token-secret`, cert-manager issues
`networking/core-domain-tls`, and `argocd.`, `openbao.` and `traefik.<baseDomain>` start serving.

For the UI meanwhile: `kubectl -n openbao port-forward svc/openbao 8200:8200` → http://localhost:8200

> [!IMPORTANT]
> OpenBao has no auto-unseal: after every OpenBao's pod restart, run step 1's `unseal` again. Existing secrets and certs keep
working while sealed - only refreshes fail.

### Optional: trust the local certificate

Since in local setup it uses self-signed certificate, you might need to manually trust it:

```shell
kubectl -n networking get secret local-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > infra-localhost-ca.crt
sudo trust anchor infra-localhost-ca.crt
```

## Secrets

List of secrets in OpenBao required to operate.
- `secret/cloudflare api-token` - Only for production use. Cloudflare certificate zone key.
- `secret/authentik secret-key` - Authentik secret key (signs cookies/tokens). Generate with `openssl rand -base64 60 | tr -d '\n'`; changing it logs everyone out.
- `secret/authentik postgresql-password` - Password for the `authentik` role in the CNPG `authentik-postgresql` cluster.
- `secret/authentik terraform-token` - API token for `akadmin` (created by Authentik as its bootstrap token). Used by the PostSync Terraform job that manages users/groups from `values.yaml` `rbac`. Generate with `openssl rand -hex 32`.

> [!NOTE]
> `bao kv put` replaces the whole entry, so write all Authentik keys at once:
> `bao kv put secret/authentik secret-key=<key> postgresql-password=<password> terraform-token=<token>`