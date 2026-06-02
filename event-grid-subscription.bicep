@description('The name of the Event Grid subscription')
param eventSubscriptionName string = 'hibernation-allocation-failure'

@description('The resource group scope for the Event Grid system topic (where the VMs reside)')
param sourceResourceGroupId string = resourceGroup().id

@description('The endpoint URL of the Logic App HTTP trigger')
@secure()
param logicAppEndpointUrl string

@description('The maximum number of delivery attempts before dead-lettering')
param maxDeliveryAttempts int = 3

@description('The event time-to-live in minutes')
param eventTimeToLiveInMinutes int = 1440

// Event Grid System Topic for Resource Group events
resource systemTopic 'Microsoft.EventGrid/systemTopics@2022-06-15' = {
  name: 'hibernation-rg-events'
  location: 'global'
  properties: {
    source: sourceResourceGroupId
    topicType: 'Microsoft.Resources.ResourceGroups'
  }
}

// Event Grid Subscription with filters for hibernation allocation failures
resource eventSubscription 'Microsoft.EventGrid/systemTopics/eventSubscriptions@2022-06-15' = {
  parent: systemTopic
  name: eventSubscriptionName
  properties: {
    destination: {
      endpointType: 'WebHook'
      properties: {
        endpointUrl: logicAppEndpointUrl
        maxEventsPerBatch: 1
        preferredBatchSizeInKilobytes: 64
      }
    }
    filter: {
      // Only listen for resource action failures (not write failures, deletes, etc.)
      includedEventTypes: [
        'Microsoft.Resources.ResourceActionFailure'
      ]
      // Advanced filters to narrow down to hibernation-specific VM start failures
      advancedFilters: [
        {
          key: 'data.operationName'
          operatorType: 'StringContains'
          values: [
            'virtualMachines/start'
          ]
        }
        {
          key: 'data.statusMessage'
          operatorType: 'StringContains'
          values: [
            'ZonalAllocationFailed'
          ]
        }
      ]
    }
    retryPolicy: {
      maxDeliveryAttempts: maxDeliveryAttempts
      eventTimeToLiveInMinutes: eventTimeToLiveInMinutes
    }
  }
}

output systemTopicName string = systemTopic.name
output eventSubscriptionId string = eventSubscription.id
