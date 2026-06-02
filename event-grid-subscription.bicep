targetScope = 'subscription'

@description('The resource group where the Event Grid system topic will be deployed')
param resourceGroupName string

@description('The name of the Event Grid subscription')
param eventSubscriptionName string = 'bicep-hibernation-allocation-failure'

@description('The endpoint URL of the Logic App HTTP trigger')
@secure()
param logicAppEndpointUrl string

@description('The maximum number of delivery attempts before dead-lettering')
param maxDeliveryAttempts int = 3

@description('The event time-to-live in minutes')
param eventTimeToLiveInMinutes int = 1440

module eventGridResources 'event-grid-subscription-rg.bicep' = {
  name: 'event-grid-subscription'
  scope: resourceGroup(resourceGroupName)
  params: {
    eventSubscriptionName: eventSubscriptionName
    sourceResourceGroupId: '/subscriptions/${subscription().subscriptionId}/resourceGroups/${resourceGroupName}'
    logicAppEndpointUrl: logicAppEndpointUrl
    maxDeliveryAttempts: maxDeliveryAttempts
    eventTimeToLiveInMinutes: eventTimeToLiveInMinutes
  }
}

output systemTopicName string = eventGridResources.outputs.systemTopicName
output eventSubscriptionId string = eventGridResources.outputs.eventSubscriptionId
