terraform {
  required_providers {
    azurerm = {
      version = "~> 4.0"
      source  = "hashicorp/azurerm"
    }
  }
}

provider "azurerm" {
  subscription_id                 = var.subscription_id
  features {}
  resource_provider_registrations = "none"
}

locals {
  common_tags = {
    environment   = "${var.environment}"
    BuildingBlock = "${var.building_block}"
  }
  environment_name = "${var.building_block}-${var.environment}"
}

# Added: CSPM Sr 67/68/69 -- "Email notification for high severity alerts",
# "Email notification to subscription owner for high severity alerts", and
# "Additional email addresses is configured with a security contact email".
# All three are fields on this one subscription-level Defender for Cloud
# resource; reuses the same security_alert_email variable as the Sr 30 action
# group. Free, unrelated to paid Defender plans.
resource "azurerm_security_center_contact" "default" {
  count                = var.security_alert_email != "" ? 1 : 0
  name                 = "default"
  email                = var.security_alert_email
  alert_notifications  = true
  alerts_to_admins     = true
}

# Added: destination for the subscription Activity Log below. Separate from the AKS
# control-plane log workspace in modules/aks -- this one is subscription-scoped, not
# tied to a single cluster.
resource "azurerm_log_analytics_workspace" "activity_logs" {
  count               = var.log_analytics_enabled ? 1 : 0
  name                = "${local.environment_name}-activity-logs"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  tags = merge(
    local.common_tags,
    var.additional_tags
  )
}

# Added: CSPM "Azure subscriptions should have a log profile for Activity Log" + "Ensure a
# 'Diagnostic Setting' exists for Subscription Activity Logs" -- routes who-changed-what
# subscription audit trail to Log Analytics; visibility only, no functional impact.
resource "azurerm_monitor_diagnostic_setting" "activity_log" {
  count                      = var.log_analytics_enabled ? 1 : 0
  name                       = "${local.environment_name}-activity-log"
  target_resource_id         = "/subscriptions/${var.subscription_id}"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.activity_logs[0].id

  enabled_log {
    category = "Administrative"
  }

  enabled_log {
    category = "Security"
  }

  enabled_log {
    category = "Policy"
  }

  enabled_log {
    category = "Alert"
  }
}

# Added: CSPM Sr 30/32-44 -- "An activity log alert should exist for specific
# Administrative operations" (and its 12 operation-specific variants flagged
# under separate scan rule-sets). One shared action group + one
# azurerm_monitor_activity_log_alert per operation below; Sr 30 and Sr 38 are
# umbrella/duplicate findings over this same set, not separate resources.
resource "azurerm_monitor_action_group" "admin_ops_alerts" {
  count               = var.security_alert_email != "" ? 1 : 0
  name                = "${local.environment_name}-admin-ops-alerts"
  resource_group_name = var.resource_group_name
  short_name          = "adminops"

  email_receiver {
    name                    = "security-contact"
    email_address           = var.security_alert_email
    use_common_alert_schema = true
  }

  tags = merge(
    local.common_tags,
    var.additional_tags
  )
}

locals {
  admin_operations = {
    create_policy_assignment  = "Microsoft.Authorization/policyAssignments/write"
    delete_policy_assignment  = "Microsoft.Authorization/policyAssignments/delete"
    create_update_nsg         = "Microsoft.Network/networkSecurityGroups/write"
    delete_nsg                = "Microsoft.Network/networkSecurityGroups/delete"
    create_update_nsg_rule    = "Microsoft.Network/networkSecurityGroups/securityRules/write"
    delete_nsg_rule           = "Microsoft.Network/networkSecurityGroups/securityRules/delete"
    create_update_public_ip   = "Microsoft.Network/publicIPAddresses/write"
    delete_public_ip          = "Microsoft.Network/publicIPAddresses/delete"
    create_update_sql_fw_rule = "Microsoft.Sql/servers/firewallRules/write"
    delete_sql_fw_rule        = "Microsoft.Sql/servers/firewallRules/delete"
    create_update_sec_sol     = "Microsoft.Security/securitySolutions/write"
    delete_sec_sol            = "Microsoft.Security/securitySolutions/delete"
  }
}

resource "azurerm_monitor_activity_log_alert" "admin_ops" {
  for_each            = var.security_alert_email != "" ? local.admin_operations : {}
  name                = "${local.environment_name}-alert-${replace(each.key, "_", "-")}"
  resource_group_name = var.resource_group_name
  location            = "global"
  scopes              = ["/subscriptions/${var.subscription_id}"]

  criteria {
    category       = "Administrative"
    operation_name = each.value
  }

  action {
    action_group_id = azurerm_monitor_action_group.admin_ops_alerts[0].id
  }

  tags = merge(
    local.common_tags,
    var.additional_tags
  )
}

# Added: CSPM "Deploy Diagnostic Settings for Network Security Groups" -- no NSG
# is managed by Terraform (the runner VM's NSG is auto-created by `az vm create`
# in setup-installer-vm.sh, which runs before this module and gets a dynamic,
# unpredictable name), so look it up by resource type in the resource group
# instead of a hardcoded name. Reuses the same Log Analytics workspace and
# log_analytics_enabled opt-in as the subscription activity-log fix above.
data "azurerm_resources" "nsgs" {
  count               = var.log_analytics_enabled ? 1 : 0
  resource_group_name = var.resource_group_name
  type                = "Microsoft.Network/networkSecurityGroups"
}

resource "azurerm_monitor_diagnostic_setting" "nsg_diagnostics" {
  for_each                   = var.log_analytics_enabled ? { for nsg in data.azurerm_resources.nsgs[0].resources : nsg.name => nsg.id } : {}
  name                       = "${local.environment_name}-nsg-diagnostics"
  target_resource_id         = each.value
  log_analytics_workspace_id = azurerm_log_analytics_workspace.activity_logs[0].id

  enabled_log {
    category = "NetworkSecurityGroupEvent"
  }

  enabled_log {
    category = "NetworkSecurityGroupRuleCounter"
  }
}

moved {
  from = azurerm_log_analytics_workspace.activity_logs
  to   = azurerm_log_analytics_workspace.activity_logs[0]
}

moved {
  from = azurerm_monitor_diagnostic_setting.activity_log
  to   = azurerm_monitor_diagnostic_setting.activity_log[0]
}
