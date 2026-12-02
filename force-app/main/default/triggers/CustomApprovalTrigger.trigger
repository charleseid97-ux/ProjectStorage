trigger CustomApprovalTrigger on CustomApproval__c (before insert) {
    TriggerDispatcher.Run(new CustomApprovalTriggerHandler());
}
