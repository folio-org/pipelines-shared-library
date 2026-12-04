# Rancher agent TLS verification mode (global setting).
#
# Rancher v2.16 defaults to "strict": downstream agents (cattle-cluster-agent) must verify the Rancher server against a
# CA that Rancher hands out (the "cacerts" setting). Here TLS terminates at the ALB (helm.tf: tls = "external") with the
# publicly trusted *.ci.folio.org certificate issued by Amazon, so "cacerts" is empty and a strict agent exits with
#   unable to read CA file from /etc/kubernetes/ssl/certs/serverca
#   Strict CA verification is enabled but encountered error finding root CA
# and the cluster stays in Rancher at "Waiting for API to be available" (Connected=False).
#
# "system-store" makes agents trust the OS certificate store, which already contains Amazon's CA.
#
# Ordering matters. Rancher renders the agent manifest when a cluster is registered and bakes STRICT_VERIFY=true|false
# into it from this setting. It does not re-render already deployed agents when the setting changes, so this has to be
# in place before terraform/rancher/cluster registers a new cluster. For an agent that was rendered earlier, run once:
#   kubectl -n cattle-system set env deploy/cattle-cluster-agent STRICT_VERIFY=false
#
# The setting was first applied by hand (2026-12-04, RANCHER-3243). On the first apply Terraform takes over the existing
# built-in setting; if the provider reports it as already existing, import it first:
#   terraform import rancher2_setting.agent_tls_mode agent-tls-mode
resource "rancher2_setting" "agent_tls_mode" {
  # Needs a running Rancher API and a valid rancher_token_key, so it can only be applied on top of an existing Rancher.
  depends_on = [null_resource.wait_for_rancher]

  name  = "agent-tls-mode"
  value = "system-store"
}
