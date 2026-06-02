# Azure VM Hibernation Allocation Failure Auto-Remediation

Automatically recovers Azure VMs that fail to resume from hibernation due to `ZonalAllocationFailed` errors by deallocating and restarting them.

## Problem

When an Azure VM resumes from hibernation, it may fail with:

```
ZonalAllocationFailed: VM allocation failed from hibernated state due to insufficient capacity.
```

When this happens, machines have to be deallocated and then start it again.  This project automates that remediation.

## Architecture

```
Event Grid (Resource Group scope)
    │
    │  Filter: ResourceActionFailure
    │  Advanced: operationName contains "virtualMachines/start"
    │  Advanced: statusMessage contains "ZonalAllocationFailed"
    │
    ▼
Logic App (HTTP Trigger)
    │
    ├─ Extract VM Name & Resource Group from event subject
    ├─ Condition: Verify hibernation allocation failure (defense-in-depth)
    ├─ Deallocate VM
    └─ Start VM
```

## Components

| Resource | Purpose |
|----------|---------|
| **Event Grid System Topic** | Monitors resource group for VM action failures |
| **Event Grid Subscription** | Filters to only `ZonalAllocationFailed` on VM start |
| **Logic App** | Deallocates and restarts the affected VM |
| **User-Assigned Managed Identity** | Authenticates Logic App to manage VMs (no stored credentials) |
| **API Connection** (azurevm) | VM connector using managed identity (`parameterValueType: Alternative`) |

## Prerequisites

1. **User-Assigned Managed Identity** with **Virtual Machine Contributor** role on the target resource group
2. **Azure CLI** installed and authenticated
3. **Bicep CLI** (included with Azure CLI)

## Deployment

> **Deploy in order.** The managed identity must exist before the Logic App is deployed, and the Logic App trigger URL must be known before the Event Grid subscription is deployed.

### Step 1: Deploy the Managed Identity

```bash
az deployment group create \
  --resource-group <resource-group> \
  --template-file managed-identity.bicep \
  --parameters managedIdentityName=<identity-name>
```

This creates the user-assigned managed identity and assigns it the **Virtual Machine Contributor** role scoped to the resource group.

### Step 2: Deploy the Logic App

```bash
az deployment group create \
  --resource-group <resource-group> \
  --name logic-app \
  --template-file logic-app.bicep \
  --parameters \
      logicAppName=<logic-app-name> \
      managedIdentityName=<identity-name>
```

This deploys:
- The Logic App with the full workflow definition
- The `azurevm` API Connection configured for managed identity authentication
- Attaches the user-assigned managed identity to the Logic App

Capture the trigger URL directly from the Logic App trigger:

```bash
LOGIC_APP_URL=$(az rest \
  --method post \
  --url "https://management.azure.com/subscriptions/$(az account show --query id -o tsv)/resourceGroups/<resource-group>/providers/Microsoft.Logic/workflows/<logic-app-name>/triggers/When_an_HTTP_request_is_received/listCallbackUrl?api-version=2016-06-01" \
  --query value -o tsv)
```

### Step 3: Deploy the Event Grid Subscription

```bash
az deployment sub create \
  --location <location> \
  --template-file event-grid-subscription.bicep \
  --parameters \
      resourceGroupName=<resource-group> \
      logicAppEndpointUrl="$LOGIC_APP_URL"
```

## Event Filtering (Defense-in-Depth)

Filtering is applied at **two layers** to prevent unintended VM restarts:

### Layer 1: Event Grid Advanced Filters

Only delivers events to the Logic App when ALL conditions match:

| Filter | Field | Operator | Value |
|--------|-------|----------|-------|
| Event type | `eventType` | Equals | `Microsoft.Resources.ResourceActionFailure` |
| VM start operation | `data.operationName` | StringContains | `virtualMachines/start` |
| Hibernation error | `data.statusMessage` | StringContains | `ZonalAllocationFailed` |

> **Note:** Event Grid advanced filters evaluate the first 512 characters of string fields. The `ZonalAllocationFailed` code appears at ~character 170, well within this limit.

### Layer 2: Logic App Condition

The Logic App includes a secondary check before acting:

- `operationName` contains `virtualMachines/start`
- `statusMessage` contains `ZonalAllocationFailed`

If the condition fails, the run is cancelled (no VM operations performed).

## Testing

### Trigger with a simulated event

```bash
curl -X POST '<logic-app-trigger-url>' \
  -H "Content-Type: application/json" \
  -d '[{
    "id": "test-event-001",
    "subject": "/subscriptions/<sub-id>/resourceGroups/rg-hibernation-automation/providers/Microsoft.Compute/virtualMachines/<vm-name>",
    "eventType": "Microsoft.Resources.ResourceActionFailure",
    "eventTime": "2026-06-02T12:00:00.000Z",
    "data": {
      "operationName": "Microsoft.Compute/virtualMachines/start/action",
      "status": "Failed",
      "statusMessage": "{\"status\":\"Failed\",\"error\":{\"code\":\"ResourceOperationFailure\",\"details\":[{\"code\":\"ZonalAllocationFailed\",\"message\":\"VM allocation failed from hibernated state due to insufficient capacity.\"}]}}"
    }
  }]'
```

### Verify negative filtering (should be cancelled)

```bash
curl -X POST '<logic-app-trigger-url>' \
  -H "Content-Type: application/json" \
  -d '[{
    "id": "test-negative",
    "subject": "/subscriptions/<sub-id>/resourceGroups/rg-hibernation-automation/providers/Microsoft.Compute/virtualMachines/<vm-name>",
    "eventType": "Microsoft.Resources.ResourceActionFailure",
    "eventTime": "2026-06-02T12:00:00.000Z",
    "data": {
      "operationName": "Microsoft.Compute/virtualMachines/start/action",
      "status": "Failed",
      "statusMessage": "{\"status\":\"Failed\",\"error\":{\"code\":\"ResourceOperationFailure\",\"details\":[{\"code\":\"OperationNotAllowed\",\"message\":\"Quota exceeded.\"}]}}"
    }
  }]'
```

Or use the included test script:

```bash
./test-simulate-allocation-failure.sh
```

## Logic App Workflow (Dynamic VM Resolution)

The Logic App extracts the VM name and resource group dynamically from the Event Grid event's `subject` field using Compose actions:

- **Extract_VM_Name**: `last(split(triggerBody()?[0]?['subject'], '/'))`
- **Extract_Resource_Group**: `split(triggerBody()?[0]?['subject'], '/')[4]`

This allows the Logic App to handle any VM in the resource group without hard-coding names.

## Files

| File | Description |
|------|-------------|
| `managed-identity.bicep` | Bicep template — creates the user-assigned managed identity and assigns VM Contributor role |
| `logic-app.bicep` | Bicep template — deploys the Logic App and `azurevm` API Connection |
| `event-grid-subscription.bicep` | Bicep template (subscription-scoped) — deploys the Event Grid system topic and filtered subscription |
| `event-grid-subscription-rg.bicep` | Resource group module used by `event-grid-subscription.bicep` |
| `deploy-remediation.sh` | End-to-end deployment script |
| `test-simulate-allocation-failure.sh` | Test script to simulate the allocation failure event |

## Managed Identity Authentication

The Logic App uses a **user-assigned managed identity** to authenticate with the Azure VM connector. Key configuration:

- API Connection created with `parameterValueType: Alternative` (enables managed identity auth)
- Logic App's `$connections` parameter includes `connectionProperties.authentication.type: ManagedServiceIdentity`
- No access policies needed on V1 connections — RBAC on target resources is sufficient
