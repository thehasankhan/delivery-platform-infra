terraform {
  required_version = ">= 1.9, < 2.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {
    storage {
      # Bootstrap manages storage through Azure Resource Manager. Shared keys are disabled.
      data_plane_available = false
    }
  }
  resource_provider_registrations = "none"
}
