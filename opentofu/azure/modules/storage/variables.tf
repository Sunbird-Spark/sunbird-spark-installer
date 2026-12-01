variable "environment" {
    type        = string
    description = "environment name. All resources will be prefixed with this value."
}

variable "building_block" {
    type        = string
    description = "Building block name. All resources will be prefixed with this value."
}

variable "location" {
    type        = string
    description = "Azure location to create the resources."
    default     = "Central India"
}

variable "additional_tags" {
    type        = map(string)
    description = "Additional tags for the resources. These tags will be applied to all the resources."
    default     = {}
}

variable "azure_storage_tier" {
    type        = string
    description = "Azure storage tier - Standard / Premium."
    default     = "Standard"
}

variable "azure_storage_replication" {
    type        = string
    description = "Azure storage replication - LRS / ZRS / GRS etc."
    default     = "LRS"
}

# Added: CSPM "Storage accounts should have infrastructure encryption" --
# create-time-only property; defaults to false so existing environments don't
# get a forced storage-account replacement on their next apply. Only set to
# true for brand-new environments (see template/global-values.yaml).
variable "infrastructure_encryption_enabled" {
    type        = bool
    description = "Enable a second Microsoft-managed encryption layer on the storage account. Create-time-only -- changing this on an existing storage account forces replacement."
    default     = false
}

variable "resource_group_name" {
  type        = string
  description = "Resource group name to create the AKS cluster."
}

variable "subscription_id" {
  description = "Azure Subscription ID"
  type        = string
}



