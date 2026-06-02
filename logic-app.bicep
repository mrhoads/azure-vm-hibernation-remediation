@description('Name of the Logic App')
param logicAppName string

@description('Location for all resources')
param location string = resourceGroup().location

@description('Name of the user-assigned managed identity')
param managedIdentityName string = 'mcr-vm-hibernation-fixer-uami'

@description('Subscription ID used in VM resource paths')
param subscriptionId string = subscription().subscriptionId

// Reference the existing user-assigned managed identity
resource managedIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: managedIdentityName
}

// API Connection for Azure VM using managed identity
resource azureVmConnection 'Microsoft.Web/connections@2016-06-01' = {
  name: 'azurevm'
  location: location
  properties: {
    api: {
      id: subscriptionResourceId('Microsoft.Web/locations/managedApis', location, 'azurevm')
    }
    displayName: 'azurevm-managed-identity'
    parameterValueType: 'Alternative'
  }
}

// Logic App with user-assigned managed identity and workflow definition
resource logicApp 'Microsoft.Logic/workflows@2019-05-01' = {
  name: logicAppName
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${managedIdentity.id}': {}
    }
  }
  properties: {
    state: 'Enabled'
    definition: {
      '$schema': 'https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#'
      contentVersion: '1.0.0.0'
      parameters: {
        '$connections': {
          defaultValue: {}
          type: 'Object'
        }
      }
      triggers: {
        When_an_HTTP_request_is_received: {
          type: 'Request'
          kind: 'Http'
          inputs: {
            schema: {
              type: 'array'
              items: {
                type: 'object'
                properties: {
                  id: { type: 'string' }
                  subject: { type: 'string' }
                  eventType: { type: 'string' }
                  eventTime: { type: 'string' }
                  topic: { type: 'string' }
                  data: { type: 'object' }
                }
              }
            }
          }
        }
      }
      actions: {
        Extract_VM_Name: {
          type: 'Compose'
          inputs: '@last(split(triggerBody()?[0]?[\'subject\'], \'/\'))'
          runAfter: {}
        }
        Extract_Resource_Group: {
          type: 'Compose'
          inputs: '@split(triggerBody()?[0]?[\'subject\'], \'/\')[4]'
          runAfter: {}
        }
        Is_Hibernation_Allocation_Failure: {
          type: 'If'
          expression: {
            and: [
              {
                contains: [
                  '@triggerBody()?[0]?[\'data\']?[\'operationName\']'
                  'virtualMachines/start'
                ]
              }
              {
                contains: [
                  '@string(triggerBody()?[0]?[\'data\']?[\'statusMessage\'])'
                  'ZonalAllocationFailed'
                ]
              }
            ]
          }
          actions: {
            Deallocate_virtual_machine: {
              type: 'ApiConnection'
              inputs: {
                host: {
                  connection: {
                    name: '@parameters(\'$connections\')[\'azurevm\'][\'connectionId\']'
                  }
                }
                method: 'post'
                path: '/subscriptions/@{encodeURIComponent(\'${subscriptionId}\')}/resourcegroups/@{encodeURIComponent(outputs(\'Extract_Resource_Group\'))}/providers/Microsoft.Compute/virtualMachines/@{encodeURIComponent(outputs(\'Extract_VM_Name\'))}/deallocate'
                queries: {
                  'api-version': '2019-12-01'
                }
              }
              runAfter: {}
            }
            Start_virtual_machine: {
              type: 'ApiConnection'
              inputs: {
                host: {
                  connection: {
                    name: '@parameters(\'$connections\')[\'azurevm\'][\'connectionId\']'
                  }
                }
                method: 'post'
                path: '/subscriptions/@{encodeURIComponent(\'${subscriptionId}\')}/resourcegroups/@{encodeURIComponent(outputs(\'Extract_Resource_Group\'))}/providers/Microsoft.Compute/virtualMachines/@{encodeURIComponent(outputs(\'Extract_VM_Name\'))}/start'
                queries: {
                  'api-version': '2019-12-01'
                }
              }
              runAfter: {
                Deallocate_virtual_machine: [
                  'Succeeded'
                ]
              }
            }
          }
          else: {
            actions: {
              'Terminate_-_Not_Hibernation_Failure': {
                type: 'Terminate'
                inputs: {
                  runStatus: 'Cancelled'
                }
                runAfter: {}
              }
            }
          }
          runAfter: {
            Extract_VM_Name: [
              'Succeeded'
            ]
            Extract_Resource_Group: [
              'Succeeded'
            ]
          }
        }
      }
      outputs: {}
    }
    parameters: {
      '$connections': {
        value: {
          azurevm: {
            connectionId: azureVmConnection.id
            connectionName: azureVmConnection.name
            connectionProperties: {
              authentication: {
                type: 'ManagedServiceIdentity'
                identity: managedIdentity.id
              }
            }
            id: subscriptionResourceId('Microsoft.Web/locations/managedApis', location, 'azurevm')
          }
        }
      }
    }
  }
}

output logicAppName string = logicApp.name
output logicAppId string = logicApp.id
#disable-next-line outputs-should-not-contain-secrets
output triggerEndpoint string = listCallbackUrl(resourceId('Microsoft.Logic/workflows/triggers', logicAppName, 'When_an_HTTP_request_is_received'), '2019-05-01').value
output managedIdentityClientId string = managedIdentity.properties.clientId
