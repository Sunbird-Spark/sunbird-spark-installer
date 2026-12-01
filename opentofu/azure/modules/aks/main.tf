 terraform {
  required_providers {
    azurerm = {
      version = "~> 4.0"
      source  = "hashicorp/azurerm"
    }
  }
}

provider "azurerm" {
  subscription_id = var.subscription_id
  features {}
}
  locals {
      common_tags = {
        environment = "${var.environment}"
        BuildingBlock = "${var.building_block}"
      }
      environment_name = "${var.building_block}-${var.environment}"
  }

  resource "azurerm_kubernetes_cluster" "aks" {
    name                = "${local.environment_name}"
    location            = var.location
    resource_group_name = var.resource_group_name
    dns_prefix          = "${local.environment_name}"
    kubernetes_version  = var.aks_version

    private_cluster_enabled   = var.private_cluster_enabled
    private_dns_zone_id       = var.private_cluster_enabled ? "System" : null
    oidc_issuer_enabled       = true
    workload_identity_enabled = true

    # Added: CSPM "Kubernetes clusters upgrade channel should be configured" --
    # patch-only, to stay compatible with the kubernetes_version pin above
    # (only patch-level drift, e.g. 1.28.3 -> 1.28.5, not minor-version jumps).
    # node_os_upgrade_channel is separate from the Kubernetes version itself --
    # just the node OS image.
    automatic_channel_upgrade = "patch"
    node_os_upgrade_channel   = "NodeImage"

    # Added: CSPM "Azure Policy Add-on for Kubernetes service (AKS) should be
    # installed and enabled on your clusters" -- enforces cluster-wide
    # governance rules (no root containers, mandatory resource limits, image
    # registry allowlisting, etc.) via Gatekeeper;
    azure_policy_enabled = true

    default_node_pool {
      name           = var.big_nodepool_name
      node_count     = var.big_node_count
      vm_size        = var.big_node_size
      vnet_subnet_id = var.vnet_subnet_id
      max_pods       = 250
      orchestrator_version = var.aks_version
    }

    network_profile {
      network_plugin      = var.network_plugin
      network_plugin_mode = "overlay"
      network_policy      = "azure"
      service_cidr        = var.service_cidr
      dns_service_ip      = var.dns_service_ip
    }

    # Use System-Assigned Managed Identity
    # No Azure AD permissions needed - only Contributor role on Resource Group
    # Identity auto-created with cluster, auto-deleted when cluster deleted
    identity {
      type = "SystemAssigned"
    }

    tags = merge(
        local.common_tags,
        var.additional_tags
        )

    # Added: with automatic_channel_upgrade set above, AKS will bump the patch
    # version on its own schedule -- ignore drift here so Terraform doesn't
    # try to downgrade the cluster/node pool back to the pinned version on
    # every plan/apply.
    lifecycle {
      ignore_changes = [
        kubernetes_version,
        default_node_pool[0].orchestrator_version,
      ]
    }
  }

  # Grant Network Contributor role to AKS System-Assigned Identity
  resource "azurerm_role_assignment" "aks_network_contributor" {
    principal_id         = azurerm_kubernetes_cluster.aks.identity[0].principal_id
    scope                = var.vnet_subnet_id
    role_definition_name = "Network Contributor"

    depends_on = [azurerm_kubernetes_cluster.aks]
  }

  # Added: CSPM "Kubernetes clusters should have logging enabled" -- destination for the
  # control-plane audit logs below; doesn't touch app/ingress traffic.
  resource "azurerm_log_analytics_workspace" "aks_logs" {
    count               = var.log_analytics_enabled ? 1 : 0
    name                = "${local.environment_name}-logs"
    location            = var.location
    resource_group_name = var.resource_group_name
    sku                 = "PerGB2018"
    retention_in_days   = var.log_retention_days
    tags = merge(
        local.common_tags,
        var.additional_tags
        )
  }

  # Added: routes AKS API-server audit logs to the workspace above -- satisfies the CSPM
  # logging finding; purely additive visibility, no effect on cluster/app behaviour.
  resource "azurerm_monitor_diagnostic_setting" "aks_diagnostics" {
    count                      = var.log_analytics_enabled ? 1 : 0
    name                       = "${local.environment_name}-diagnostics"
    target_resource_id         = azurerm_kubernetes_cluster.aks.id
    log_analytics_workspace_id = azurerm_log_analytics_workspace.aks_logs[0].id

    # kube-audit (every read/watch) deliberately excluded -- kube-audit-admin (added)
    enabled_log {
      category = "kube-audit-admin"
    }

    enabled_log {
      category = "guard"
    }

    enabled_metric {
      category = "AllMetrics"
    }
  }

  # Added: CSPM "Ensure that 'Enable Data Access Authentication Mode' is 'Checked'" --
  # AKS creates node OS disks implicitly as part of the node pool, not as standalone
  # azurerm_managed_disk resources, so this can't be set natively in the resource
  # block above. Loop over the cluster's auto-generated node resource group instead.
  # Requires Azure AD auth for disk export/SAS operations; no effect on normal
  # VM/pod disk I/O.
  resource "null_resource" "aks_node_disk_data_access_auth_mode" {
    triggers = {
      command = "${timestamp()}"
    }

    provisioner "local-exec" {
      command = <<EOT
        set -e
        for disk_id in $(az disk list --resource-group ${azurerm_kubernetes_cluster.aks.node_resource_group} --query "[].id" -o tsv); do
          az disk update --ids "$disk_id" --data-access-auth-mode AzureActiveDirectory >/dev/null
        done
      EOT
    }

    depends_on = [azurerm_kubernetes_cluster.aks]
  }

  moved {
    from = azurerm_log_analytics_workspace.aks_logs
    to   = azurerm_log_analytics_workspace.aks_logs[0]
  }

  moved {
    from = azurerm_monitor_diagnostic_setting.aks_diagnostics
    to   = azurerm_monitor_diagnostic_setting.aks_diagnostics[0]
  }

  # resource "azurerm_kubernetes_cluster_node_pool" "small_nodepool" {
  #   name                  = var.small_nodepool_name
  #   kubernetes_cluster_id = azurerm_kubernetes_cluster.aks.id
  #   vm_size               = var.small_node_size
  #   node_count            = var.small_node_count
  #   vnet_subnet_id        = var.vnet_subnet_id
  #   mode                  = "System"
  #   enable_auto_scaling   = true
  #   min_count             = 1
  #   max_count             = var.max_small_nodepool_nodes
  #   tags = merge(
  #       local.common_tags,
  #       var.additional_tags
  #       )
  #   depends_on = [ azurerm_kubernetes_cluster.aks ]
  # }

  # Pre-create private LB in future if ever there is an instance of private ip
  # taken by node or some other service.
  # Better option is to use lookup in charts where private ingress ip is required.

  # resource "azurerm_lb" "private_lb" {
  #   name                = "private-ilb"
  #   resource_group_name = var.resource_group_name
  #   location            = var.location
  #   sku                 = "Standard"
  #   frontend_ip_configuration {
  #     name                          = "ilb-frontend-ip"
  #     subnet_id                     = var.vnet_subnet_id
  #     private_ip_address_allocation = "static"
  #     private_ip_address            = var.private_ingressgateway_ip
  #   }
  # }
