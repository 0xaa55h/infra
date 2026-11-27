# infra

```shell
curl -sfL https://get.k3s.io | sh -s - --flannel-backend none --disable-network-policy --disable=traefik
EXPECTED_CONTEXT=<ctx> bootstrap/install.sh
```

- `bootstrap/` — applied once by hand (Calico, Argo CD, root Application). Not part of the chart.
- `Chart.yaml`, `values.yaml`, `templates/` — the chart Argo renders via the root Application. Add a service = add an entry to `values.yaml` `services`.
- `services/<name>/values.yaml` — Helm values for each service (optional). Services with `path:` deploy plain manifests from a git directory instead.
- `global:` in `values.yaml` — passed to every Helm service as `.Values.global`. Set `global.baseDomain` and `global.environment` (`local` = self-signed CA, anything else = Let's Encrypt via Cloudflare DNS01).

The flow is following:
1) We first install Calico CNI and Tigera Operator, since this can't be done via ArgoCD (ArgoCD requires working networking).
   This utilizes k3s's preinstalled HelmChart CRDs
2) Runs ArgoCD initialization - installs the Helm chart manually to make sure CRDs exist
3) Applies root.yaml to register root helm chart as an Application. ArgoCD applies the root chart which then cascades to all other services

## After bootstrap: OpenBao

Required on prod: the TLS certificate needs the Cloudflare token, which comes from OpenBao. Until this is done
nothing is reachable through the gateway, so everything below goes through `kubectl`. Local only needs it once apps need secrets.

1. Initialise and unseal. Keep the unseal keys and root token outside the cluster.

   ```shell
   kubectl -n openbao exec -ti openbao-0 -- bao operator init
   kubectl -n openbao exec -ti openbao-0 -- bao operator unseal   # repeat until the threshold is met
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

OpenBao has no auto-unseal: after every pod restart, run step 1's `unseal` again. Existing secrets and certs keep
working while sealed; only refreshes fail.

## Local: trust the CA

```shell
kubectl -n networking get secret local-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > infra-local-ca.crt
sudo trust anchor infra-local-ca.crt
```
