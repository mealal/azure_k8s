# =============================================================================
# Kubeconfig bootstrap
#
# Writes the per-cluster admin kubeconfig to disk under .kube/ so operators
# can run kubectl/helm manually against the cluster (and so any remaining
# null_resource helpers can find a KUBECONFIG). Native providers (kubernetes,
# helm) get their config from the AKS module outputs in the root stack — not
# from this file — so this is purely for convenience now.
# =============================================================================

locals {
  kubeconfig_path = "${path.module}/.kube/${var.aks_name}.config"
}

resource "null_resource" "kubeconfig" {
  triggers = {
    run_always = timestamp()
    aks_id     = var.aks_id
  }

  provisioner "local-exec" {
    interpreter = var.run_from_local ? ["powershell", "-Command"] : ["bash", "-c"]
    command = join(" ", [
      var.extra_path_dirs != "" ? "export PATH=\"${var.extra_path_dirs}:$PATH\";" : "",
      "mkdir -p \"${dirname(local.kubeconfig_path)}\" &&",
      "az account set --subscription \"${var.subscription_id}\" &&",
      "az aks get-credentials --resource-group \"${var.rg_name}\" --name \"${var.aks_name}\" --file \"${local.kubeconfig_path}\" --admin --overwrite-existing",
    ])
  }
}
