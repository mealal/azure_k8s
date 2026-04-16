# =============================================================================
# Managed Prometheus (Azure Monitor Metrics) — §6
#
# All resources here are gated on var.enable_monitor_metrics. POC default is
# false, so nothing is created.
# =============================================================================

locals {
  # Names need to fit Azure length limits and be predictable across re-runs.
  monitor_name_base   = lower(replace("${var.location}-${var.aks_name}", "_", "-"))
  monitor_name_prom   = substr("amw-${var.aks_name}", 0, 44)
  monitor_name_dce    = substr("dce-${local.monitor_name_base}", 0, 44)
  monitor_name_dcr    = substr("dcr-${local.monitor_name_base}", 0, 64)
}

resource "azurerm_monitor_workspace" "prometheus" {
  count = var.enable_monitor_metrics ? 1 : 0

  name                = local.monitor_name_prom
  resource_group_name = var.rg_name
  location            = var.location
  tags                = var.tags
}

resource "azurerm_monitor_data_collection_endpoint" "dce" {
  count = var.enable_monitor_metrics ? 1 : 0

  name                = local.monitor_name_dce
  resource_group_name = var.rg_name
  location            = var.location
  kind                = "Linux"
  tags                = var.tags
}

resource "azurerm_monitor_data_collection_rule" "dcr" {
  count = var.enable_monitor_metrics ? 1 : 0

  name                        = local.monitor_name_dcr
  resource_group_name         = var.rg_name
  location                    = var.location
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.dce[0].id
  kind                        = "Linux"
  tags                        = var.tags

  destinations {
    monitor_account {
      monitor_account_id = azurerm_monitor_workspace.prometheus[0].id
      name               = "MonitoringAccount1"
    }
  }

  data_flow {
    streams      = ["Microsoft-PrometheusMetrics"]
    destinations = ["MonitoringAccount1"]
  }

  data_sources {
    prometheus_forwarder {
      streams = ["Microsoft-PrometheusMetrics"]
      name    = "PrometheusDataSource"
    }
  }
}

resource "azurerm_monitor_data_collection_rule_association" "dce_association" {
  count = var.enable_monitor_metrics ? 1 : 0

  name                        = "configurationAccessEndpoint"
  target_resource_id          = azurerm_kubernetes_cluster.aks.id
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.dce[0].id
}

resource "azurerm_monitor_data_collection_rule_association" "dcr_association" {
  count = var.enable_monitor_metrics ? 1 : 0

  name                    = "${var.aks_name}-dcr-assoc"
  target_resource_id      = azurerm_kubernetes_cluster.aks.id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.dcr[0].id

  depends_on = [azurerm_monitor_data_collection_rule_association.dce_association]
}
